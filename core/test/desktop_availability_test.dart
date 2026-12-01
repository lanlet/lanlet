import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:lanlet_core/src/desktop/client.dart';
import 'package:lanlet_core/src/desktop/manager.dart';
import 'package:lanlet_core/src/desktop/vault.dart';
import 'package:test/test.dart';

Future<PackStore> fixture(Directory root) async {
  final store = PackStore(root);
  await root.create(recursive: true);
  final zip = Archive();
  for (final item in {
    'manifest.json': jsonEncode({
      'id': 'test.availability',
      'name': 'Availability',
      'version': '1.0.0',
      'entry': 'app/index.html',
    }),
    'app/index.html': '<h1>Available</h1>',
  }.entries) {
    zip.addFile(ArchiveFile.bytes(item.key, utf8.encode(item.value)));
  }
  await store.install(
    await File('${root.path}/pack.zip').writeAsBytes(ZipEncoder().encode(zip)),
  );
  return store;
}

Future<Map> state(DesktopManager manager) async {
  final http = HttpClient();
  try {
    final request = await http.getUrl(Uri.parse('${manager.origin}/api/state'));
    request.headers.set('Authorization', 'Bearer ${manager.token}');
    final response = await request.close();
    expect(response.statusCode, 200);
    return jsonDecode(await utf8.decoder.bind(response).join()) as Map;
  } finally {
    http.close(force: true);
  }
}

Future<void> until(Future<bool> Function() check, Duration limit) async {
  final deadline = DateTime.now().add(limit);
  while (!await check()) {
    if (DateTime.now().isAfter(deadline))
      fail('Availability did not update before deadline');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  test(
    'trickling metadata cannot keep a check slot alive past its hard deadline',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'availability-trickle-',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      Timer? trickle;
      var chunks = 0;
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write('{');
        await request.response.flush();
        trickle = Timer.periodic(const Duration(milliseconds: 30), (_) async {
          try {
            chunks++;
            request.response.write(' ');
            await request.response.flush();
          } catch (_) {
            trickle?.cancel();
          }
        });
      });
      final client = DesktopClient(
        root,
        DesktopVault('missing', 'unused'),
        requestTimeout: const Duration(milliseconds: 400),
      );
      try {
        final watch = Stopwatch()..start();
        await expectLater(
          client.probe('http://127.0.0.1:${server.port}/'),
          throwsA(isA<Exception>()),
        );
        expect(chunks, greaterThan(1));
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      } finally {
        trickle?.cancel();
        await client.close();
        await server.close(force: true);
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'availability expires and address/discovery changes invalidate previous green evidence',
    () async {
      final root = await Directory.systemTemp.createTemp('availability-ttl-');
      final store = await fixture(Directory('${root.path}/host'));
      var host = await LanletHost.start(store, port: 0, shared: true);
      var now = DateTime.utc(2026, 1, 1);
      final client = DesktopClient(
        Directory('${root.path}/client'),
        DesktopVault('missing', 'unused'),
        clock: () => now,
      );
      final address = 'http://127.0.0.1:${host.port}/';
      try {
        expect(
          (await client.verify(
            address,
            host.nodeId,
            'test.availability',
          ))['status'],
          'available',
        );
        expect(
          client.status(host.nodeId, 'test.availability')['status'],
          'available',
        );
        now = now.add(const Duration(seconds: 31));
        expect(
          client.status(host.nodeId, 'test.availability')['status'],
          'unknown',
        );
        await client.verify(address, host.nodeId, 'test.availability');
        await host.close();
        host = await LanletHost.start(store, port: 0, shared: true);
        final changed = 'http://127.0.0.1:${host.port}/';
        expect(changed, isNot(address));
        await client.probe(changed);
        expect(
          client.status(host.nodeId, 'test.availability')['status'],
          'unknown',
        );
        expect(
          (await client.verify(
            changed,
            host.nodeId,
            'test.availability',
          ))['status'],
          'available',
        );
        client.invalidateAddress(changed);
        expect(
          client.status(host.nodeId, 'test.availability')['status'],
          'unknown',
        );
      } finally {
        await client.close();
        await host.close();
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'Home favorites automatically verify then become offline without Discover or launch',
    () async {
      final root = await Directory.systemTemp.createTemp('availability-home-');
      final host = await LanletHost.start(
        await fixture(Directory('${root.path}/host')),
        port: 0,
        shared: true,
      );
      final manager = await DesktopManager.start(
        PackStore(Directory('${root.path}/client')),
        assets: Directory('../desktop').absolute.path,
        port: 0,
        catalogPort: 0,
      );
      try {
        final address = 'http://127.0.0.1:${host.port}/',
            key = '${host.nodeId}:test.availability';
        await manager.client.probe(address);
        await manager.personal.remember(
          nodeId: host.nodeId,
          packId: 'test.availability',
          name: 'Availability',
          address: address,
        );
        await manager.personal.pin(key, true);
        await until(() async {
          final current = await state(manager);
          return current['knownNodes'][0]['packs'][0]['status'] == 'available';
        }, const Duration(seconds: 5));
        expect((await manager.personal.snapshot())['recents'], isEmpty);
        await host.close();
        await until(() async {
          final current = await state(manager);
          return current['knownNodes'][0]['packs'][0]['status'] == 'offline';
        }, const Duration(seconds: 20));
        expect((await manager.personal.snapshot())['favorites'], [key]);
        expect((await manager.personal.snapshot())['recents'], isEmpty);
      } finally {
        await manager.close();
        await host.close();
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'at most two hanging Home probes run and management stays responsive',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'availability-bounded-',
      );
      final stalled = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      stalled.listen((request) {
        requests++;
      });
      final address = 'http://127.0.0.1:${stalled.port}/';
      final cache = <String, dynamic>{};
      final store = PackStore(root),
          personal = PersonalDesktop(PackStore(root));
      for (var i = 1; i <= 3; i++) {
        final id = '$i' * 64;
        cache[id] = {
          'nodeId': id,
          'name': 'Peer $i',
          'address': address,
          'lastSeen': DateTime.now().toIso8601String(),
          'packs': [
            {
              'id': 'demo',
              'name': 'Demo',
              'version': '1.0.0',
              'port': 30001,
              'securePort': 40001,
              'access': 'public',
            },
          ],
        };
        await personal.remember(
          nodeId: id,
          packId: 'demo',
          name: 'Demo',
          address: address,
        );
        await personal.pin('$id:demo', true);
      }
      await File(
        '${root.path}/nearby-nodes.json',
      ).writeAsString(jsonEncode(cache));
      final manager = await DesktopManager.start(
        store,
        assets: Directory('../desktop').absolute.path,
        port: 0,
        catalogPort: 0,
      );
      try {
        await state(manager);
        await until(() async => requests == 2, const Duration(seconds: 3));
        final watch = Stopwatch()..start();
        final current = await state(manager);
        expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
        expect(current['personal']['favorites'].length, 3);
        await personal.aliasNode('1' * 64, 'Still responsive');
        expect(requests, 2);
        expect((await personal.snapshot())['recents'], isEmpty);
      } finally {
        try {
          await manager.close().timeout(const Duration(seconds: 2));
        } finally {
          await stalled.close(force: true);
        }
        await root.delete(recursive: true);
      }
    },
  );
}
