import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:lanlet_core/lanlet_core.dart';

import 'pack_presence.dart';

export 'package:lanlet_core/lanlet_core.dart' show PinnedPackProxy;

class NetworkNodes {
  NetworkNodes(this.file);
  final File file;
  final Map<String, Map<String, dynamic>> nodes = {};
  final Map<String, int> ports = {};
  final Map<String, PinnedPackProxy> _proxies = {};

  bool recovered = false;
  bool _reservationsUnavailable = false;
  File get _reservations => File('${file.path}.ports.json');

  Uri _rootAddress(Uri address) => Uri(
    scheme: address.scheme,
    host: address.host,
    port: address.port,
    path: '/',
  );

  Map<String, int> _readPorts(Object? value) {
    if (value is! Map) {
      throw const FormatException('Invalid origin reservations');
    }
    final result = <String, int>{};
    for (final entry in value.entries) {
      if (entry.key is! String ||
          !RegExp(
            r'^[a-f0-9]{64}/[a-z0-9]+(?:[.-][a-z0-9]+)*$',
          ).hasMatch(entry.key as String) ||
          entry.value is! int ||
          entry.value < 41000 ||
          entry.value >= 53000 ||
          result.containsValue(entry.value)) {
        throw const FormatException('Invalid origin reservation');
      }
      result[entry.key as String] = entry.value as int;
    }
    return result;
  }

  bool _validNode(Object? key, Object? value) {
    if (key is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        value is! Map ||
        value['nodeId'] != key ||
        value['name'] is! String ||
        value['address'] is! String ||
        value['packs'] is! List) {
      return false;
    }
    final address = Uri.tryParse(value['address'] as String);
    if (address == null ||
        !['http', 'https'].contains(address.scheme) ||
        address.host.isEmpty ||
        address.userInfo.isNotEmpty) {
      return false;
    }
    return (value['packs'] as List).every(
      (pack) =>
          pack is Map &&
          pack['id'] is String &&
          pack['name'] is String &&
          pack['version'] is String &&
          pack['securePort'] is int &&
          pack['securePort'] > 0 &&
          pack['securePort'] <= 65535 &&
          ['public', 'password', 'closed'].contains(pack['access']),
    );
  }

  Future<void> load() async {
    final hadCache = await file.exists();
    final hadReservations = await _reservations.exists();
    if (!hadCache && !hadReservations) return;
    Map? value;
    try {
      if (hadCache) value = jsonDecode(await file.readAsString()) as Map;
    } catch (_) {
      recovered = true;
    }
    var readReservations = false;
    if (hadReservations) {
      try {
        ports.addAll(
          _readPorts(jsonDecode(await _reservations.readAsString())),
        );
        readReservations = true;
      } catch (_) {
        recovered = true;
      }
    }
    if (!readReservations &&
        value != null &&
        value['reservationsUnavailable'] != true) {
      try {
        ports.addAll(_readPorts(value['ports']));
        readReservations = true;
      } catch (_) {
        recovered = true;
      }
    }
    _reservationsUnavailable = !readReservations;
    try {
      final entries = value?['nodes'];
      if (entries is! Map ||
          !entries.entries.every(
            (entry) => _validNode(entry.key, entry.value),
          )) {
        throw const FormatException('Invalid recent nodes');
      }
      nodes.addAll(
        entries.map(
          (key, node) =>
              MapEntry(key as String, Map<String, dynamic>.from(node as Map)),
        ),
      );
      // Old clients persisted an empty query and fragment ("/?#"). Keep the
      // verified identity and history while repairing only its base address.
      for (final node in nodes.values) {
        node['address'] = _rootAddress(
          Uri.parse(node['address'] as String),
        ).toString();
      }
    } catch (_) {
      nodes.clear();
      recovered = true;
    }
    // Migrate valid legacy reservations separately so corrupt history cannot
    // silently assign an old browser origin to a different remote app.
    if (readReservations && !hadReservations) await _save();
  }

  Future<void> _saveTail = Future.value();
  Future<void> save() {
    final work = _saveTail.then((_) => _save());
    _saveTail = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }

  Future<void> _save() async {
    if (!_reservationsUnavailable) {
      final reserved = File('${_reservations.path}.tmp');
      await reserved.writeAsString(jsonEncode(ports), flush: true);
      await reserved.rename(_reservations.path);
    }
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'nodes': nodes,
        'ports': ports,
        'reservationsUnavailable': _reservationsUnavailable,
      }),
      flush: true,
    );
    await temp.rename(file.path);
  }

  /// Discovery addresses and labels are untrusted until TLS proves this ID.
  Future<Map<String, dynamic>> inspect(
    Uri address, {
    String? expectedId,
    Duration? timeout,
  }) async {
    final deadline = timeout ?? const Duration(seconds: 10);
    final lookup = HttpClient()
      ..connectionTimeout = timeout ?? const Duration(seconds: 8);
    Map<String, dynamic> hint;
    try {
      final request = await lookup
          .getUrl(_rootAddress(address).replace(path: '/_lanlet/node'))
          .timeout(deadline);
      request.followRedirects = false;
      final response = await request.close().timeout(deadline);
      if (response.statusCode != 200) {
        throw const FormatException('目标未提供可验证的 Lanlet 节点身份');
      }
      final bytes = await response
          .fold<List<int>>([], (b, n) {
            if (b.length + n.length > 1024 * 1024) {
              throw const FormatException('节点信息过大');
            }
            return b..addAll(n);
          })
          .timeout(deadline);
      hint = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } finally {
      lookup.close(force: true);
    }
    final id = hint['nodeId'] as String;
    if (expectedId != null && id != expectedId) {
      throw const HandshakeException('节点身份发生变化，已停止连接；请通过新邀请重新核对身份');
    }
    final securePort = hint['securePort'] as int;
    if (securePort < 1 || securePort > 65535) {
      throw const FormatException('无效节点端口');
    }
    final client = PinnedNodeClient(id);
    try {
      final verified = await client
          .describe(Uri(scheme: 'https', host: address.host, port: securePort))
          .timeout(deadline);
      return {
        ...verified,
        'address': _rootAddress(address).toString(),
        'lastSeen': DateTime.now().toIso8601String(),
      };
    } finally {
      client.close();
    }
  }

  Future<void> remember(Map<String, dynamic> node) async {
    nodes[node['nodeId'] as String] = node;
    await save();
  }

  Future<void> forget(String id) async {
    nodes.remove(id);
    for (final key
        in _proxies.keys.where((key) => key.startsWith('$id/')).toList()) {
      await _proxies.remove(key)!.close();
    }
    // Retain port tombstones: another node must never inherit browser data.
    await save();
  }

  Future<PackPresence> probePack(PackProbeTarget target) async {
    Future<PackPresence> head() async {
      if (target.pack['securePort'] == 0) return PackPresence.unreachable;
      final client = PinnedNodeClient(target.node['nodeId'] as String);
      final budget = Timer(const Duration(seconds: 4), client.close);
      try {
        var uri = Uri(
          scheme: 'https',
          host: Uri.parse(target.node['address'] as String).host,
          port: target.pack['securePort'] as int,
          path: '/',
        );
        final origin = uri.origin;
        for (var redirects = 0; redirects < 4; redirects++) {
          final response = await client
              .request(uri, method: 'HEAD')
              .timeout(const Duration(seconds: 3));
          final status = response.statusCode,
              location = response.headers.value('location');
          await response.drain<void>().timeout(const Duration(seconds: 1));
          if ([301, 302, 303, 307, 308].contains(status) && location != null) {
            final next = uri.resolve(location);
            if (next.origin != origin || next.userInfo.isNotEmpty) {
              return PackPresence.unreachable;
            }
            uri = next;
            continue;
          }
          if (status >= 200 && status < 300) return PackPresence.available;
          if (status == 401) return PackPresence.locked;
          if (status == 403 || status == 404) return PackPresence.closed;
          if (status == 405) return PackPresence.unknown;
          return PackPresence.unreachable;
        }
        return PackPresence.unreachable;
      } catch (_) {
        return PackPresence.unreachable;
      } finally {
        budget.cancel();
        client.close();
      }
    }

    final result = await head();
    if (result != PackPresence.unreachable) return result;
    // A restarted peer may advertise a new secure port. Refresh its descriptor
    // with the same pinned identity, without ever reading saved credentials.
    try {
      final id = target.node['nodeId'] as String;
      final address = target.node['address'] as String;
      final verified = await inspect(
        Uri.parse(address),
        expectedId: id,
        timeout: const Duration(seconds: 2),
      );
      if (nodes[id] != null && nodes[id]!['address'] != address) {
        return PackPresence.unknown;
      }
      final matches = (verified['packs'] as List).whereType<Map>().where(
        (p) => p['id'] == target.pack['id'],
      );
      await remember(verified);
      if (matches.isEmpty) return PackPresence.closed;
      final fresh = Map<String, dynamic>.from(matches.first);
      if (fresh['securePort'] == target.pack['securePort']) return result;
      target.node
        ..clear()
        ..addAll(verified);
      target.pack
        ..clear()
        ..addAll(fresh);
      return await head();
    } catch (_) {
      return result;
    }
  }

  Future<Uri> open(
    Map<String, dynamic> node,
    Map<String, dynamic> pack,
    String? password, {
    Future<void> Function(int status)? onRevoked,
  }) async {
    if (_reservationsUnavailable) {
      throw const FormatException(
        '远程访问记录损坏，无法安全恢复网页存档。仍可使用本机应用，或在普通浏览器中访问远程地址。',
      );
    }
    final id = node['nodeId'] as String;
    final key = '$id/${pack['id']}';
    final remote = Uri(
      scheme: 'https',
      host: Uri.parse(node['address'] as String).host,
      port: pack['securePort'] as int,
    );
    if (!ports.containsKey(key)) {
      var port =
          41000 +
          int.parse(
                sha256.convert(utf8.encode(key)).toString().substring(0, 6),
                radix: 16,
              ) %
              12000;
      final used = ports.values.toSet();
      if (used.length >= 12000) throw StateError('本机访问端口已用尽');
      while (used.contains(port)) {
        port = 41000 + (port - 41000 + 1) % 12000;
      }
      ports[key] = port;
      await save();
    }
    await _proxies.remove(key)?.close();
    final proxy = await PinnedPackProxy.start(
      remote,
      id,
      password,
      port: ports[key]!,
      onRevoked: onRevoked,
    );
    _proxies[key] = proxy;
    return proxy.launchUrl;
  }

  Future<void> close() async {
    for (final proxy in _proxies.values) {
      await proxy.close();
    }
    _proxies.clear();
  }
}
