import 'dart:convert';
import 'dart:io';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:archive/archive.dart';
import 'package:lanlet_core/src/desktop/client.dart';
import 'package:lanlet_core/src/desktop/vault.dart';
import 'package:lanlet_core/src/desktop/preloads.dart';
import 'package:lanlet_core/src/desktop/manager.dart';
import 'package:test/test.dart';

void main() {
  test(
    'management isolates mutations and secrets from browser cross-origin requests',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lanlet-desktop-test-',
      );
      final manager = await DesktopManager.start(
        PackStore(directory),
        assets: Directory('../desktop').absolute.path,
        port: 0,
        catalogPort: 0,
      );
      final http = HttpClient();
      Future<HttpClientResponse> request(
        String path, {
        String method = 'GET',
        bool authorized = true,
        String? origin,
        String? host,
      }) async {
        final r = await http.openUrl(
          method,
          Uri.parse('${manager.origin}$path'),
        );
        if (authorized) {
          r.headers.set('Authorization', 'Bearer ${manager.token}');
        }
        if (origin != null) r.headers.set('Origin', origin);
        if (host != null) r.headers.set('Host', host);
        if (method == 'POST') r.write('{}');
        return r.close();
      }

      Future<void> status(
        Future<HttpClientResponse> pending,
        int expected,
      ) async {
        final r = await pending;
        expect(r.statusCode, expected);
        await r.drain<void>();
      }

      try {
        await status(request('/api/state', authorized: false), 401);
        await status(request('/api/state', host: 'evil.invalid'), 403);
        await status(request('/api/state', origin: 'null'), 403);
        await status(request('/api/stop', method: 'POST'), 403);
        await status(
          request('/api/stop', method: 'POST', origin: 'http://evil.invalid'),
          403,
        );
        await status(
          request('/api/stop', method: 'POST', origin: manager.origin),
          200,
        );
        var state =
            jsonDecode(
                  await utf8.decoder.bind(await request('/api/state')).join(),
                )
                as Map;
        expect(state['running'], false);
        await status(
          request('/api/start', method: 'POST', origin: manager.origin),
          200,
        );
        state =
            jsonDecode(
                  await utf8.decoder.bind(await request('/api/state')).join(),
                )
                as Map;
        expect(state['running'], true);
        expect(state.containsKey('token'), false);
        final page = await request('/', authorized: false);
        expect(
          await utf8.decoder.bind(page).join(),
          isNot(contains(manager.token)),
        );
      } finally {
        http.close(force: true);
        await manager.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'desktop pins first contact then launches a password pack with session credentials',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lanlet-desktop-client-',
      );
      final store = PackStore(Directory('${directory.path}/host'));
      final zip = Archive();
      for (final item in {
        'manifest.json': jsonEncode({
          'id': 'test.desktop',
          'name': 'Desktop test',
          'version': '1.0.0',
          'entry': 'index.html',
        }),
        'index.html': 'Hello desktop',
      }.entries) {
        zip.addFile(ArchiveFile.bytes(item.key, utf8.encode(item.value)));
      }
      final archive = await File(
        '${directory.path}/pack.zip',
      ).writeAsBytes(ZipEncoder().encode(zip));
      await store.install(archive);
      final host = await LanletHost.start(store, port: 0, shared: true);
      final client = DesktopClient(
        Directory('${directory.path}/client'),
        DesktopVault('missing', 'unused'),
      );
      try {
        await host.setAccess(
          'test.desktop',
          PackAccess.password,
          password: 'test-secret',
        );
        final address = 'http://127.0.0.1:${host.port}/';
        final candidate = await client.probe(address);
        expect(candidate['nodeId'], host.nodeId);
        expect(candidate['trusted'], false);
        await expectLater(
          client.trust(address, '0' * 64),
          throwsA(isA<HandshakeException>()),
        );
        await client.trust(address, host.nodeId);
        await host.setAccess('test.desktop', PackAccess.public);
        await expectLater(
          client.open({
            'address': address,
            'nodeId': '0' * 64,
            'packId': 'test.desktop',
          }),
          throwsA(isA<HandshakeException>()),
        );
        final public = await client.open({
          'address': address,
          'nodeId': host.nodeId,
          'packId': 'test.desktop',
        });
        expect(public['url'], host.localUrl('test.desktop').toString());
        await host.setAccess(
          'test.desktop',
          PackAccess.password,
          password: 'test-secret',
        );
        final request = {
          'address': address,
          'nodeId': host.nodeId,
          'packId': 'test.desktop',
          'password': 'wrong',
        };
        expect((await client.open(request))['rejected'], true);
        request['password'] = 'test-secret';
        final launch = await client.open(request);
        expect(launch['url'], contains('/_lanlet_proxy/'));
        expect(launch['launchTracked'], true);
        request.remove('password');
        final reopened = await client.open(request);
        expect(reopened['url'], contains('/_lanlet_proxy/'));
        final browser = HttpClient();
        try {
          final r = await browser.getUrl(Uri.parse(reopened['url'] as String));
          r.followRedirects = false;
          final response = await r.close();
          expect(response.statusCode, 200);
          expect(response.cookies.single.httpOnly, true);
          await response.drain<void>();
        } finally {
          browser.close(force: true);
        }
      } finally {
        await client.close();
        await host.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'fixture catalog installs five defaults once, preserving removals and newer imports',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'desktop-preloads-test-',
      );
      final store = PackStore(directory);
      try {
        await applyDesktopPreloads(
          store,
          Directory('../tests/fixtures/catalog').absolute.path,
        );
        expect((await store.list()).map((p) => p.id).toSet(), {
          'file-album',
          'gomoku',
          'live-im',
          'snake-solo',
          'example.reader',
        });
        await store.remove('gomoku');
        final zip = Archive();
        for (final entry in {
          'manifest.json': jsonEncode({
            'id': 'file-album',
            'name': 'Newer user version',
            'version': '9.0.0',
            'entry': 'index.html',
          }),
          'index.html': 'Newer',
        }.entries) {
          zip.addFile(ArchiveFile.bytes(entry.key, utf8.encode(entry.value)));
        }
        final upgrade = await File(
          '${directory.path}/upgrade.zip',
        ).writeAsBytes(ZipEncoder().encode(zip));
        await store.install(upgrade);
        await applyDesktopPreloads(
          store,
          Directory('../tests/fixtures/catalog').absolute.path,
        );
        final packs = await store.list();
        expect(packs.any((p) => p.id == 'gomoku'), false);
        expect(packs.singleWhere((p) => p.id == 'file-album').version, '9.0.0');
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'corrupt nearby cache recovers and legacy 404 is never persisted as verified',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'desktop-cache-test-',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.statusCode = 404;
        await request.response.close();
      });
      try {
        await File(
          '${directory.path}/nearby-nodes.json',
        ).writeAsString('{incomplete');
        final client = DesktopClient(
          directory,
          DesktopVault('missing', directory.path),
        );
        expect(await Future.wait([client.cached(), client.cached()]), [
          isEmpty,
          isEmpty,
        ]);
        final legacy = await client.probe('http://127.0.0.1:${server.port}/');
        expect(legacy['unverified'], true);
        expect(legacy['legacy'], true);
        expect(await client.cached(), isEmpty);
        expect(legacy.containsKey('lastSeen'), false);
      } finally {
        await server.close(force: true);
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'manifestless .lanlet upload retains safe original display name',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'desktop-import-name-',
      );
      final store = PackStore(directory);
      final manager = await DesktopManager.start(
        store,
        assets: Directory('../desktop').absolute.path,
        port: 0,
        catalogPort: 0,
      );
      final http = HttpClient();
      try {
        final zip = Archive()
          ..addFile(
            ArchiveFile.bytes(
              'index.html',
              utf8.encode('original filename desktop import'),
            ),
          );
        final request = await http.postUrl(
          Uri.parse(
            '${manager.origin}/api/install',
          ).replace(queryParameters: {'name': r'..\..\课堂工具.lanlet'}),
        );
        request.headers.set('Authorization', 'Bearer ${manager.token}');
        request.headers.set('Origin', manager.origin);
        request.headers.contentType = ContentType.binary;
        request.add(ZipEncoder().encode(zip));
        final response = await request.close();
        expect(response.statusCode, 200);
        await response.drain<void>();
        expect((await store.list()).single.name, '课堂工具');
      } finally {
        http.close(force: true);
        await manager.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
