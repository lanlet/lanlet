import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Every upstream handshake uses an empty trust store and the saved node pin.
/// Credentials never enter WebView URLs, cookies, JavaScript or HTTP auth cache.
class PinnedPackProxy {
  PinnedPackProxy._(
    this.remote,
    this.nodeId,
    this._password,
    this.server,
    this.onRevoked,
    this.onNavigation,
    this.browserBootstrap,
  ) {
    client = HttpClient(context: SecurityContext(withTrustedRoots: false));
    client.badCertificateCallback = (certificate, _, _) =>
        sha256.convert(certificate.der).toString() == nodeId;
    client.connectionTimeout = const Duration(seconds: 10);
    client.autoUncompress = false;
    server.listen(_handle);
  }
  final Uri remote;
  final String nodeId;
  String? _password;
  bool _revoked = false;
  final Future<void> Function(int status)? onRevoked;

  /// Fired once after a successful top-level HTML navigation is streamed.
  /// Login/bootstrap, HEAD, fetch, downloads and failed responses never count.
  final Future<void> Function()? onNavigation;
  final bool browserBootstrap;
  bool _navigationReported = false;
  final HttpServer server;
  late final HttpClient client;
  final Set<WebSocket> sockets = {};
  final String _capability = base64UrlEncode(
    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  );
  String get _cookieName => 'lanlet_proxy_${server.port}';
  Uri get launchUrl => url.replace(path: '/_lanlet_proxy/$_capability');
  Uri get url => Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
  String? get authorization => _password == null
      ? null
      : 'Basic ${base64Encode(utf8.encode('lanlet:$_password'))}';
  static Future<PinnedPackProxy> start(
    Uri remote,
    String nodeId,
    String? password, {
    required int port,
    Future<void> Function(int status)? onRevoked,
    Future<void> Function()? onNavigation,
    bool browserBootstrap = false,
  }) async {
    if (remote.scheme != 'https' ||
        remote.userInfo.isNotEmpty ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(nodeId)) {
      throw ArgumentError('Invalid pinned upstream');
    }
    return PinnedPackProxy._(
      remote,
      nodeId,
      password,
      await HttpServer.bind(InternetAddress.loopbackIPv4, port),
      onRevoked,
      onNavigation,
      browserBootstrap,
    );
  }

  static const hopHeaders = {
    'connection',
    'keep-alive',
    'proxy-authenticate',
    'proxy-authorization',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
    'host',
    'authorization',
    'cookie',
    'set-cookie',
  };
  Future<void> _revoke(int status) async {
    if (_revoked) return;
    _revoked = true;
    _password = null;
    client.close(force: true);
    for (final socket in sockets.toList()) {
      await socket.close();
    }
    try {
      await onRevoked?.call(status);
    } catch (_) {
      /* Access stays revoked even if the UI has closed. */
    }
  }

  Future<void> _reauthenticate(HttpResponse response) async {
    response.statusCode = HttpStatus.forbidden;
    response.headers.contentType = ContentType.html;
    response.headers.set('cache-control', 'no-store');
    response.write(
      '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>请重新连接</title><main style="font:18px sans-serif;padding:24px"><h1>访问权限已改变</h1><p>请点击上方“返回 Lanlet”，重新打开这个功能包。需要密码时，请重新输入。</p></main>',
    );
    await response.close();
  }

  Future<void> _handle(HttpRequest incoming) async {
    try {
      if (incoming.connectionInfo?.remoteAddress.isLoopback != true ||
          incoming.headers.value('host') != url.authority) {
        incoming.response.statusCode = 403;
        await incoming.response.close();
        return;
      }
      if (incoming.method == 'GET' &&
          incoming.uri.path == '/_lanlet_proxy/$_capability') {
        incoming.response.cookies.add(
          Cookie(_cookieName, _capability)
            ..httpOnly = true
            ..path = '/'
            ..sameSite = SameSite.strict,
        );
        incoming.response.headers.set('cache-control', 'no-store');
        incoming.response.headers.set('referrer-policy', 'no-referrer');
        if (browserBootstrap) {
          // A real browser may initiate this capability URL from the manager's
          // different origin. Establish a document on the pack origin first;
          // its refresh is then same-origin, keeping the normal proxy guard.
          incoming.response.headers.contentType = ContentType.html;
          incoming.response.headers.set(
            'content-security-policy',
            "default-src 'none'; frame-ancestors 'none'; base-uri 'none'",
          );
          incoming.response.write(
            '<!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="0;url=/"><title>Lanlet</title><a href="/">Open</a>',
          );
        } else {
          incoming.response.statusCode = 303;
          incoming.response.headers.set('location', '/');
        }
        await incoming.response.close();
        return;
      }
      final origin = incoming.headers.value('origin');
      final referer = incoming.headers.value('referer');
      final site = incoming.headers.value('sec-fetch-site');
      if ((site != null && site != 'same-origin' && site != 'none') ||
          incoming.headers.value('host') != url.authority ||
          (origin != null && origin != url.origin) ||
          (referer != null && Uri.tryParse(referer)?.origin != url.origin)) {
        incoming.response.statusCode = 403;
        await incoming.response.close();
        return;
      }
      if (!incoming.cookies.any(
        (cookie) => cookie.name == _cookieName && cookie.value == _capability,
      )) {
        incoming.response.statusCode = 403;
        await incoming.response.close();
        return;
      }
      if (_revoked) {
        await _reauthenticate(incoming.response);
        return;
      }
      final target = remote.replace(
        path: incoming.uri.path,
        query: incoming.uri.query,
      );
      if (WebSocketTransformer.isUpgradeRequest(incoming)) {
        final upstream = await WebSocket.connect(
          target.replace(scheme: 'wss').toString(),
          customClient: client,
          headers: {'Authorization': ?authorization, 'Origin': remote.origin},
        );
        final local = await WebSocketTransformer.upgrade(incoming);
        sockets.addAll([local, upstream]);
        void end() {
          sockets.removeAll([local, upstream]);
          local.close();
          upstream.close();
        }

        local.listen(upstream.add, onDone: end, onError: (Object _) => end());
        upstream.listen(local.add, onDone: end, onError: (Object _) => end());
        return;
      }
      final request = await client.openUrl(incoming.method, target);
      if (_revoked) {
        request.abort();
        await _reauthenticate(incoming.response);
        return;
      }
      request.followRedirects = false;
      incoming.headers.forEach((name, values) {
        if (!hopHeaders.contains(name.toLowerCase()) &&
            name.toLowerCase() != 'origin' &&
            name.toLowerCase() != 'referer') {
          request.headers.set(name, values);
        }
      });
      if (origin != null) request.headers.set('origin', remote.origin);
      if (authorization != null) {
        request.headers.set('authorization', authorization!);
      }
      await request.addStream(incoming);
      final response = await request.close();
      if (response.statusCode == 401 || response.statusCode == 403) {
        await _revoke(response.statusCode);
        await _reauthenticate(incoming.response);
        return;
      }
      incoming.response.statusCode = response.statusCode;
      response.headers.forEach((name, values) {
        if (!hopHeaders.contains(name.toLowerCase()) &&
            name.toLowerCase() != 'location' &&
            name.toLowerCase() != 'content-length') {
          incoming.response.headers.set(name, values);
        }
      });
      final location = response.headers.value('location');
      if (location != null) {
        final redirect = target.resolve(location);
        if (redirect.origin != remote.origin) {
          throw const HttpException('Upstream redirect crossed pinned origin');
        }
        incoming.response.headers.set(
          'location',
          url
              .replace(
                path: redirect.path,
                query: redirect.query,
                fragment: redirect.fragment,
              )
              .toString(),
        );
      }
      final navigatedHtml =
          incoming.method == 'GET' &&
          incoming.headers.value('sec-fetch-mode') == 'navigate' &&
          incoming.headers.value('sec-fetch-dest') == 'document' &&
          response.statusCode >= 200 &&
          response.statusCode < 300 &&
          response.headers.contentType?.mimeType == 'text/html' &&
          !(response.headers.value('content-disposition') ?? '')
              .toLowerCase()
              .startsWith('attachment');
      await incoming.response.addStream(response);
      await incoming.response.close();
      if (navigatedHtml && !_navigationReported) {
        _navigationReported = true;
        try {
          await onNavigation?.call();
        } catch (_) {
          /* Navigation succeeded even if personal storage is unavailable. */
        }
      }
    } catch (error) {
      if (error is WebSocketException &&
          (error.httpStatusCode == 401 || error.httpStatusCode == 403)) {
        await _revoke(error.httpStatusCode!);
      }
      try {
        if (_revoked) {
          await _reauthenticate(incoming.response);
          return;
        }
        incoming.response.statusCode = 502;
        incoming.response.write('连接失败，节点身份或访问权限可能已改变。请返回 Lanlet 重新连接。');
        await incoming.response.close();
      } catch (_) {
        /* Client disconnected. */
      }
    }
  }

  Future<void> close() async {
    for (final socket in sockets.toList()) {
      await socket.close();
    }
    client.close(force: true);
    await server.close(force: true);
  }
}
