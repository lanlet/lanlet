import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import 'store.dart';
import 'node.dart';
import 'access.dart';
import 'tls_listener.dart';
export 'access.dart' show PackAccess;

/// Platform-independent HTTP host. Management remains an in-process API.
class LanletHost {
  LanletHost._(this.store, this.shared, this.published, this.apk);

  final PackStore store;
  final bool shared;
  final Set<String>? published;
  final File? apk;
  late HttpServer _catalog;
  HttpServer? _secureCatalog;
  late NodeIdentity identity;
  late PackAuthorization _authorization;
  int get securePort => _secureCatalog!.port;
  String get nodeId => identity.nodeId;
  String get nodeName => identity.name;
  Future<void> setNodeName(String value) => identity.rename(store, value);
  PackAccess accessFor(String id) => _authorization.access(_packs[id]!.pack);
  Future<void> setAccess(
    String id,
    PackAccess access, {
    String? password,
  }) async {
    final pack = _packs[id];
    if (pack == null) throw ArgumentError.value(id, 'id');
    await _authorization.set(pack.pack, access, password: password);
    await pack._closeSessions();
  }

  Uri secureUrl(String packId) => Uri(
    scheme: 'https',
    host: '127.0.0.1',
    port: _packs[packId]!.secureServer.port,
    path: '/',
  );
  final Map<String, _PackServer> _packs = {};
  Future<void> _refreshing = Future.value();
  Future<void>? _closing;
  bool _closed = false;
  bool _started = false;

  int get port => _catalog.port;

  static Future<LanletHost> start(
    PackStore store, {
    int port = 19430,
    bool shared = false,
    Set<String>? published,
    File? apk,
    int securePort = 0,
  }) async {
    final host = LanletHost._(
      store,
      shared,
      published == null ? null : Set.unmodifiable(published),
      apk,
    );
    host.identity = await NodeIdentity.load(store);
    host._authorization = PackAuthorization(store);
    await host._authorization.load();
    host._catalog = await HttpServer.bind(
      shared ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
      port,
    );
    host._catalog.idleTimeout = const Duration(seconds: 30);
    host._catalog.listen(host._handleCatalog);
    try {
      host._secureCatalog = await HttpServer.bindSecure(
        shared ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
        securePort,
        host.identity.context(),
      );
      host._secureCatalog!.idleTimeout = const Duration(seconds: 30);
      host._secureCatalog!.listen(
        (request) => host._handleCatalog(request, secure: true),
      );
      await host.refresh();
      host._started = true;
      return host;
    } catch (_) {
      await host.close();
      rethrow;
    }
  }

  bool _isPublished(String id) =>
      shared && (published == null || published!.contains(id));

  Uri localUrl(String packId) {
    final pack = _packs[packId];
    if (pack == null) throw ArgumentError.value(packId, 'packId');
    return Uri.parse('http://127.0.0.1:${pack.server.port}/');
  }

  /// Retains stable listeners on update; removed packs lose all live sessions.
  Future<void> refresh() {
    final next = _refreshing.then((_) async {
      if (_closed) throw StateError('Host is closed');
      final installed = await store.list();
      final staged = <String, _PackServer>{};
      try {
        for (final pack in installed) {
          if (!_packs.containsKey(pack.id)) {
            staged[pack.id] = await _PackServer.start(
              pack,
              store,
              _isPublished(pack.id),
              identity.context(),
              _authorization,
            );
          }
        }
      } catch (_) {
        await Future.wait(staged.values.map((pack) => pack.close()));
        rethrow;
      }
      // Only publish a new snapshot after every new listener has bound. A failed
      // bind leaves the previous revisions, catalog and listeners intact.
      final ids = installed.map((pack) => pack.id).toSet();
      final removed = _packs.entries
          .where((entry) => !ids.contains(entry.key))
          .map((entry) => entry.value)
          .toList();
      _packs.removeWhere((id, _) => !ids.contains(id));
      _packs.addAll(staged);
      for (final pack in installed) {
        _packs[pack.id]!.update(pack);
      }
      for (final pack in staged.values) {
        pack.activate();
      }
      await Future.wait(removed.map((pack) => pack.close()));
    });
    // A failed refresh must not permanently poison subsequent refresh attempts.
    _refreshing = next.catchError((Object _) {});
    return next;
  }

  Future<void> _handleCatalog(
    HttpRequest request, {
    bool secure = false,
  }) async {
    await _guard(request, () async {
      if (request.method != 'GET' &&
          request.method != 'HEAD' &&
          !(request.method == 'POST' &&
              request.uri.path.startsWith('/packs/') &&
              secure)) {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      final local = request.connectionInfo!.remoteAddress.isLoopback;
      final packs = _packs.values
          .where((pack) => local || _isPublished(pack.pack.id))
          .toList();
      if (request.uri.path == '/_lanlet/node') {
        _json(request.response, {
          'protocol': 1,
          'nodeId': nodeId,
          'name': nodeName,
          'port': port,
          'securePort': securePort,
          'packs': [
            for (final server in packs)
              {
                'id': server.pack.id,
                'name': server.pack.name,
                'version': server.pack.version,
                'port': server.pack.port,
                'securePort': server.secureServer.port,
                'access': _authorization.access(server.pack).name,
              },
          ],
        });
      } else if (request.uri.path == '/') {
        final host = request.headers.host!;
        final rows = packs.map((server) {
          final pack = server.pack;
          final protected =
              !_localRuntime(request, secure: secure) &&
              _authorization.access(pack) == PackAccess.password;
          final url = Uri(
            scheme: protected ? 'https' : 'http',
            host: host,
            port: protected ? server.secureServer.port : pack.port,
          );
          final download = Uri(
            scheme: protected ? 'https' : (secure ? 'https' : 'http'),
            host: host,
            port: protected || secure ? securePort : port,
            path: '/packs/${pack.id}.zip',
          );
          final english =
              request.headers
                  .value(HttpHeaders.acceptLanguageHeader)
                  ?.toLowerCase()
                  .startsWith('en') ??
              false;
          final open = english ? 'Open' : '打开';
          final downloadText = english ? 'Download package' : '下载功能包';
          final glyph =
              const {
                'file-album': '⇄',
                'live-im': '☏',
                'gomoku': '●',
                'snake-solo': '∿',
                'pig-wash-asmr': '♧',
              }[pack.id] ??
              String.fromCharCodes(pack.name.trim().runes.take(1));
          return '<article><span class="tile" aria-hidden="true">${_html(glyph)}</span>'
              '<div class="entry"><h2><a href="${_html(url.toString())}" aria-label="$open ${_html(pack.name)}">${_html(pack.name)}</a></h2>'
              '<div class="detail">${english ? "Version" : "版本"} ${_html(pack.version)}'
              '${protected ? (english ? " · Password required" : " · 需要密码") : ""}</div></div>'
              '<a class="download" href="${_html(download.toString())}" aria-label="$downloadText · ${_html(pack.name)}">$downloadText</a></article>';
        }).join();
        request.response.headers.contentType = ContentType.html;
        request.response.headers.set(
          'Content-Security-Policy',
          "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'",
        );
        if (request.method != 'HEAD') {
          request.response.write(
            _catalogPage(
              rows,
              packs.length,
              local: local,
              node: nodeName,
              english:
                  request.headers
                      .value(HttpHeaders.acceptLanguageHeader)
                      ?.toLowerCase()
                      .startsWith('en') ??
                  false,
              shared: shared,
              hasApk: apk != null,
            ),
          );
        }
      } else if (request.uri.path == '/lanlet.apk' && apk != null) {
        await _sendFile(
          request,
          apk!,
          type: 'application/vnd.android.package-archive',
          download: 'lanlet.apk',
        );
      } else {
        final segments = request.uri.pathSegments;
        if (segments.length == 2 &&
            segments.first == 'packs' &&
            segments.last.endsWith('.zip')) {
          final id = segments.last.substring(0, segments.last.length - 4);
          final matches = packs.where((item) => item.pack.id == id);
          if (matches.isNotEmpty) {
            final pack = matches.first.pack;
            if (!secure &&
                !local &&
                _authorization.access(pack) == PackAccess.password) {
              request.response.statusCode = HttpStatus.temporaryRedirect;
              request.response.headers.set(
                'Location',
                Uri(
                  scheme: 'https',
                  host: request.headers.host!,
                  port: securePort,
                  path: request.uri.path,
                ).toString(),
              );
              return;
            }
            if (request.method == 'POST') {
              if (!_sameOrigin(request, secure: secure)) {
                request.response.statusCode = HttpStatus.forbidden;
                return;
              }
              await _authorization.login(
                request,
                pack,
                returnTo: request.uri.path,
              );
              return;
            }
            if (!_localRuntime(request, secure: secure) &&
                !await _authorization.authorize(
                  request,
                  pack,
                  secure: secure,
                )) {
              if (request.method == 'GET' &&
                  request.response.statusCode == HttpStatus.unauthorized) {
                _authorization.loginPage(
                  request,
                  pack,
                  action: request.uri.path,
                );
              }
              return;
            }
            await _sendFile(
              request,
              matches.first.pack.archive,
              type: 'application/zip',
              download: '$id.zip',
            );
            return;
          }
        }
        request.response.statusCode = HttpStatus.notFound;
      }
    });
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    await _refreshing;
    await Future.wait(_packs.values.map((pack) => pack.close()));
    _packs.clear();
    await _catalog.close(force: true);
    await _secureCatalog?.close(force: true);
    if (_started) await store.pruneRevisions();
  }
}

class _PackServer {
  _PackServer(
    this.pack,
    this.store,
    this.server,
    this.secureServer,
    this.authorization,
  );
  InstalledPack pack;
  final PackStore store;
  final HttpServer server;
  final HttpServer secureServer;
  final PackAuthorization authorization;
  final Map<String, Map<String, WebSocket>> _channels = {};
  int _uploads = 0;
  int _connecting = 0;
  bool _closed = false;
  static const maxFileBytes = 1024 * 1024 * 1024;
  static const maxStorageBytes = 4 * maxFileBytes;

  static Future<_PackServer> start(
    InstalledPack pack,
    PackStore store,
    bool shared,
    SecurityContext context,
    PackAuthorization authorization,
  ) async {
    final server = await HttpServer.bind(
      shared ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
      pack.port,
    );
    server.idleTimeout = const Duration(seconds: 30);
    final HttpServer secureServer;
    try {
      secureServer = await bindPreferredTlsPort(
        pack.port + 10000,
        (port) => HttpServer.bindSecure(
          shared ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
          port,
          context,
        ),
      );
    } catch (_) {
      await server.close(force: true);
      rethrow;
    }
    secureServer.idleTimeout = const Duration(seconds: 30);
    final instance = _PackServer(
      pack,
      store,
      server,
      secureServer,
      authorization,
    );
    final files = pack.sharedFiles;
    try {
      if (await files.exists()) {
        await for (final item in files.list(followLinks: false)) {
          if (item is File &&
              (item.path.endsWith('.part') ||
                  (item.path.endsWith('.bin') &&
                      !await File(
                        '${item.path.substring(0, item.path.length - 4)}.json',
                      ).exists()))) {
            await item.delete();
          }
        }
      }
    } catch (_) {
      await server.close(force: true);
      await secureServer.close(force: true);
      rethrow;
    }
    return instance;
  }

  void activate() {
    server.listen(_handle);
    secureServer.listen((request) => _handle(request, secure: true));
  }

  void update(InstalledPack next) {
    if (pack.installationId != next.installationId) {
      unawaited(_closeSessions());
    }
    pack = next;
  }

  Future<void> _closeSessions() async {
    final sockets = _channels.values.expand((peers) => peers.values).toList();
    for (final peers in _channels.values) {
      peers.clear();
    }
    _channels.clear();
    await Future.wait(
      sockets.map((socket) => socket.close(WebSocketStatus.goingAway)),
    );
  }

  Future<void> _handle(HttpRequest request, {bool secure = false}) async {
    await _guard(request, () async {
      final currentPack = pack;
      final revision = authorization.revision(pack.id);
      final local = _localRuntime(request, secure: secure);
      if (!secure &&
          !local &&
          authorization.access(pack) == PackAccess.password &&
          (request.method == 'GET' || request.method == 'HEAD')) {
        request.response.statusCode = HttpStatus.temporaryRedirect;
        request.response.headers.set(
          'Location',
          Uri(
            scheme: 'https',
            host: request.headers.host!,
            port: secureServer.port,
            path: request.uri.path,
            query: request.uri.hasQuery ? request.uri.query : null,
          ).toString(),
        );
        return;
      }
      final path = request.uri.path;
      if (secure && path == '/_lanlet/login' && request.method == 'POST') {
        if (!_sameOrigin(request, secure: true)) {
          request.response.statusCode = HttpStatus.forbidden;
          return;
        }
        await authorization.login(
          request,
          currentPack,
          returnTo: request.uri.queryParameters['return'] ?? '/',
        );
        return;
      }
      if (secure && path == '/_lanlet/open' && request.method == 'GET') {
        authorization.openTicket(request, currentPack);
        return;
      }
      if (!local &&
          !await authorization.authorize(
            request,
            currentPack,
            secure: secure,
          )) {
        if (request.method == 'GET' &&
            request.response.statusCode == HttpStatus.unauthorized &&
            (!path.startsWith('/_lanlet/') || path == '/_lanlet/login')) {
          authorization.loginPage(request, currentPack);
        }
        return;
      }
      final files = currentPack.sharedFiles;
      if (path.startsWith('/_lanlet/')) {
        if (!_sameOrigin(request, secure: secure)) {
          request.response.statusCode = HttpStatus.forbidden;
          return;
        }
        if (path == '/_lanlet/session' && secure && request.method == 'POST') {
          authorization.issueTicket(request.response, currentPack);
        } else if (path == '/_lanlet/ws') {
          await _socket(request, currentPack.installationId, revision);
        } else if (path == '/_lanlet/files') {
          if (request.method == 'GET') {
            _json(request.response, await _records(files));
          } else if (request.method == 'POST') {
            await _upload(request, currentPack, revision);
          } else {
            request.response.statusCode = HttpStatus.methodNotAllowed;
          }
        } else if (path.startsWith('/_lanlet/files/') &&
            (request.method == 'GET' || request.method == 'HEAD')) {
          final id = path.substring('/_lanlet/files/'.length);
          if (!_idPattern.hasMatch(id)) {
            request.response.statusCode = HttpStatus.notFound;
            return;
          }
          final record =
              jsonDecode(
                    await File(p.join(files.path, '$id.json')).readAsString(),
                  )
                  as Map;
          final type = record['type'] as String;
          final active = !_inlineTypes.contains(type);
          request.response.headers.set(
            'Content-Security-Policy',
            "sandbox; default-src 'none'",
          );
          await _sendFile(
            request,
            File(p.join(files.path, '$id.bin')),
            type: active ? 'application/octet-stream' : type,
            download: active || request.uri.queryParameters['download'] == '1'
                ? record['name'] as String
                : null,
          );
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      if (path == '/' && currentPack.entry.contains('/')) {
        request.response.statusCode = HttpStatus.temporaryRedirect;
        request.response.headers.set(
          'Location',
          request.uri.replace(path: '/${currentPack.entry}').toString(),
        );
        return;
      }
      final root = await currentPack.web.resolveSymbolicLinks();
      final segments = path == '/'
          ? currentPack.entry.split('/')
          : request.uri.pathSegments;
      if (segments.any(
        (s) =>
            s == '.' ||
            s == '..' ||
            s.contains('/') ||
            s.contains('\\') ||
            s.contains('\x00'),
      )) {
        request.response.statusCode = HttpStatus.forbidden;
        return;
      }
      var file = File(p.joinAll([root, ...segments]));
      if (await FileSystemEntity.isDirectory(file.path)) {
        if (!path.endsWith('/')) {
          request.response.statusCode = HttpStatus.temporaryRedirect;
          request.response.headers.set(
            'Location',
            request.uri.replace(path: '$path/').toString(),
          );
          return;
        }
        file = File(p.join(file.path, 'index.html'));
      }
      final resolved = await file.resolveSymbolicLinks();
      if (!p.isWithin(root, resolved)) {
        request.response.statusCode = HttpStatus.forbidden;
        return;
      }
      request.response.headers.set(
        'Content-Security-Policy',
        "object-src 'none'; base-uri 'self'; frame-ancestors 'none'",
      );
      await _sendFile(
        request,
        File(resolved),
        type: lookupMimeType(resolved) ?? 'application/octet-stream',
      );
    });
  }

  Future<List<Map<String, dynamic>>> _records(Directory files) async {
    if (!await files.exists()) return [];
    final records = <Map<String, dynamic>>[];
    await for (final entity in files.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.json')) {
        records.add(
          Map<String, dynamic>.from(
            jsonDecode(await entity.readAsString()) as Map,
          ),
        );
      }
    }
    records.sort((a, b) => (a['id'] as String).compareTo(b['id'] as String));
    return records;
  }

  Future<void> _upload(
    HttpRequest request,
    InstalledPack currentPack,
    int revision,
  ) async {
    final files = currentPack.sharedFiles;
    // A custom content type prevents origin-less HTML form posts as well.
    if (request.headers.contentType?.mimeType != 'application/octet-stream') {
      request.response.statusCode = HttpStatus.unsupportedMediaType;
      return;
    }
    final name = request.uri.queryParameters['name'];
    if (name == null ||
        name.isEmpty ||
        name.length > 240 ||
        name.contains(RegExp(r'[\x00-\x1f\x7f/\\]'))) {
      request.response.statusCode = HttpStatus.badRequest;
      return;
    }
    if (_uploads >= 2 || request.contentLength > maxFileBytes) {
      request.response.statusCode = HttpStatus.requestEntityTooLarge;
      return;
    }
    _uploads++;
    File? partial;
    File? metadataPartial;
    File? binary;
    var committed = false;
    try {
      final records = await _records(files);
      final used = records.fold<int>(
        0,
        (sum, item) => sum + (item['size'] as int),
      );
      // Reserve maximum upload size for each concurrent transfer.
      if (records.length + _uploads > 1000 ||
          used + _uploads * maxFileBytes > maxStorageBytes) {
        request.response.statusCode = HttpStatus.insufficientStorage;
        return;
      }
      final id = _randomId();
      // Publish the open partial under the same short lock as uninstall.
      // Receiving bytes never holds the store lock.
      final sink = await store.withCurrentInstallation(currentPack, () async {
        await files.create(recursive: true);
        partial = File(p.join(files.path, '$id.part'));
        return partial!.open(mode: FileMode.write);
      });
      var size = 0;
      try {
        await for (final chunk in request.timeout(
          const Duration(seconds: 30),
        )) {
          size += chunk.length;
          if (size > maxFileBytes) throw const _TooLarge();
          // Drain regularly: file transfers must not accumulate in memory.
          await sink.writeFrom(chunk);
        }
      } finally {
        await sink.close();
      }
      final record = <String, dynamic>{
        'id': id,
        'name': name,
        'size': size,
        'type': lookupMimeType(name) ?? 'application/octet-stream',
      };
      await store.withCurrentInstallation(currentPack, () async {
        if (authorization.revision(currentPack.id) != revision) {
          throw StateError('Access revoked');
        }
        metadataPartial = File(p.join(files.path, '$id.json.part'));
        await metadataPartial!.writeAsString(jsonEncode(record), flush: true);
        binary = await partial!.rename(p.join(files.path, '$id.bin'));
        partial = null;
        await metadataPartial!.rename(p.join(files.path, '$id.json'));
        metadataPartial = null;
        committed = true;
      });
      request.response.statusCode = HttpStatus.created;
      _json(request.response, record);
    } on _TooLarge {
      request.response.statusCode = HttpStatus.requestEntityTooLarge;
    } on FileSystemException {
      request.response.statusCode = HttpStatus.insufficientStorage;
    } on StateError {
      request.response.statusCode = HttpStatus.gone;
    } finally {
      _uploads--;
      for (final leftover in [
        partial,
        metadataPartial,
        if (!committed) binary,
      ]) {
        if (leftover != null) {
          try {
            if (await leftover.exists()) await leftover.delete();
          } on FileSystemException catch (error) {
            // Uninstall may concurrently remove the same temporary file.
            if (error.osError?.errorCode != 2) rethrow;
          }
        }
      }
      await store.pruneEmptyUploadDirectories(currentPack);
    }
  }

  Future<void> _socket(
    HttpRequest request,
    String installationId,
    int revision,
  ) async {
    final channel = request.uri.queryParameters['channel'] ?? 'default';
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(channel) ||
        !WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.badRequest;
      return;
    }
    if (_closed ||
        _connecting +
                _channels.values.fold<int>(0, (n, peers) => n + peers.length) >=
            64) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      return;
    }
    _connecting++;
    final WebSocket socket;
    try {
      // dart:io does not expose a pre-assembly message-size cap. Disable
      // compression to avoid amplification before our application limit check.
      socket = await WebSocketTransformer.upgrade(
        request,
        compression: CompressionOptions.compressionOff,
      );
    } finally {
      _connecting--;
    }
    if (_closed ||
        pack.installationId != installationId ||
        authorization.revision(pack.id) != revision) {
      await socket.close(WebSocketStatus.goingAway);
      return;
    }
    socket.pingInterval = const Duration(seconds: 30);
    final expiry = authorization.sessionExpiry(request, pack);
    final expiryTimer = expiry == null
        ? null
        : Timer(
            expiry.difference(DateTime.now()),
            () => socket.close(
              WebSocketStatus.policyViolation,
              'Session expired',
            ),
          );
    final peers = _channels.putIfAbsent(channel, () => {});
    final id = _randomId();
    socket.add(
      jsonEncode({'type': 'welcome', 'id': id, 'peers': peers.keys.toList()}),
    );
    for (final peer in peers.values) {
      peer.add(jsonEncode({'type': 'join', 'id': id}));
    }
    peers[id] = socket;
    var count = 0;
    var window = DateTime.now();
    void leave() {
      expiryTimer?.cancel();
      if (peers.remove(id) == null) return;
      if (peers.isEmpty && identical(_channels[channel], peers)) {
        _channels.remove(channel);
      }
      for (final peer in peers.values) {
        peer.add(jsonEncode({'type': 'leave', 'id': id}));
      }
    }

    socket.listen(
      (dynamic frame) {
        final now = DateTime.now();
        if (now.difference(window).inSeconds >= 1) {
          window = now;
          count = 0;
        }
        if (++count > 100 || frame is! String || frame.length > 65536) {
          socket.close(WebSocketStatus.policyViolation, 'Message limit');
          return;
        }
        try {
          final message = jsonDecode(frame);
          if (message is! Map ||
              message['type'] != 'send' ||
              !message.containsKey('data') ||
              (message['to'] != null && message['to'] is! String)) {
            socket.close(WebSocketStatus.policyViolation, 'Invalid message');
            return;
          }
          final event = jsonEncode({
            'type': 'message',
            'from': id,
            'data': message['data'],
          });
          for (final peer in peers.entries) {
            if (peer.key != id &&
                (message['to'] == null || peer.key == message['to'])) {
              peer.value.add(event);
            }
          }
        } on FormatException {
          socket.close(WebSocketStatus.invalidFramePayloadData, 'Invalid JSON');
        }
      },
      onDone: leave,
      onError: (Object _) => leave(),
    );
  }

  Future<void> close() async {
    _closed = true;
    await _closeSessions();
    await server.close(force: true);
    await secureServer.close(force: true);
  }
}

final _idPattern = RegExp(r'^[a-f0-9]{32}$');

String _catalogPage(
  String rows,
  int count, {
  required String node,
  required bool english,
  required bool local,
  required bool shared,
  required bool hasApk,
}) {
  String t(String zh, String en) => english ? en : zh;
  const brand = '<svg aria-hidden="true" width="32" height="32" viewBox="0 0 64 64"><rect width="64" height="64" fill="#4b5967"/><rect x="16" y="16" width="32" height="32" fill="white"/></svg>';
  return '''<!doctype html><html lang="${english ? 'en' : 'zh-CN'}"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light dark">
<title>${_html(node)} · Lanlet</title><style>
:root{color-scheme:light dark;--bg:#f6f5f2;--ink:#191935;--iris:#5146cc;--muted:#5d5d78;--line:#d9d8e8;--surface:white;--soft:#e9e7f7}
@media(prefers-color-scheme:dark){:root{--bg:#14152d;--ink:#f7f6fd;--iris:#bbb4ff;--muted:#bcbad3;--line:#3b3a5a;--surface:#1d1e3d;--soft:#29294d}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 system-ui,sans-serif}main{max-width:850px;margin:auto;padding:32px clamp(18px,5vw,50px) 60px}
header{display:flex;align-items:center;gap:9px;font-weight:700;font-size:22px}h1{font-size:clamp(26px,5vw,40px);margin:36px 0 6px;overflow-wrap:anywhere}p,.detail{color:var(--muted)}
section{border-radius:18px;background:var(--surface);border:1px solid var(--line);overflow:hidden;margin:24px 0}article{display:flex;align-items:center;gap:16px;padding:16px 20px}article+article{border-top:1px solid var(--line)}
.tile{background:var(--soft);color:var(--iris);width:48px;height:48px;flex:none;border-radius:14px;display:grid;place-items:center;font-size:23px;font-weight:650}
.entry{flex:1;min-width:0}h2{margin:0;font-size:18px;overflow-wrap:anywhere}.detail,aside{font-size:13px}.download{font-size:14px;color:var(--iris)}a{color:inherit;text-decoration:none}a:hover{text-decoration:underline}a:focus-visible{outline:3px solid var(--iris);outline-offset:3px}.empty{padding:16px 20px}aside a{color:var(--iris)}
</style></head><body><main><header>$brand Lanlet</header><h1>${_html(node)}</h1>
<p>${local && !shared ? t('仅自己使用', 'On this device only') : t('此设备共享的应用', 'Apps shared by this device')}</p>
<section>${count == 0 ? '<p class="empty">${t('这里还在准备中', 'No shared apps yet')}</p>' : rows}</section>
${hasApk ? '<aside><a href="/lanlet.apk">${t('下载 Lanlet APK', 'Download Lanlet for Android')}</a></aside>' : ''}
</main></body></html>''';
}

final _random = Random.secure();
String _randomId() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();
String _html(String value) => const HtmlEscape().convert(value);
const _inlineTypes = {
  'image/jpeg',
  'image/png',
  'image/gif',
  'image/webp',
  'audio/mpeg',
  'audio/ogg',
  'audio/wav',
  'video/mp4',
  'video/webm',
  'text/plain',
};

class _TooLarge implements Exception {
  const _TooLarge();
}

void _json(HttpResponse response, Object value) {
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode(value));
}

bool _localRuntime(HttpRequest request, {required bool secure}) =>
    !secure &&
    request.connectionInfo!.remoteAddress.isLoopback &&
    (request.headers.host == '127.0.0.1' ||
        request.headers.host == 'localhost') &&
    _sameOrigin(request);

bool _sameOrigin(HttpRequest request, {bool secure = false}) {
  final expected =
      '${secure ? 'https' : 'http'}://${request.headers.host}:${request.connectionInfo!.localPort}';
  final origin = request.headers.value('origin');
  if (origin != null && origin != expected) return false;
  final referer = request.headers.value('referer');
  if (referer != null) {
    final source = Uri.tryParse(referer);
    if (source == null || !source.hasAuthority || source.origin != expected) {
      return false;
    }
  }
  final site = request.headers.value('sec-fetch-site');
  return site == null || site == 'same-origin' || site == 'none';
}

Future<void> _guard(HttpRequest request, Future<void> Function() action) async {
  final response = request.response;
  response.headers.set('X-Content-Type-Options', 'nosniff');
  response.headers.set('Cross-Origin-Resource-Policy', 'same-origin');
  response.headers.set('Cache-Control', 'no-store');
  try {
    final connection = request.connectionInfo!;
    final host = request.headers.host;
    final localAddresses = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    final validHost =
        localAddresses.any(
          (nic) => nic.addresses.any((ip) => ip.address == host),
        ) ||
        (connection.remoteAddress.isLoopback &&
            (host == '127.0.0.1' || host == 'localhost'));
    if (!validHost ||
        request.headers.port != connection.localPort ||
        request.uri.hasAuthority) {
      response.statusCode = HttpStatus.forbidden;
    } else {
      await action();
    }
  } on FileSystemException {
    response.statusCode = HttpStatus.notFound;
  } on FormatException {
    response.statusCode = HttpStatus.badRequest;
  } on TimeoutException {
    response.statusCode = HttpStatus.requestTimeout;
  } catch (_) {
    try {
      response.statusCode = HttpStatus.internalServerError;
    } catch (_) {}
  } finally {
    try {
      if (response.statusCode >= 400 && request.method == 'POST') {
        // Do not drain an unbounded rejected body before closing its connection.
        response.contentLength = 0;
        response.persistentConnection = false;
        final socket = await response.detachSocket(writeHeaders: true);
        await socket.flush();
        socket.destroy();
        return;
      }
      await response.close();
    } catch (_) {}
  }
}

Future<void> _sendFile(
  HttpRequest request,
  File file, {
  required String type,
  String? download,
}) async {
  final size = await file.length();
  final response = request.response;
  response.headers.set('Content-Type', type);
  response.headers.set('Accept-Ranges', 'bytes');
  if (download != null) {
    response.headers.set(
      'Content-Disposition',
      "attachment; filename=\"download\"; filename*=UTF-8''${Uri.encodeComponent(download)}",
    );
  }
  var start = 0;
  var end = size;
  final range = request.headers.value('range');
  if (range != null) {
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
    if (match == null ||
        (match[1]!.isEmpty && match[2]!.isEmpty) ||
        size == 0) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set('Content-Range', 'bytes */$size');
      return;
    }
    if (match[1]!.isEmpty) {
      final suffix = int.tryParse(match[2]!) ?? 0;
      start = max(0, size - suffix);
    } else {
      start = int.tryParse(match[1]!) ?? size;
      if (match[2]!.isNotEmpty) {
        end = min(size, (int.tryParse(match[2]!) ?? -1) + 1);
      }
    }
    if (start >= size || start < 0 || end <= start) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set('Content-Range', 'bytes */$size');
      return;
    }
    response.statusCode = HttpStatus.partialContent;
    response.headers.set('Content-Range', 'bytes $start-${end - 1}/$size');
  }
  response.contentLength = end - start;
  if (request.method != 'HEAD') {
    await response.addStream(file.openRead(start, end));
  }
}
