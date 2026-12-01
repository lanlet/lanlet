import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:lanlet_core/src/desktop/manager.dart';
import 'package:lanlet_core/src/desktop/preloads.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<({PackInfo pack, Directory assets})> bundle(Directory root) async {
  final assets = Directory(p.join(root.path, 'desktop'));
  final packs = await Directory(
    p.join(assets.path, 'packs'),
  ).create(recursive: true);
  final archive = Archive()
    ..addFile(ArchiveFile.string('index.html', 'Delivery test'));
  final file = await File(
    p.join(packs.path, '0.lanlet'),
  ).writeAsBytes(ZipEncoder().encode(archive));
  final info = await checkPack(file, fallbackName: 'Pig trial.lanlet');
  await File(p.join(packs.path, 'preloads.json')).writeAsString(
    jsonEncode({
      'schema': 1,
      'firstLaunch': info.id,
      'packs': [
        {
          'id': info.id,
          'version': info.version,
          'asset': 'packs/0.lanlet',
          'fallbackName': 'Pig trial.lanlet',
          'digest': info.digest,
        },
      ],
    }),
  );
  return (pack: info, assets: assets);
}

Future<({PackInfo pack, Directory assets})> edition(
  Directory root,
  String folder,
  String version,
  String content, {
  String id = 'example.game',
  bool selected = true,
}) async {
  final assets = Directory(p.join(root.path, folder, 'desktop'));
  final packs = await Directory(
    p.join(assets.path, 'packs'),
  ).create(recursive: true);
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        'manifest.json',
        jsonEncode({
          'id': id,
          'name': 'Example game',
          'version': version,
          'entry': 'index.html',
        }),
      ),
    )
    ..addFile(ArchiveFile.string('index.html', content));
  final file = await File(
    p.join(packs.path, 'game.lanlet'),
  ).writeAsBytes(ZipEncoder().encode(archive));
  final info = await checkPack(file);
  await File(p.join(packs.path, 'preloads.json')).writeAsString(
    jsonEncode({
      'schema': 1,
      'firstLaunch': selected ? info.id : null,
      'packs': [
        {
          'id': info.id,
          'version': info.version,
          'asset': 'packs/game.lanlet',
          'digest': info.digest,
        },
      ],
    }),
  );
  return (pack: info, assets: assets);
}

void main() {
  test(
    'standard edition reconciles its unseen packs as a Home activation',
    () async {
      final root = await Directory.systemTemp.createTemp('desktop-standard-');
      addTearDown(() => root.delete(recursive: true));
      final store = PackStore(Directory(p.join(root.path, 'profile')));
      expect(
        await applyDesktopEdition(
          store,
          Directory('../tests/fixtures/catalog').absolute.path,
        ),
        isNull,
      );
      expect((await store.list()).length, 5);
    },
  );

  test(
    'explicit editions preserve a newer install and reject equal-version conflicts',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'desktop-edition-version-',
      );
      addTearDown(() => root.delete(recursive: true));
      final old = await edition(root, 'old', '1.0.0', 'old');
      final current = await edition(root, 'current', '2.0.0', 'current');
      final conflict = await edition(root, 'conflict', '2.0.0', 'other');
      final store = PackStore(Directory(p.join(root.path, 'profile')));

      expect(
        (await applyDesktopEdition(
          store,
          current.assets.absolute.path,
        ))!.digest,
        current.pack.digest,
      );
      expect(
        (await applyDesktopEdition(store, old.assets.absolute.path))!.digest,
        current.pack.digest,
      );
      await expectLater(
        applyDesktopEdition(store, conflict.assets.absolute.path),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('conflicts with installed'),
          ),
        ),
      );
      final installed = (await store.list()).single;
      expect(installed.digest, current.pack.digest);
      expect(
        await installed.archive.readAsBytes(),
        await File(
          p.join(current.assets.path, 'packs', 'game.lanlet'),
        ).readAsBytes(),
      );

      await store.remove(current.pack.id);
      expect(
        (await applyDesktopEdition(
          store,
          current.assets.absolute.path,
        ))!.digest,
        current.pack.digest,
      );

      final manifest = File(
        p.join(conflict.assets.path, 'packs', 'preloads.json'),
      );
      final invalidId = jsonDecode(await manifest.readAsString()) as Map;
      invalidId['firstLaunch'] = 'missing.game';
      await manifest.writeAsString(jsonEncode(invalidId));
      await expectLater(
        applyDesktopEdition(store, conflict.assets.absolute.path),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('not a bundled pack'),
          ),
        ),
      );
      (invalidId['packs'] as List).single['asset'] = '../game.lanlet';
      await manifest.writeAsString(jsonEncode(invalidId));
      await expectLater(
        applyDesktopEdition(store, conflict.assets.absolute.path),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Invalid or duplicate'),
          ),
        ),
      );
    },
  );

  test(
    'forwarded editions reconcile unseen packs without restoring removals or downgrading',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'desktop-edition-reconcile-',
      );
      addTearDown(() => root.delete(recursive: true));
      final selected = await edition(root, 'incoming', '1.0.0', 'selected');
      final addon = await edition(
        root,
        'addon',
        '1.0.0',
        'addon',
        id: 'example.addon',
      );
      final incomingPacks = Directory(p.join(selected.assets.path, 'packs'));
      await File(
        p.join(addon.assets.path, 'packs', 'game.lanlet'),
      ).copy(p.join(incomingPacks.path, 'addon.lanlet'));
      final incomingManifestFile = File(
        p.join(incomingPacks.path, 'preloads.json'),
      );
      final incomingManifest =
          jsonDecode(await incomingManifestFile.readAsString()) as Map;
      (incomingManifest['packs'] as List).add({
        'id': addon.pack.id,
        'version': addon.pack.version,
        'asset': 'assets/packs/addon.lanlet',
        'digest': addon.pack.digest,
      });
      await incomingManifestFile.writeAsString(jsonEncode(incomingManifest));

      final store = PackStore(Directory(p.join(root.path, 'profile')));
      expect(
        (await applyDesktopEdition(store, selected.assets.absolute.path))!.id,
        selected.pack.id,
      );
      expect((await store.list()).map((pack) => pack.id).toSet(), {
        selected.pack.id,
        addon.pack.id,
      });

      await store.remove(addon.pack.id);
      final newer = await edition(root, 'newer', '2.0.0', 'newer');
      await store.install(
        File(p.join(newer.assets.path, 'packs', 'game.lanlet')),
      );
      final resolved = await applyDesktopEdition(
        store,
        selected.assets.absolute.path,
      );
      expect(resolved!.digest, newer.pack.digest);
      expect((await store.list()).map((pack) => pack.id).toSet(), {
        selected.pack.id,
      });

      incomingManifest.remove('firstLaunch');
      await incomingManifestFile.writeAsString(jsonEncode(incomingManifest));
      final freshStore = PackStore(Directory(p.join(root.path, 'fresh')));
      expect(
        await applyDesktopEdition(freshStore, selected.assets.absolute.path),
        isNull,
      );
      expect((await freshStore.list()).length, 2);
    },
  );

  test(
    'edition conflicts are preflighted before any package is installed',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'desktop-edition-preflight-',
      );
      addTearDown(() => root.delete(recursive: true));
      final selected = await edition(root, 'incoming', '1.0.0', 'selected');
      final addon = await edition(
        root,
        'addon',
        '1.0.0',
        'addon',
        id: 'example.addon',
      );
      final conflict = await edition(
        root,
        'conflict',
        '1.0.0',
        'different addon',
        id: 'example.addon',
      );
      final incomingPacks = Directory(p.join(selected.assets.path, 'packs'));
      await File(
        p.join(addon.assets.path, 'packs', 'game.lanlet'),
      ).copy(p.join(incomingPacks.path, 'addon.lanlet'));
      final manifestFile = File(p.join(incomingPacks.path, 'preloads.json'));
      final manifest = jsonDecode(await manifestFile.readAsString()) as Map;
      (manifest['packs'] as List).add({
        'id': addon.pack.id,
        'version': addon.pack.version,
        'asset': 'assets/packs/addon.lanlet',
        'digest': addon.pack.digest,
      });
      await manifestFile.writeAsString(jsonEncode(manifest));
      final store = PackStore(Directory(p.join(root.path, 'profile')));
      await store.install(
        File(p.join(conflict.assets.path, 'packs', 'game.lanlet')),
      );
      final ledger =
          await File(
            p.join(store.root.path, 'desktop-preloads-v1.json'),
          ).writeAsString(
            jsonEncode({
              'schema': 1,
              'seen': <String, dynamic>{},
              'pendingLaunch': selected.pack.id,
            }),
          );

      await expectLater(
        applyDesktopEdition(store, selected.assets.absolute.path),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('conflicts with installed'),
          ),
        ),
      );
      expect((await store.list()).map((pack) => pack.id).toList(), [
        addon.pack.id,
      ]);
      expect(
        (jsonDecode(await ledger.readAsString()) as Map)['pendingLaunch'],
        selected.pack.id,
      );
    },
  );

  test(
    'empty standard edition and legacy profiles keep their normal entry after upgrade',
    () async {
      final root = await Directory.systemTemp.createTemp('desktop-editions-');
      addTearDown(() => root.delete(recursive: true));
      final game = await bundle(root);
      final standard = await Directory(
        p.join(root.path, 'standard', 'packs'),
      ).create(recursive: true);
      await File(
        p.join(standard.path, 'preloads.json'),
      ).writeAsString('{"schema":1,"packs":[]}');
      final store = PackStore(Directory(p.join(root.path, 'data')));
      expect(await applyDesktopPreloads(store, standard.parent.path), isNull);
      expect(await applyDesktopPreloads(store, game.assets.path), isNull);
      expect((await store.list()).single.name, 'Pig trial');

      final legacyStore = PackStore(Directory(p.join(root.path, 'legacy')));
      expect(
        await applyDesktopPreloads(
          legacyStore,
          game.assets.path,
          allowFirstLaunch: false,
        ),
        isNull,
      );
      expect((await legacyStore.list()).single.digest, game.pack.digest);
    },
  );

  test(
    'an active catalog prevents a packaged launch from writing preloads',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'desktop-legacy-host-',
      );
      addTearDown(() => root.delete(recursive: true));
      final game = await bundle(root);
      final store = PackStore(Directory(p.join(root.path, 'data')));
      final legacy = await LanletHost.start(store, port: 0);
      addTearDown(legacy.close);
      await expectLater(
        DesktopManager.start(
          store,
          assets: game.assets.path,
          port: 0,
          catalogPort: legacy.port,
        ),
        throwsA(isA<SocketException>()),
      );
      expect(await store.list(), isEmpty);
      expect(
        await File(
          p.join(store.root.path, 'desktop-preloads-v1.json'),
        ).exists(),
        isFalse,
      );
    },
  );

  test('only one manager owns a profile across ports and processes', () async {
    final root = await Directory.systemTemp.createTemp('desktop-ownership-');
    addTearDown(() => root.delete(recursive: true));
    final store = PackStore(Directory(p.join(root.path, 'data')));
    final assets = Directory('../desktop').absolute.path;
    final manager = await DesktopManager.start(
      store,
      assets: assets,
      port: 0,
      catalogPort: 0,
    );
    try {
      await expectLater(
        DesktopManager.start(store, assets: assets, port: 0, catalogPort: 0),
        throwsStateError,
      );
      final other = await Process.run(Platform.resolvedExecutable, [
        'bin/lanlet.dart',
        '--data',
        store.root.path,
        'desktop',
        '--assets',
        assets,
        '--port',
        '0',
        '--catalog-port',
        '0',
      ]);
      expect(other.exitCode, 1);
      expect(other.stderr, contains('profile is in use'));
    } finally {
      await manager.close();
    }
    final reopened = await DesktopManager.start(
      store,
      assets: assets,
      port: 0,
      catalogPort: 0,
    );
    await reopened.close();
  });

  test(
    'only authenticated browser startup dispatches the first pack once',
    () async {
      final root = await Directory.systemTemp.createTemp('desktop-first-open-');
      addTearDown(() => root.delete(recursive: true));
      final game = await bundle(root);
      final store = PackStore(Directory(p.join(root.path, 'profile')));
      // Simulate shutdown between preload installation and the first browser session.
      expect(await applyDesktopPreloads(store, game.assets.path), game.pack.id);
      final opened = File(p.join(root.path, 'opened'));
      final opener = await File(p.join(root.path, 'xdg-open')).writeAsString(
        r'''#!/bin/sh
if [ ! -f "$LANLET_TEST_OPENED" ]; then touch "$LANLET_TEST_OPENED"; exit 1; fi
echo "$1" >> "$LANLET_TEST_OPENED"
''',
      );
      await Process.run('chmod', ['+x', opener.path]);
      final process = await Process.start(
        Platform.resolvedExecutable,
        [
          'bin/lanlet.dart',
          '--data',
          store.root.path,
          'desktop',
          '--assets',
          game.assets.path,
          '--port',
          '0',
          '--catalog-port',
          '0',
        ],
        environment: {
          'PATH': '${root.path}:${Platform.environment["PATH"]}',
          'LANLET_TEST_OPENED': opened.path,
        },
      );
      addTearDown(() async {
        process.kill();
        await process.exitCode;
      });
      final log = process.stderr.transform(utf8.decoder).join();
      final line = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first;
      expect(line, startsWith('Lanlet Desktop '));
      final manager = Uri.parse(line.substring('Lanlet Desktop '.length));
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<({int code, String body})> request(
        String route, {
        bool post = false,
        bool authorized = true,
        Map<String, Object?> body = const {},
      }) async {
        final r = await client.openUrl(
          post ? 'POST' : 'GET',
          manager.resolve(route),
        );
        if (authorized)
          r.headers.set('Authorization', 'Bearer ${manager.fragment}');
        if (post) {
          r.headers.set('Origin', manager.origin);
          r.write(jsonEncode(body));
        }
        final response = await r.close();
        return (
          code: response.statusCode,
          body: await utf8.decoder.bind(response).join(),
        );
      }

      final state = jsonDecode((await request('/api/state')).body) as Map;
      expect(state['firstLaunchPending'], true);
      final activation = await request(
        '/api/activate',
        post: true,
        body: {'kind': 'edition', 'assetsPath': game.assets.absolute.path},
      );
      expect(activation.code, 200);
      expect(jsonDecode(activation.body), {'kind': 'home'});
      expect(await opened.exists(), false);
      expect(
        jsonDecode((await request('/api/state')).body)['firstLaunchPending'],
        true,
      );
      expect(
        (await request(
          '/api/first-launch',
          post: true,
          authorized: false,
        )).code,
        401,
      );
      expect(await opened.exists(), false);
      expect((await request('/api/first-launch', post: true)).code, 400);
      expect(
        jsonDecode((await request('/api/state')).body)['firstLaunchPending'],
        true,
      );
      final claims = await Future.wait(
        List.generate(3, (_) => request('/api/first-launch', post: true)),
      );
      expect(claims.map((r) => r.code), everyElement(200));
      final target = (await opened.readAsLines()).single;
      expect(target, (state['packs'] as List).single['url']);
      expect((await request('/api/quit', post: true)).code, 200);
      expect(await process.exitCode, 0, reason: await log);
      expect(await applyDesktopPreloads(store, game.assets.path), isNull);
    },
    skip: !Platform.isLinux,
  );

  test(
    'authenticated edition activation reinstalls and opens its selected pack for an existing profile',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'desktop-explicit-edition-',
      );
      addTearDown(() => root.delete(recursive: true));
      final game = await bundle(root);
      final store = PackStore(Directory(p.join(root.path, 'profile')));
      await applyDesktopPreloads(
        store,
        game.assets.path,
        allowFirstLaunch: false,
      );
      await store.remove(game.pack.id);

      final opened = File(p.join(root.path, 'opened'));
      final opener = await File(
        p.join(root.path, 'xdg-open'),
      ).writeAsString('#!/bin/sh\necho "\$1" >> "\$LANLET_TEST_OPENED"\n');
      await Process.run('chmod', ['+x', opener.path]);
      final process = await Process.start(
        Platform.resolvedExecutable,
        [
          'bin/lanlet.dart',
          '--data',
          store.root.path,
          'desktop',
          '--assets',
          game.assets.path,
          '--port',
          '0',
          '--catalog-port',
          '0',
        ],
        environment: {
          'PATH': '${root.path}:${Platform.environment["PATH"]}',
          'LANLET_TEST_OPENED': opened.path,
        },
      );
      addTearDown(() async {
        process.kill();
        await process.exitCode;
      });
      final errors = StringBuffer();
      process.stderr
          .transform(utf8.decoder)
          .listen((chunk) => errors.write(chunk));
      late final String line;
      try {
        line = await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first;
      } on StateError {
        await process.exitCode;
        fail('Desktop process produced no manager URL:\n$errors');
      }
      final manager = Uri.parse(line.substring('Lanlet Desktop '.length));
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<({int code, Map body})> post(Map<String, Object?> body) async {
        final request = await client.postUrl(manager.resolve('/api/activate'));
        request.headers
          ..set('Authorization', 'Bearer ${manager.fragment}')
          ..set('Origin', manager.origin)
          ..contentType = ContentType.json;
        request.write(jsonEncode(body));
        final response = await request.close();
        return (
          code: response.statusCode,
          body: jsonDecode(await utf8.decoder.bind(response).join()) as Map,
        );
      }

      final stateRequest = await client.getUrl(manager.resolve('/api/state'));
      stateRequest.headers.set('Authorization', 'Bearer ${manager.fragment}');
      final stateResponse = await stateRequest.close();
      final state =
          jsonDecode(await utf8.decoder.bind(stateResponse).join()) as Map;
      expect(state['firstLaunchPending'], false);

      final invalid = await post({
        'kind': 'edition',
        'assetsPath': p.join(root.path, 'missing'),
      });
      expect(invalid.code, 400);
      expect(invalid.body['error'], contains('manifest'));
      expect(await opened.exists(), false);

      final activated = await post({
        'kind': 'edition',
        'assetsPath': game.assets.absolute.path,
        'owner': true,
      });
      expect(activated.code, 200, reason: '${activated.body}');
      expect(activated.body, {'kind': 'home'});
      expect((await store.list()).single.digest, game.pack.digest);
      expect(await opened.exists(), false);

      final firstLaunch = await client.postUrl(
        manager.resolve('/api/first-launch'),
      );
      firstLaunch.headers
        ..set('Authorization', 'Bearer ${manager.fragment}')
        ..set('Origin', manager.origin);
      firstLaunch.write('{}');
      expect((await firstLaunch.close()).statusCode, 200);
      expect((await opened.readAsLines()).length, 1);

      final repeated = await client.postUrl(
        manager.resolve('/api/first-launch'),
      );
      repeated.headers
        ..set('Authorization', 'Bearer ${manager.fragment}')
        ..set('Origin', manager.origin);
      repeated.write('{}');
      expect((await repeated.close()).statusCode, 200);
      expect((await opened.readAsLines()).length, 1);

      final warm = await post({
        'kind': 'edition',
        'assetsPath': game.assets.absolute.path,
        'owner': false,
      });
      expect(warm.code, 200, reason: '${warm.body}');
      expect(warm.body, {
        'kind': 'edition',
        'packId': game.pack.id,
        'version': game.pack.version,
      });
      expect((await opened.readAsLines()).length, 2);

      final quit = await client.postUrl(manager.resolve('/api/quit'));
      quit.headers
        ..set('Authorization', 'Bearer ${manager.fragment}')
        ..set('Origin', manager.origin);
      quit.write('{}');
      expect((await quit.close()).statusCode, 200);
      expect(await process.exitCode, 0, reason: '$errors');
    },
    skip: !Platform.isLinux,
  );
}
