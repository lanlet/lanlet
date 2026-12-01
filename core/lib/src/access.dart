import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart';

import 'node.dart';
import 'store.dart';

enum PackAccess { public, password, closed }

/// Password verifiers stay on the Host; successful Basic credentials are cached
/// only in memory and discarded on every policy change.
class PackAuthorization {
  PackAuthorization(this.store);
  final PackStore store;
  Map<String, dynamic> _policies = {};
  final Map<String, Set<String>> _accepted = {};
  final Map<String, _Grant> _sessions = {};
  final Map<String, _Grant> _tickets = {};
  int _checking = 0;
  final Map<String, DateTime> _attempts = {};
  final Map<String, int> _revisions = {};
  int revision(String id) => _revisions[id] ?? 0;
  File get _file => File(p.join(store.root.path, 'pack-access.json'));

  Future<void> load() async {
    if (await _file.exists())
      _policies =
          jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
  }

  Map? _policy(InstalledPack pack) {
    final value = _policies[pack.id] as Map?;
    return value?['installationId'] == pack.installationId ? value : null;
  }

  PackAccess access(InstalledPack pack) =>
      PackAccess.values.byName(_policy(pack)?['access'] as String? ?? 'public');

  Future<void> set(
    InstalledPack pack,
    PackAccess access, {
    String? password,
  }) async {
    final policy = <String, dynamic>{
      'installationId': pack.installationId,
      'access': access.name,
    };
    if (access == PackAccess.password) {
      if (password == null ||
          password.isEmpty ||
          utf8.encode(password).length > 1024)
        throw ArgumentError('A password of 1–1024 UTF-8 bytes is required');
      final salt = List.generate(16, (_) => Random.secure().nextInt(256));
      policy['salt'] = base64Encode(salt);
      policy['hash'] = await _derive(password, salt);
    }
    await store.withHostMetadata(() async {
      final next = {..._policies, pack.id: policy};
      await writePrivateJson(_file, next);
      _policies = next;
      _accepted.remove(pack.id);
      _sessions.removeWhere((_, grant) => grant.packId == pack.id);
      _tickets.removeWhere((_, grant) => grant.packId == pack.id);
      _revisions[pack.id] = revision(pack.id) + 1;
    });
  }

  Future<bool> authorize(
    HttpRequest request,
    InstalledPack pack, {
    required bool secure,
    String? suppliedPassword,
  }) async {
    final accessMode = access(pack);
    if (accessMode == PackAccess.closed) {
      request.response.statusCode = HttpStatus.forbidden;
      return false;
    }
    if (accessMode == PackAccess.public) return true;
    if (!secure) {
      request.response.statusCode = HttpStatus.upgradeRequired;
      return false;
    }
    final policy = _policy(pack)!;
    _prune();
    if (suppliedPassword == null) {
      for (final cookie in request.cookies) {
        if (cookie.name == _cookieName(pack) &&
            _valid(_sessions[cookie.value], pack))
          return true;
      }
    }
    final header = suppliedPassword == null
        ? request.headers.value(HttpHeaders.authorizationHeader)
        : 'Basic ${base64Encode(utf8.encode('lanlet:$suppliedPassword'))}';
    final key = header == null
        ? null
        : hashes.sha256.convert(utf8.encode(header)).toString();
    if (key != null && (_accepted[pack.id]?.contains(key) ?? false))
      return true;
    request.response.statusCode = HttpStatus.unauthorized;
    if (header == null || header.length > 2048 || !header.startsWith('Basic '))
      return false;
    String decoded;
    try {
      decoded = utf8.decode(base64Decode(header.substring(6)));
    } on FormatException {
      return false;
    }
    if (!decoded.startsWith('lanlet:')) return false;
    final now = DateTime.now();
    final peer = '${request.connectionInfo!.remoteAddress.address}:${pack.id}';
    _attempts.removeWhere((_, time) => now.difference(time).inSeconds > 60);
    if (_checking >= 2 ||
        _attempts.length >= 512 ||
        (now.difference(_attempts[peer] ?? DateTime(1970)).inMilliseconds <
            500)) {
      request.response.statusCode = HttpStatus.tooManyRequests;
      request.response.headers.set('Retry-After', '1');
      return false;
    }
    _attempts[peer] = now;
    _checking++;
    try {
      final result = await _derive(
        decoded.substring(7),
        base64Decode(policy['salt'] as String),
      );
      if (!identical(policy, _policy(pack)) ||
          !_equal(result, policy['hash'] as String))
        return false;
      final accepted = _accepted.putIfAbsent(pack.id, () => {});
      if (accepted.length >= 256) accepted.clear();
      accepted.add(key!);
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.removeAll(HttpHeaders.wwwAuthenticateHeader);
      return true;
    } finally {
      _checking--;
    }
  }

  DateTime? sessionExpiry(HttpRequest request, InstalledPack pack) {
    for (final cookie in request.cookies) {
      final grant = _sessions[cookie.value];
      if (cookie.name == _cookieName(pack) && _valid(grant, pack))
        return grant!.expires;
    }
    return null;
  }

  void _prune() {
    final now = DateTime.now();
    _sessions.removeWhere((_, value) => !value.expires.isAfter(now));
    _tickets.removeWhere((_, value) => !value.expires.isAfter(now));
  }

  bool _valid(_Grant? grant, InstalledPack pack) =>
      grant != null &&
      grant.packId == pack.id &&
      grant.installationId == pack.installationId &&
      grant.revision == revision(pack.id) &&
      grant.expires.isAfter(DateTime.now());
  String _cookieName(InstalledPack pack) => '__Host-lanlet-${pack.id}';
  _Grant _grant(InstalledPack pack, Duration duration) => _Grant(
    pack.id,
    pack.installationId,
    revision(pack.id),
    DateTime.now().add(duration),
  );
  void _session(HttpResponse response, InstalledPack pack) {
    _prune();
    if (_sessions.length >= 512) _sessions.remove(_sessions.keys.first);
    final token = _token();
    _sessions[token] = _grant(pack, const Duration(hours: 8));
    response.cookies.add(
      Cookie(_cookieName(pack), token)
        ..httpOnly = true
        ..secure = true
        ..path = '/'
        ..sameSite = SameSite.strict
        ..maxAge = 28800,
    );
  }

  /// Called only after authorization, on the pack's TLS origin.
  void issueTicket(HttpResponse response, InstalledPack pack) {
    _prune();
    if (_tickets.length >= 128) _tickets.remove(_tickets.keys.first);
    final ticket = _token();
    _tickets[ticket] = _grant(pack, const Duration(seconds: 30));
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode({'ticket': ticket, 'expiresIn': 30}));
  }

  void openTicket(HttpRequest request, InstalledPack pack) {
    final ticket = request.uri.queryParameters['ticket'];
    final grant = _tickets.remove(ticket);
    if (!_valid(grant, pack) || access(pack) == PackAccess.closed) {
      request.response.statusCode = HttpStatus.unauthorized;
      return;
    }
    _session(request.response, pack);
    request.response.statusCode = HttpStatus.seeOther;
    request.response.headers.set('Location', '/');
    request.response.headers.set('Referrer-Policy', 'no-referrer');
  }

  /// Password-only browser form. Its action stays on the same TLS origin.
  void loginPage(HttpRequest request, InstalledPack pack, {String? action}) {
    final response = request.response;
    response.headers.contentType = ContentType.html;
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
    );
    response.headers.set('Referrer-Policy', 'no-referrer');
    final target =
        action ??
        (request.uri.path == '/_lanlet/login'
            ? request.uri.toString()
            : Uri(
                path: '/_lanlet/login',
                queryParameters: {'return': request.uri.toString()},
              ).toString());
    String html(String s) => const HtmlEscape().convert(s);
    response.write(
      '<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
      '<title>输入访问密码 · Lanlet</title><style>body{font:18px system-ui;max-width:420px;margin:12vh auto;padding:24px}input,button{box-sizing:border-box;padding:14px;width:100%;margin:12px 0;font:inherit}button{cursor:pointer}</style>'
      '<h1>${html(pack.name)}</h1><p>请输入朋友为这个功能包设置的访问密码。</p>'
      '${request.uri.queryParameters['error'] == '1' ? '<p role="alert">密码未通过验证，或尝试过于频繁。请稍后重试。</p>' : ''}'
      '<form method="post" action="${html(target)}"><label for="password">访问密码</label>'
      '<input id="password" name="password" type="password" autocomplete="current-password" maxlength="1024" required autofocus>'
      '<button>打开功能包</button></form><p>访问权限持续 8 小时；主人修改密码或关闭分享后会立即失效。</p></html>',
    );
  }

  Future<void> login(
    HttpRequest request,
    InstalledPack pack, {
    String returnTo = '/',
  }) async {
    if (request.headers.contentType?.mimeType !=
            'application/x-www-form-urlencoded' ||
        request.contentLength > 8192) {
      request.response.statusCode = HttpStatus.badRequest;
      return;
    }
    final bytes = await request
        .fold<BytesBuilder>(BytesBuilder(), (buffer, chunk) {
          if (buffer.length + chunk.length > 8192)
            throw const FormatException('Login body is too large');
          buffer.add(chunk);
          return buffer;
        })
        .timeout(const Duration(seconds: 10));
    final fields = Uri.splitQueryString(utf8.decode(bytes.takeBytes()));
    final password = fields['password'];
    if (password == null ||
        password.length > 1024 ||
        !await authorize(
          request,
          pack,
          secure: true,
          suppliedPassword: password,
        )) {
      request.response.statusCode = HttpStatus.seeOther;
      request.response.headers.set(
        'Location',
        request.uri
            .replace(
              queryParameters: {...request.uri.queryParameters, 'error': '1'},
            )
            .toString(),
      );
      return;
    }
    _session(request.response, pack);
    final target = Uri.tryParse(returnTo);
    if (target == null ||
        target.hasAuthority ||
        target.hasScheme ||
        !returnTo.startsWith('/') ||
        returnTo.startsWith('//') ||
        returnTo.contains('\\'))
      returnTo = '/';
    request.response.statusCode = HttpStatus.seeOther;
    request.response.headers.set('Location', returnTo);
  }
}

bool _equal(String a, String b) {
  var difference = a.length ^ b.length;
  for (var i = 0; i < min(a.length, b.length); i++) {
    difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return difference == 0;
}

Future<String> _derive(String password, List<int> salt) => Isolate.run(() {
  final derivation = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
    ..init(Pbkdf2Parameters(Uint8List.fromList(salt), 600000, 32));
  return base64Encode(
    derivation.process(Uint8List.fromList(utf8.encode(password))),
  );
});

class _Grant {
  _Grant(this.packId, this.installationId, this.revision, this.expires);
  final String packId, installationId;
  final int revision;
  final DateTime expires;
}

String _token() => base64UrlEncode(
  List.generate(32, (_) => Random.secure().nextInt(256)),
).replaceAll('=', '');
