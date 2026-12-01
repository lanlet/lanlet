import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:crypto/crypto.dart';
import '../store.dart';
import '../pinned_pack_proxy.dart';
import '../node.dart';
import '../personal_desktop.dart';
import 'vault.dart';

class DesktopClient {
  DesktopClient(
    this.data,
    this.vault, {
    DateTime Function()? clock,
    Duration requestTimeout = const Duration(seconds: 10),
  }) : _clock = clock ?? DateTime.now,
       _requestTimeout = requestTimeout;
  final Duration _requestTimeout;
  final DateTime Function() _clock;
  final Directory data;
  final DesktopVault vault;
  final Map<String, String> _session = {};
  final Set<String> _invalidSaved = {};
  final Map<String, PinnedPackProxy> _proxies = {};
  final _activeChecks = <void Function()>{};
  int _generation = 0;

  void _trackCheck(void Function() close, int generation) {
    if (generation != _generation) {
      close();
      throw StateError('Check cancelled');
    }
    _activeChecks.add(close);
  }

  final Map<String, Map<String, dynamic>> _reachability = {};

  // Stable per-identity origins retain browser storage across process restarts.
  // Reservations are tombstones, never recycled. Browser same-origin policy
  // prevents importing storage from the previous direct remote HTTPS origin.
  Future<int> _proxyPort(String key) =>
      PackStore(data).withHostMetadata(() async {
        final file = File(p.join(data.path, 'desktop-proxy-origins.json'));
        final Map<String, dynamic> ports;
        if (await file.exists()) {
          final value = jsonDecode(await file.readAsString());
          if (value is! Map ||
              value['version'] != 1 ||
              value['ports'] is! Map<String, dynamic>) {
            throw const FormatException(
              'Cannot safely recover remote browser origins',
            );
          }
          ports = value['ports'] as Map<String, dynamic>;
          final used = <int>{};
          for (final entry in ports.entries) {
            final parts = entry.key.split(':');
            if (parts.length != 2 ||
                parts[0] == 'local' ||
                PersonalDesktop.key(parts[0], parts[1]) != entry.key ||
                entry.value is! int ||
                entry.value < 41000 ||
                entry.value >= 53000 ||
                !used.add(entry.value as int)) {
              throw const FormatException(
                'Cannot safely recover remote browser origins',
              );
            }
          }
        } else {
          ports = {};
        }
        if (ports[key] != null) return ports[key] as int;
        final used = ports.values.toSet();
        if (used.length >= 12000)
          throw StateError('Remote browser origins exhausted');
        var port =
            41000 +
            int.parse(
                  sha256.convert(utf8.encode(key)).toString().substring(0, 6),
                  radix: 16,
                ) %
                12000;
        while (used.contains(port)) {
          port = 41000 + (port - 41000 + 1) % 12000;
        }
        ports[key] = port;
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(
          jsonEncode({'version': 1, 'ports': ports}),
          flush: true,
        );
        await temporary.rename(file.path);
        return port;
      });

  Future<void> close() async {
    _generation++;
    for (final close in _activeChecks.toList()) {
      close();
    }
    _activeChecks.clear();
    for (final proxy in _proxies.values) {
      await proxy.close();
    }
    _proxies.clear();
    _session.clear();
  }

  void invalidateAddress(String address) {
    final canonical = _address(address).toString();
    _reachability.removeWhere((_, value) => value['address'] == canonical);
  }

  Map<String, dynamic> status(String node, String pack) {
    final value = _reachability[PersonalDesktop.key(node, pack)];
    final cached = _nodes?[node] as Map?;
    if (value == null ||
        value['address'] != cached?['address'] ||
        _clock()
                .difference(DateTime.parse(value['checkedAt'] as String))
                .inSeconds >
            30) {
      return {'status': 'unknown'};
    }
    return {...value};
  }

  Future<Map<String, dynamic>> verify(
    String address,
    String nodeId,
    String packId,
  ) async {
    final generation = _generation;
    final key = PersonalDesktop.key(nodeId, packId);
    final canonical = _address(address).toString();
    final checked = _clock().toUtc().toIso8601String();
    Map<String, dynamic> result(Map<String, dynamic> value) {
      // A slow response at an old address must not replace newer evidence.
      if (generation != _generation ||
          (_nodes?[nodeId] as Map?)?['address'] != canonical) {
        return {'status': 'unknown'};
      }
      return _reachability[key] = {...value, 'address': canonical};
    }

    try {
      final node = await probe(canonical);
      if (node['nodeId'] != nodeId) {
        throw const HandshakeException('Node identity changed');
      }
      final pack = (node['packs'] as List)
          .cast<Map>()
          .where((p) => p['id'] == packId)
          .firstOrNull;
      if (pack == null || pack['access'] == 'closed') {
        return result({
          'status': 'offline',
          'checkedAt': checked,
          'access': pack?['access'] ?? 'unavailable',
        });
      }
      final client = PinnedNodeClient(nodeId);
      final close = client.close;
      _trackCheck(close, generation);
      final deadline = Timer(_requestTimeout, close);
      try {
        var uri = _address(
          address,
        ).replace(scheme: 'https', port: pack['securePort'] as int);
        final pinnedOrigin = uri.origin;
        var code = 0;
        for (var redirects = 0; redirects < 4; redirects++) {
          final response = await client
              .request(uri, method: 'HEAD')
              .timeout(const Duration(seconds: 10));
          code = response.statusCode;
          final location = response.headers.value('location');
          await response.drain<void>().timeout(const Duration(seconds: 10));
          if (![301, 302, 303, 307, 308].contains(code) || location == null)
            break;
          final next = uri.resolve(location);
          if (next.origin != pinnedOrigin) break;
          uri = next;
        }
        return result({
          'status': code == 200
              ? 'available'
              : (pack['access'] == 'password' && code == 401)
              ? 'unknown'
              : 'offline',
          'checkedAt': checked,
          'access': pack['access'],
        });
      } finally {
        deadline.cancel();
        _activeChecks.remove(close);
        close();
      }
    } catch (_) {
      return result({'status': 'offline', 'checkedAt': checked});
    }
  }

  Map<String, dynamic>? _nodes;
  Future<void> _saving = Future.value();
  File get _cacheFile => File(p.join(data.path, 'nearby-nodes.json'));
  Future<Map<String, dynamic>>? _loading;
  Future<Map<String, dynamic>> _cache() async =>
      _nodes ??= await (_loading ??= _loadCache());
  Future<Map<String, dynamic>> _loadCache() async {
    try {
      if (!await _cacheFile.exists()) return {};
      final decoded = jsonDecode(await _cacheFile.readAsString());
      if (decoded is! Map<String, dynamic>) return {};
      return Map.fromEntries(
        decoded.entries.where((entry) {
          final value = entry.value;
          return value is Map<String, dynamic> &&
              value['legacy'] != true &&
              value['nodeId'] == entry.key &&
              RegExp(r'^[a-f0-9]{64}$').hasMatch(entry.key) &&
              value['name'] is String &&
              value['address'] is String &&
              value['lastSeen'] is String &&
              value['packs'] is List;
        }),
      );
    } on FormatException {
      return {};
    } on FileSystemException {
      return {};
    }
  }

  Future<void> _saveCache() async {
    final contents = jsonEncode(await _cache());
    final next = _saving.then((_) async {
      await data.create(recursive: true);
      final temporary = File('${_cacheFile.path}.tmp');
      await temporary.writeAsString(contents, flush: true);
      await temporary.rename(_cacheFile.path);
    });
    _saving = next.catchError((Object _) {});
    await next;
  }

  Future<List<dynamic>> cached() async => (await _cache()).values.toList();
  Future<void> forget(String node, String pack) async {
    final key = '$node:$pack';
    _session.remove(key);
    _invalidSaved.add(key);
    await _proxies.remove(key)?.close();
    await vault.remove(node, pack);
  }

  Future<void> recordLaunch(String id, String pack) async {
    final cache = await _cache();
    final node = cache[id] as Map?;
    if (node != null) {
      node['lastAccessed'] = DateTime.now().toUtc().toIso8601String();
      node['lastPack'] = pack;
      await _saveCache();
    }
  }

  File get _trustFile => File(p.join(data.path, 'trusted-nodes.json'));
  Future<Map<String, dynamic>> _trusted() async => await _trustFile.exists()
      ? jsonDecode(await _trustFile.readAsString()) as Map<String, dynamic>
      : {};
  Uri _address(String address) {
    final uri = Uri.parse(address);
    if (!['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw FormatException(
        'Enter an HTTP(S) node address without credentials',
      );
    }
    return uri.replace(path: '/', query: null, fragment: null);
  }

  Future<Map<String, dynamic>> probe(String address) async {
    final generation = _generation;
    final base = _address(address);
    if (base.scheme != 'http') {
      throw FormatException(
        'Use the node HTTP discovery address; credentials use pinned HTTPS',
      );
    }
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    final closeHttp = () => http.close(force: true);
    _trackCheck(closeHttp, generation);
    final deadline = Timer(_requestTimeout, closeHttp);
    try {
      final request = await http.getUrl(base.resolve('/_lanlet/node'));
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode == 404) {
        await response.drain<void>();
        final legacy = {
          'legacy': true,
          'unverified': true,
          'name': base.host,
          'address': base.toString(),
          'packs': <dynamic>[],
        };
        return legacy;
      }
      if (response.statusCode != 200) {
        throw HttpException('Node metadata unavailable');
      }
      var text = '';
      await for (final part
          in response
              .transform(utf8.decoder)
              .timeout(const Duration(seconds: 10))) {
        text += part;
        if (text.length > 65536) {
          throw FormatException('Node metadata too large');
        }
      }
      final candidate = jsonDecode(text) as Map<String, dynamic>;
      final id = candidate['nodeId'] as String,
          port = candidate['securePort'] as int;
      if (port < 1 || port > 65535) throw FormatException('Invalid node port');
      final secure = base.replace(scheme: 'https', port: port);
      final client = PinnedNodeClient(id);
      final closePinned = client.close;
      _trackCheck(closePinned, generation);
      try {
        final description = await client
            .describe(secure)
            .timeout(const Duration(seconds: 15));
        if (description['name'] is! String || description['packs'] is! List) {
          throw FormatException('Invalid node metadata');
        }
        for (final pack in description['packs'] as List) {
          if (pack is! Map ||
              pack['id'] is! String ||
              pack['name'] is! String ||
              pack['version'] is! String ||
              pack['port'] is! int ||
              pack['port'] < 1 ||
              pack['port'] > 65535 ||
              pack['securePort'] is! int ||
              pack['securePort'] < 1 ||
              pack['securePort'] > 65535 ||
              !['public', 'password', 'closed'].contains(pack['access'])) {
            throw FormatException('Invalid pack metadata');
          }
        }
        final cache = await _cache();
        final previous = cache[id] as Map?;
        if (previous?['address'] != base.toString()) {
          _reachability.removeWhere((key, _) => key.startsWith('$id:'));
        }
        // Changes in policy or service endpoint invalidate prior evidence.
        for (final pack in description['packs'] as List) {
          final key = PersonalDesktop.key(id, pack['id'] as String);
          final oldPack = (previous?['packs'] as List? ?? [])
              .cast<Map>()
              .where((old) => old['id'] == pack['id'])
              .firstOrNull;
          if (_reachability[key]?['access'] != pack['access'] ||
              oldPack?['securePort'] != pack['securePort'] ||
              oldPack?['port'] != pack['port']) {
            _reachability.remove(key);
          }
        }
        final node = <String, dynamic>{
          ...description,
          'address': base.toString(),
          'secureAddress': secure.toString(),
          'trusted': (await _trusted()).containsKey(id),
          'lastSeen': DateTime.now().toUtc().toIso8601String(),
          if (previous?['lastAccessed'] != null)
            'lastAccessed': previous!['lastAccessed'],
          if (previous?['lastPack'] != null) 'lastPack': previous!['lastPack'],
        };
        if (generation != _generation) throw StateError('Check cancelled');
        cache[id] = node;
        await _saveCache();
        return node;
      } finally {
        _activeChecks.remove(closePinned);
        closePinned();
      }
    } finally {
      deadline.cancel();
      _activeChecks.remove(closeHttp);
      closeHttp();
    }
  }

  Future<void> trust(String address, String expectedId) async {
    final node = await probe(address);
    if (node['nodeId'] != expectedId) {
      throw HandshakeException(
        'Node identity changed; verify its fingerprint again',
      );
    }
    final trusted = await _trusted();
    trusted[expectedId] = {'name': node['name']};
    await data.create(recursive: true);
    await _trustFile.writeAsString(jsonEncode(trusted), flush: true);
  }

  /// Downloads stay on pinned HTTPS, including public packs, and never create
  /// a recent visit. Credentials are keyed by both certificate and pack ID.
  Future<Map<String, dynamic>> download(Map<String, dynamic> body) async {
    final address = body['address'] as String;
    final id = body['nodeId'] as String, packId = body['packId'] as String;
    PersonalDesktop.key(id, packId);
    final node = await probe(address);
    if (node['nodeId'] != id) {
      throw const HandshakeException(
        'Node identity changed; credentials were not sent',
      );
    }
    final pack = (node['packs'] as List)
        .cast<Map>()
        .where((p) => p['id'] == packId)
        .firstOrNull;
    if (pack == null || pack['access'] == 'closed') {
      throw StateError('Pack unavailable');
    }
    final key = '$id:$packId';
    String? password;
    if (pack['access'] == 'password') {
      password = body['password'] as String? ?? _session[key];
      if (password == null && !_invalidSaved.contains(key)) {
        try {
          password = await vault.read(id, packId);
        } catch (_) {
          /* Session prompt below. */
        }
      }
      if (password == null) return {'passwordRequired': true};
    }
    final client = PinnedNodeClient(id);
    try {
      final uri = Uri.parse(
        node['secureAddress'] as String,
      ).resolve('/packs/$packId.zip');
      final response = await client
          .request(uri, password: password)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 401) {
        await response.drain<void>().timeout(const Duration(seconds: 10));
        _session.remove(key);
        _invalidSaved.add(key);
        try {
          await vault.remove(id, packId);
        } catch (_) {}
        return {'passwordRequired': true, 'rejected': true};
      }
      if (response.statusCode != 200) {
        throw HttpException('Download unavailable (${response.statusCode})');
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        if (bytes.length + chunk.length > 64 * 1024 * 1024) {
          throw const FormatException('Download exceeds 64 MiB');
        }
        bytes.addAll(chunk);
      }
      if (password != null) _session[key] = password;
      return {'bytes': bytes};
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> open(
    Map<String, dynamic> body, {
    Future<void> Function()? onNavigation,
  }) async {
    final node = await probe(body['address'] as String);
    if (node['legacy'] == true) {
      throw StateError('This older node supports public browser visits only');
    }
    final id = body['nodeId'] as String, packId = body['packId'] as String;
    if (node['nodeId'] != id) {
      throw HandshakeException(
        'Node identity changed; passwords were not sent',
      );
    }
    final pack = (node['packs'] as List)
        .cast<Map>()
        .where((p) => p['id'] == packId)
        .firstOrNull;
    if (pack == null) throw FormatException('Pack unavailable');
    if (pack['access'] == 'closed') throw StateError('Pack is closed');
    final base = _address(body['address'] as String);
    if (pack['access'] == 'public') {
      final reachability = await verify(body['address'] as String, id, packId);
      if (reachability['status'] != 'available' ||
          reachability['access'] != 'public') {
        throw StateError(
          'Pack availability or access changed; refresh before opening',
        );
      }
      return {'url': base.replace(port: pack['port'] as int).toString()};
    }
    final key = '$id:$packId';
    String? password = body['password'] as String? ?? _session[key];
    String? vaultWarning;
    if (password == null && !_invalidSaved.contains(key)) {
      try {
        password = await vault.read(id, packId);
      } catch (e) {
        vaultWarning =
            'OS credential store unavailable; enter a password for this session. $e';
      }
    }
    if (password == null) {
      return {
        'passwordRequired': true,
        if (vaultWarning != null) 'warning': vaultWarning,
      };
    }
    final pinned = PinnedNodeClient(id);
    try {
      final secure = base.replace(
        scheme: 'https',
        port: pack['securePort'] as int,
      );
      final response = await pinned.request(
        secure.resolve('/_lanlet/session'),
        method: 'POST',
        password: password,
      );
      if (response.statusCode == 401) {
        await response.drain<void>();
        _session.remove(key);
        _invalidSaved.add(key);
        try {
          await vault.remove(id, packId);
        } catch (_) {
          /* Re-prompt even if the locked vault cannot clear. */
        }
        return {'passwordRequired': true, 'rejected': true};
      }
      if (response.statusCode != 200) {
        await response.drain<void>();
        throw HttpException('Access unavailable (${response.statusCode})');
      }
      await response.drain<void>().timeout(const Duration(seconds: 10));
      _session[key] = password;
      _reachability[PersonalDesktop.key(id, packId)] = {
        'status': 'available',
        'access': 'password',
        'checkedAt': _clock().toUtc().toIso8601String(),
        'address': base.toString(),
      };
      String? warning;
      if (body['remember'] == true) {
        if (!(await _trusted()).containsKey(id)) {
          throw StateError('Confirm node trust before saving credentials');
        }
        try {
          await vault.write(id, packId, password);
          _invalidSaved.remove(key);
        } catch (e) {
          warning = '$e';
        }
      }
      final port = await _proxyPort(key);
      await _proxies.remove(key)?.close();
      final proxy = await PinnedPackProxy.start(
        secure,
        id,
        password,
        port: port,
        browserBootstrap: true,
        onNavigation: onNavigation,
        onRevoked: (status) async {
          _session.remove(key);
          _invalidSaved.add(key);
          _reachability[key] = {
            'status': 'unknown',
            'access': 'password',
            'checkedAt': _clock().toUtc().toIso8601String(),
            'address': base.toString(),
          };
          try {
            await vault.remove(id, packId);
          } catch (_) {}
        },
      );
      _proxies[key] = proxy;
      return {
        'url': proxy.launchUrl.toString(),
        'launchTracked': true,
        if (warning != null) 'warning': warning,
      };
    } finally {
      pinned.close();
    }
  }
}
