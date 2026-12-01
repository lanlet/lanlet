import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:lanlet_core/src/desktop/manager.dart';
import 'package:test/test.dart';

void main() {
  test('share links exclude loopback, public and non-routable addresses', () {
    for (final s in [
      '127.0.0.1',
      '0.0.0.0',
      '172.32.0.1',
      '224.0.0.10',
      '8.8.8.8',
      '::1',
    ]) {
      expect(isLocalShareAddress(InternetAddress(s)), isFalse, reason: s);
    }
    for (final s in [
      '10.0.0.2',
      '172.16.0.1',
      '172.31.255.254',
      '192.168.10.5',
      '169.254.30.2',
    ]) {
      expect(isLocalShareAddress(InternetAddress(s)), isTrue, reason: s);
    }
  });

  test(
    'requesting a pack link never enables it or discloses a credential',
    () async {
      final root = await Directory.systemTemp.createTemp('lanlet-share-link-');
      final store = PackStore(root);
      const id = 'test.row-share';
      final bundle = Archive()
        ..addFile(
          ArchiveFile.string(
            'manifest.json',
            jsonEncode({
              'id': id,
              'name': 'Reader',
              'entry': 'index.html',
              'version': '1.0.0',
            }),
          ),
        )
        ..addFile(
          ArchiveFile.string(
            'index.html',
            '<!DOCTYPE html><title>Reader</title>',
          ),
        );
      final file = File('${root.path}/reader.zip');
      await file.writeAsBytes(ZipEncoder().encodeBytes(bundle));
      final installed = await store.install(file);
      final manager = await DesktopManager.start(
        store,
        assets: Directory('../desktop').absolute.path,
        port: 0,
        catalogPort: 0,
      );
      final http = HttpClient();
      Future<({int status, Map result})> api(
        String path, {
        Map? body,
        bool auth = true,
      }) async {
        final request = await http.openUrl(
          body == null ? 'GET' : 'POST',
          Uri.parse('${manager.origin}/api/$path'),
        );
        if (auth)
          request.headers.set('Authorization', 'Bearer ${manager.token}');
        if (body != null) {
          request.headers.set('Origin', manager.origin);
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(body));
        }
        final response = await request.close();
        final data = await response.transform(utf8.decoder).join();
        return (
          status: response.statusCode,
          result: data.isEmpty ? {} : jsonDecode(data) as Map,
        );
      }

      const route = 'share-link?id=$id';
      try {
        expect((await api(route, auth: false)).status, 401);
        expect((await api(route)).result['code'], 'sharing-disabled');
        await api('publish', body: {'shared': true, 'published': []});
        expect((await api(route)).result['code'], 'pack-not-published');
        expect((await api('state')).result['published'], isEmpty);
        await api(
          'publish',
          body: {
            'shared': true,
            'published': [id],
          },
        );
        final hasAddress = (await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        )).expand((n) => n.addresses).any(isLocalShareAddress);
        Future<void> check(String scheme, int port) async {
          final r = await api(route);
          if (!hasAddress) {
            expect(r.result['code'], 'no-lan-address');
            return;
          }
          expect(r.status, 200);
          final u = Uri.parse(r.result['url'] as String);
          expect(u.scheme, scheme);
          expect(u.port, port);
          expect(isLocalShareAddress(InternetAddress(u.host)), isTrue);
          expect(u.path, '/');
          expect(u.userInfo, isEmpty);
          expect(u.hasQuery, isFalse);
          expect(u.hasFragment, isFalse);
        }

        await check('http', installed.port);
        await api(
          'access',
          body: {
            'id': id,
            'access': 'password',
            'password': 'private-unit-test',
          },
        );
        await check('https', installed.port + 10000);
        await api('access', body: {'id': id, 'access': 'closed'});
        expect((await api(route)).result['code'], 'access-closed');
        final state = (await api('state')).result;
        expect((state['packs'] as List).single['access'], 'closed');
        expect(state['published'], [id]);
      } finally {
        http.close(force: true);
        await manager.close();
        await root.delete(recursive: true);
      }
    },
  );
}
