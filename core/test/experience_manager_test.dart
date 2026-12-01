import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:lanlet_core/src/desktop/client.dart';
import 'package:lanlet_core/src/desktop/manager.dart';
import 'package:lanlet_core/src/desktop/vault.dart';
import 'package:test/test.dart';

Future<void> install(PackStore store, {String id = 'test.game'}) async {
  final zip = Archive();
  for (final item in <String, List<int>>{
    'manifest.json': utf8.encode(
      jsonEncode({
        'id': id,
        'name': 'Test game',
        'version': '1.0.0',
        'entry': 'index.html',
        'icon': 'icon.png',
      }),
    ),
    'index.html': utf8.encode('Game'),
    'icon.png': await File('test/fixtures/icons/custom.png').readAsBytes(),
  }.entries) {
    zip.addFile(ArchiveFile.bytes(item.key, item.value));
  }
  await store.root.create(recursive: true);
  await store.install(
    await File(
      '${store.root.path}/test.zip',
    ).writeAsBytes(ZipEncoder().encode(zip)),
  );
}

void main() {
  test(
    'manager isolates personal APIs, preserves offline metadata and confirms only launched remote visits',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'manager-experience-',
      );
      final local = PackStore(Directory('${directory.path}/local'));
      final remote = PackStore(Directory('${directory.path}/remote'));
      await install(local, id: 'test.local');
      await install(remote);
      final host = await LanletHost.start(remote, port: 0, shared: true);
      final manager = await DesktopManager.start(
        local,
        assets: Directory('../desktop').absolute.path,
        port: 0,
        catalogPort: 0,
      );
      final http = HttpClient();
      Future<HttpClientResponse> call(
        String route, [
        Map<String, dynamic>? body,
        bool auth = true,
      ]) async {
        final request = await http.openUrl(
          body == null ? 'GET' : 'POST',
          Uri.parse('${manager.origin}/api/$route'),
        );
        if (auth) {
          request.headers.set('Authorization', 'Bearer ${manager.token}');
        }
        if (body != null) {
          request.headers.set('Origin', manager.origin);
          request.write(jsonEncode(body));
        }
        return request.close();
      }

      Future<Map<String, dynamic>> json(
        String route, [
        Map<String, dynamic>? body,
      ]) async {
        final response = await call(route, body);
        expect(response.statusCode, 200, reason: route);
        return jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
      }

      try {
        await install(local, id: 'external.install');
        var state = await json('state');
        expect(
          (state['packs'] as List).any(
            (p) => p['id'] == 'external.install' && p['status'] == 'available',
          ),
          true,
        );
        expect(
          state['personal']['entries']['local:test.local']['name'],
          'Test game',
        );
        expect(state['packs'][0]['iconUrl'], '/api/icon?id=test.local');
        expect(state['packs'][0]['iconRevision'], matches(r'^[a-f0-9]{64}$'));
        final deniedIcon = await call('icon?id=test.local', null, false);
        expect(deniedIcon.statusCode, 401);
        await deniedIcon.drain<void>();
        final servedIcon = await call('icon?id=test.local');
        expect(servedIcon.statusCode, 200);
        expect(servedIcon.headers.contentType!.mimeType, 'image/png');
        final iconBytes = await servedIcon.fold<List<int>>(
          [],
          (all, next) => all..addAll(next),
        );
        expect(iconBytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);

        final forbidden = await call('personal/pin', {
          'key': 'local:test.local',
          'pinned': true,
        }, false);
        expect(forbidden.statusCode, 401);
        await forbidden.drain<void>();
        await json('personal/pin', {'key': 'local:test.local', 'pinned': true});
        await json('personal/alias-pack', {
          'key': 'local:test.local',
          'alias': 'Play',
        });
        final address = 'http://127.0.0.1:${host.port}/';
        final body = {
          'address': address,
          'nodeId': host.nodeId,
          'packId': 'test.game',
        };
        await json('node/probe', {'address': address});
        state = await json('state');
        expect(state['knownNodes'][0]['packs'][0]['status'], 'unknown');
        expect(state['personal']['recents'], isEmpty);
        final opened = await json('node/open', body);
        expect(opened['launchId'], isNotEmpty);
        expect((await json('state'))['personal']['recents'], isEmpty);
        await json('launch/confirm', {'launchId': opened['launchId']});
        state = await json('state');
        expect(
          state['personal']['recents'][0]['key'],
          '${host.nodeId}:test.game',
        );
        final replay = await call('launch/confirm', {
          'launchId': opened['launchId'],
        });
        expect(replay.statusCode, 400);
        await replay.drain<void>();
        await json('personal/remove-recent', {
          'key': '${host.nodeId}:test.game',
        });
        expect((await json('state'))['personal']['favorites'], [
          'local:test.local',
        ]);
        await host.setAccess(
          'test.game',
          PackAccess.password,
          password: 'secret-password',
        );
        final rejected = await json('node/open', {...body, 'password': 'bad'});
        expect(rejected['passwordRequired'], true);
        expect((await json('state'))['personal']['recents'], isEmpty);
        final protected = await json('node/open', {
          ...body,
          'password': 'secret-password',
        });
        expect(protected['launchTracked'], true);
        expect(protected['launchId'], isNull);
        expect((await json('state'))['personal']['recents'], isEmpty);
        final proxyUrl = Uri.parse(protected['url'] as String);
        final bootstrap = await (await http.getUrl(proxyUrl)).close();
        expect(bootstrap.statusCode, 200);
        final cookie = bootstrap.cookies.single;
        await bootstrap.drain<void>();
        expect((await json('state'))['personal']['recents'], isEmpty);
        final page = await http.getUrl(proxyUrl.replace(path: '/'));
        page.headers.set('cookie', '${cookie.name}=${cookie.value}');
        page.headers.set('sec-fetch-mode', 'navigate');
        page.headers.set('sec-fetch-dest', 'document');
        final html = await page.close();
        expect(html.statusCode, 200);
        await html.drain<void>();
        expect(
          (await json('state'))['personal']['recents'][0]['key'],
          '${host.nodeId}:test.game',
        );
        await json('personal/remove-recent', {
          'key': '${host.nodeId}:test.game',
        });
        await host.setAccess('test.game', PackAccess.closed);
        final failedPage = await http.getUrl(proxyUrl.replace(path: '/'));
        failedPage.headers.set('cookie', '${cookie.name}=${cookie.value}');
        failedPage.headers.set('sec-fetch-mode', 'navigate');
        failedPage.headers.set('sec-fetch-dest', 'document');
        final failed = await failedPage.close();
        expect(failed.statusCode, 403);
        await failed.drain<void>();
        expect((await json('state'))['personal']['recents'], isEmpty);
        await host.close();
        final verified = await json('node/verify', body);
        expect(verified['status'], 'offline');
        state = await json('state');
        expect(state['personal']['entries'].length, 3);
        expect(state['knownNodes'][0]['packs'][0]['status'], 'offline');
        // Personal storage corruption does not hide installed apps or reset data.
        await File(
          '${local.root.path}/personal-desktop.json',
        ).writeAsString('{broken');
        state = await json('state');
        expect(state['personalError'], isNotNull);
        expect(state['packs'][0]['id'], 'test.local');
        expect(
          await File('${local.root.path}/personal-desktop.json').readAsString(),
          '{broken',
        );
      } finally {
        http.close(force: true);
        await manager.close();
        await host.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'password state, download, rejection and identity mismatch do not imply launches',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'client-experience-',
      );
      final store = PackStore(Directory('${directory.path}/host'));
      await install(store);
      final host = await LanletHost.start(store, port: 0, shared: true);
      final client = DesktopClient(
        Directory('${directory.path}/client'),
        DesktopVault('missing', 'unused'),
      );
      final address = 'http://127.0.0.1:${host.port}/';
      final body = {
        'address': address,
        'nodeId': host.nodeId,
        'packId': 'test.game',
      };
      try {
        await host.setAccess(
          'test.game',
          PackAccess.password,
          password: 'secret-password',
        );
        final verify = await client.verify(address, host.nodeId, 'test.game');
        expect(verify['status'], 'unknown');
        expect(verify['access'], 'password');
        expect((await client.download(body))['passwordRequired'], true);
        expect(
          (await client.download({...body, 'password': 'bad'}))['rejected'],
          true,
        );
        final downloaded = await client.download({
          ...body,
          'password': 'secret-password',
        });
        expect(
          downloaded['bytes'],
          await (await store.list()).single.archive.readAsBytes(),
        );
        expect((await client.cached()).single['lastAccessed'], isNull);
        await expectLater(
          client.download({
            ...body,
            'nodeId': '0' * 64,
            'password': 'secret-password',
          }),
          throwsA(isA<HandshakeException>()),
        );
        final opened = await client.open(
          body,
        ); // download session is reusable, never public fallback
        expect(opened['url'], contains('/_lanlet_proxy/'));
        expect(opened['launchTracked'], true);
        final firstOrigin = Uri.parse(opened['url'] as String).origin;
        await client.close();
        final restarted = DesktopClient(
          Directory('${directory.path}/client'),
          DesktopVault('missing', 'unused'),
        );
        try {
          final restored = await restarted.open({
            ...body,
            'password': 'secret-password',
          });
          expect(Uri.parse(restored['url'] as String).origin, firstOrigin);
        } finally {
          await restarted.close();
        }
        expect(client.status(host.nodeId, 'test.game')['status'], 'available');
        await host.setAccess('test.game', PackAccess.closed);
        await client.probe(address);
        expect(client.status(host.nodeId, 'test.game')['status'], 'unknown');
        expect(
          (await client.verify(address, host.nodeId, 'test.game'))['status'],
          'offline',
        );
        await expectLater(client.open(body), throwsStateError);
        expect((await client.cached()).single['lastAccessed'], isNull);
      } finally {
        await client.close();
        await host.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
