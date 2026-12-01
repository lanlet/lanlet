import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/network_nodes.dart';
import 'package:lanlet/pack_presence.dart';
import 'package:lanlet_core/lanlet_core.dart';

void main() {
  late Directory directory;
  late NodeIdentity identity;
  late HttpServer upstream;
  late PinnedPackProxy proxy;
  late HttpClient client;
  late String cookie;
  var receivedCredentials = 0;
  var upstreamStatus = 200;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lanlet-proxy-');
    identity = await NodeIdentity.load(
      PackStore(Directory('${directory.path}/store')),
    );
    upstream = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      identity.context(),
    );
    receivedCredentials = 0;
    upstreamStatus = 200;
    upstream.listen((request) async {
      if (request.headers.value('authorization') !=
          'Basic ${base64Encode(utf8.encode('lanlet:secret'))}') {
        request.response.statusCode = 401;
        await request.response.close();
        return;
      }
      receivedCredentials++;
      if (upstreamStatus != 200) {
        request.response.statusCode = upstreamStatus;
        request.response.write(
          '<form>UPSTREAM LOGIN SHOULD NEVER APPEAR</form>',
        );
        await request.response.close();
        return;
      }
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen(socket.add);
        return;
      }
      if (request.headers.value('range') == 'bytes=1-3') {
        request.response.statusCode = 206;
        request.response.headers.set('content-range', 'bytes 1-3/5');
        request.response.add([1, 2, 3]);
      } else {
        request.response.headers.contentType = ContentType.binary;
        request.response.add([0, 1, 2, 3, 4]);
      }
      await request.response.close();
    });
    proxy = await PinnedPackProxy.start(
      Uri(scheme: 'https', host: '127.0.0.1', port: upstream.port),
      identity.nodeId,
      'secret',
      port: 0,
    );
    client = HttpClient();
    final request = await client.getUrl(proxy.launchUrl);
    request.followRedirects = false;
    final response = await request.close();
    expect(response.statusCode, 303);
    expect(response.cookies.single.httpOnly, isTrue);
    cookie = '${response.cookies.single.name}=${response.cookies.single.value}';
    await response.drain<void>();
  });
  tearDown(() async {
    client.close(force: true);
    await proxy.close();
    await upstream.close(force: true);
    await directory.delete(recursive: true);
  });

  test(
    'catalog liveness does not imply pack availability and HEAD never sends credentials',
    () async {
      final httpCatalog = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final secureCatalog = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        identity.context(),
      );
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final appPort = reservation.port;
      await reservation.close();
      final metadata = <String, dynamic>{
        'protocol': 1,
        'nodeId': identity.nodeId,
        'name': 'Reachable catalog',
        'port': httpCatalog.port,
        'securePort': secureCatalog.port,
        'packs': [
          <String, dynamic>{
            'id': 'probe.app',
            'name': 'Probe app',
            'version': '1.0.0',
            'port': appPort,
            'securePort': appPort,
            'access': 'public',
          },
        ],
      };
      var catalogs = 0, sentCredentials = 0, requests = 0, locked = false;
      var redirect = '', foreignRedirects = 0;
      void catalog(HttpRequest request) {
        if (request.uri.path == '/tracker') foreignRedirects++;
        catalogs++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(metadata));
        unawaited(request.response.close());
      }

      httpCatalog.listen(catalog);
      secureCatalog.listen(catalog);
      addTearDown(() => httpCatalog.close(force: true));
      addTearDown(() => secureCatalog.close(force: true));
      final cache = NetworkNodes(File('${directory.path}/probe-cache.json'));
      final node = await cache.inspect(
        Uri.parse('http://127.0.0.1:${httpCatalog.port}/'),
      );
      await cache.remember(node);
      final item = PackProbeTarget(
        node,
        Map<String, dynamic>.from((node['packs'] as List).single as Map),
      );
      expect(await cache.probePack(item), PackPresence.unreachable);
      expect(
        catalogs,
        greaterThanOrEqualTo(4),
      ); // Both public hint and pinned descriptor answered.
      final app = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        appPort,
        identity.context(),
      );
      addTearDown(() => app.close(force: true));
      app.listen((request) {
        requests++;
        if (request.headers.value('authorization') != null) sentCredentials++;
        expect(request.method, 'HEAD');
        request.response.statusCode = locked ? 401 : 200;
        if (!locked && request.uri.path == '/' && redirect.isNotEmpty) {
          request.response.statusCode = 302;
          request.response.headers.set(
            'location',
            redirect == 'same'
                ? '/nested/index.html'
                : 'https://127.0.0.1:${secureCatalog.port}/tracker',
          );
        }
        unawaited(request.response.close());
      });
      expect(await cache.probePack(item), PackPresence.available);
      locked = true;
      expect(await cache.probePack(item), PackPresence.locked);
      expect(requests, 2);
      locked = false;
      final missing = PackProbeTarget(node, {
        'id': 'probe.app',
        'securePort': 0,
        'access': 'unknown',
      });
      expect(await cache.probePack(missing), PackPresence.available);
      expect(missing.pack['securePort'], appPort);
      redirect = 'same';
      expect(await cache.probePack(item), PackPresence.available);
      redirect = 'cross';
      expect(await cache.probePack(item), PackPresence.unreachable);
      expect(foreignRedirects, 0);
      expect(sentCredentials, 0);
    },
  );

  test(
    'capability required; Host/Origin reject other local applications',
    () async {
      var request = await client.getUrl(proxy.url);
      expect((await request.close()).statusCode, 403);
      request = await client.getUrl(proxy.url);
      request.headers.set('cookie', cookie);
      request.headers.set('origin', 'http://127.0.0.1:21000');
      expect((await request.close()).statusCode, 403);
      request = await client.getUrl(proxy.url);
      request.headers.set('cookie', cookie);
      request.headers.set('host', 'attacker.invalid');
      expect((await request.close()).statusCode, 403);
      expect(receivedCredentials, 0);
    },
  );

  test(
    'pinned authenticated streaming preserves Range download response',
    () async {
      final request = await client.getUrl(proxy.url);
      request.headers.set('cookie', cookie);
      request.headers.set('range', 'bytes=1-3');
      final response = await request.close();
      expect(response.statusCode, 206);
      expect(response.headers.value('content-range'), 'bytes 1-3/5');
      expect(await response.fold<List<int>>([], (a, b) => a..addAll(b)), [
        1,
        2,
        3,
      ]);
      expect(receivedCredentials, 1);
    },
  );

  test(
    'WebSockets use capability, same-origin checks and pinned upstream TLS',
    () async {
      final socket = await WebSocket.connect(
        proxy.url.replace(scheme: 'ws').toString(),
        headers: {'Cookie': cookie, 'Origin': proxy.url.origin},
      );
      final reply = socket.first;
      socket.add('hello pinned node');
      expect(await reply, 'hello pinned node');
      await socket.close();
      expect(receivedCredentials, 1);
    },
  );

  test('changed certificate sends no reusable password', () async {
    await proxy.close();
    proxy = await PinnedPackProxy.start(
      Uri(scheme: 'https', host: '127.0.0.1', port: upstream.port),
      '0' * 64,
      'secret',
      port: 0,
    );
    final launch = await client.getUrl(proxy.launchUrl);
    launch.followRedirects = false;
    final opened = await launch.close();
    final value = opened.cookies.single;
    await opened.drain<void>();
    final request = await client.getUrl(proxy.url);
    request.headers.set('cookie', '${value.name}=${value.value}');
    expect((await request.close()).statusCode, 502);
    expect(receivedCredentials, 0);
  });

  test(
    'real Host discovery, upload and WebSocket preserve pinned identity and origin',
    () async {
      final store = PackStore(Directory('${directory.path}/real-host'));
      final installed = await store.install(
        File('test/fixtures/confirm-1.0.0.zip'),
      );
      final host = await LanletHost.start(store, port: 0);
      addTearDown(host.close);
      await host.setNodeName('Verified Friend');
      await host.setAccess(
        installed.id,
        PackAccess.password,
        password: 'secret',
      );
      final cache = NetworkNodes(File('${directory.path}/cache.json'));
      final info = await cache.inspect(
        Uri(scheme: 'http', host: '127.0.0.1', port: host.port),
      );
      expect(info['nodeId'], host.nodeId);
      expect(info['name'], 'Verified Friend');
      final canonicalAddress = Uri.parse(info['address'] as String);
      expect(canonicalAddress.hasQuery, isFalse);
      expect(canonicalAddress.hasFragment, isFalse);
      await cache.remember({...info, 'address': '${info['address']}?#'});
      final restored = NetworkNodes(cache.file);
      await restored.load();
      expect(restored.nodes[host.nodeId]!['address'], info['address']);
      final personal = PersonalDesktop(store);
      await personal.remember(
        nodeId: host.nodeId,
        packId: installed.id,
        name: installed.name,
        nodeName: info['name'] as String,
        address: restored.nodes[host.nodeId]!['address'] as String,
      );
      expect(
        (await personal.snapshot())['entries'],
        contains(PersonalDesktop.key(host.nodeId, installed.id)),
      );

      await expectLater(
        cache.inspect(
          Uri(scheme: 'http', host: '127.0.0.1', port: host.port),
          expectedId: '0' * 64,
        ),
        throwsA(isA<HandshakeException>()),
      );
      await proxy.close();
      proxy = await PinnedPackProxy.start(
        host.secureUrl(installed.id),
        host.nodeId,
        'secret',
        port: 0,
      );
      final launch = await client.getUrl(proxy.launchUrl);
      launch.followRedirects = false;
      final response = await launch.close();
      final session = response.cookies.single;
      cookie = '${session.name}=${session.value}';
      await response.drain<void>();
      final upload = await client.postUrl(
        proxy.url.resolve('/_lanlet/files?name=proxy-test.txt'),
      );
      upload.headers.set('cookie', cookie);
      upload.headers.set('origin', proxy.url.origin);
      upload.headers.set(
        'referer',
        proxy.url.resolve('/app/page.html').toString(),
      );
      upload.headers.set('sec-fetch-site', 'same-origin');
      upload.headers.contentType = ContentType.binary;
      upload.write('streamed through verified proxy');
      final uploaded = await upload.close();
      expect(uploaded.statusCode, 201);
      await uploaded.drain<void>();
      final socket = await WebSocket.connect(
        proxy.url
            .resolve('/_lanlet/ws?channel=proxy')
            .replace(scheme: 'ws')
            .toString(),
        headers: {'Cookie': cookie, 'Origin': proxy.url.origin},
      );
      final hello = jsonDecode(await socket.first as String) as Map;
      expect(hello['type'], 'welcome');
      await socket.close();
    },
  );

  for (final status in [401, 403]) {
    test(
      'authoritative $status revokes once and stops all cached credential retries',
      () async {
        await proxy.close();
        final revoked = <int>[];
        proxy = await PinnedPackProxy.start(
          Uri(scheme: 'https', host: '127.0.0.1', port: upstream.port),
          identity.nodeId,
          'secret',
          port: 0,
          onRevoked: (value) async {
            revoked.add(value);
          },
        );
        final launch = await client.getUrl(proxy.launchUrl);
        launch.followRedirects = false;
        final opened = await launch.close();
        final session = opened.cookies.single;
        await opened.drain<void>();
        upstreamStatus = status;
        for (var attempt = 0; attempt < 3; attempt++) {
          final request = await client.getUrl(proxy.url);
          request.headers.set('cookie', '${session.name}=${session.value}');
          final response = await request.close();
          expect(response.statusCode, 403);
          final html = await utf8.decoder.bind(response).join();
          expect(html, contains('返回 Lanlet'));
          expect(html, isNot(contains('UPSTREAM LOGIN')));
        }
        expect(revoked, [status]);
        expect(receivedCredentials, 1);
      },
    );
  }

  test(
    'malformed node metadata recovers while preserving legacy origin reservations',
    () async {
      final file = File('${directory.path}/bad-nodes.json');
      final key = '${identity.nodeId}/example';
      await file.writeAsString(
        jsonEncode({
          'nodes': 'broken',
          'ports': {key: 42500},
        }),
      );
      final cache = NetworkNodes(file);
      await cache.load();
      expect(cache.recovered, isTrue);
      expect(cache.nodes, isEmpty);
      expect(cache.ports[key], 42500);
      expect(await File('${file.path}.ports.json').exists(), isTrue);
      await file.writeAsString('{corrupt JSON');
      final reloaded = NetworkNodes(file);
      await reloaded.load();
      expect(reloaded.nodes, isEmpty);
      expect(reloaded.ports[key], 42500);
    },
  );

  test(
    'fully corrupt legacy history cannot abort local startup or recycle unknown remote origins',
    () async {
      final file = File('${directory.path}/corrupt-nodes.json');
      await file.writeAsString('{broken');
      final cache = NetworkNodes(file);
      await cache.load();
      expect(cache.recovered, isTrue);
      expect(cache.nodes, isEmpty);
      await expectLater(cache.open({}, {}, null), throwsFormatException);
      final localStore = PackStore(
        Directory('${directory.path}/unaffected-packs'),
      );
      final installed = await localStore.install(
        File('test/fixtures/confirm-1.0.0.zip'),
      );
      final host = await LanletHost.start(localStore, port: 0);
      addTearDown(host.close);
      final response = await (await client.getUrl(
        host.localUrl(installed.id),
      )).close();
      expect(response.statusCode, 200);
      await response.drain<void>();
    },
  );

  test('forgetting a node preserves origin reservations', () async {
    final cache = NetworkNodes(File('${directory.path}/nodes.json'));
    cache.ports['${identity.nodeId}/example'] = 42123;
    await cache.remember({
      'nodeId': identity.nodeId,
      'name': 'friend',
      'packs': [],
    });
    await cache.forget(identity.nodeId);
    final reload = NetworkNodes(cache.file);
    await reload.load();
    expect(reload.nodes, isEmpty);
    expect(reload.ports['${identity.nodeId}/example'], 42123);
  });
}
