import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/preloads.dart';
import 'package:lanlet_core/lanlet_core.dart';

void main() {
  late Directory directory;
  late PackStore store;
  late Preloads preloads;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lanlet-preloads-');
    store = PackStore(Directory('${directory.path}/packs'));
    preloads = Preloads(store, directory);
  });
  tearDown(() => directory.delete(recursive: true));
  Future<Map<String, dynamic>> config(
    List<String> files, {
    bool launch = false,
  }) async {
    final entries = <Map<String, dynamic>>[];
    for (final file in files) {
      final info = await checkPack(File(file));
      entries.add({'asset': file, ...info.toJson()});
    }
    return {
      'schema': 1,
      'packs': entries,
      'firstLaunch': launch ? entries.first['id'] : null,
    };
  }

  Future<String?> apply(List<String> files, {bool launch = false}) async =>
      preloads.apply(
        configuration: await config(files, launch: launch),
        readAsset: (p) => File(p).readAsBytes(),
      );
  const v1 = 'test/fixtures/confirm-1.0.0.zip';
  const v2 = 'test/fixtures/confirm-1.1.0.zip';
  test(
    'plain ZIP retains its supplied human filename and exact export',
    () async {
      const path = 'test/fixtures/plain-web.zip';
      final settings = await config([path]);
      (settings['packs'] as List).single['fallbackName'] =
          'My Offline Tool.zip';
      await preloads.apply(
        configuration: settings,
        readAsset: (p) => File(p).readAsBytes(),
      );
      final installed = (await store.list()).single;
      expect(installed.name, 'My Offline Tool');
      expect(
        await installed.archive.readAsBytes(),
        await File(path).readAsBytes(),
      );
    },
  );

  test(
    'fresh multi-pack install exports exact bytes and launches only once',
    () async {
      final selected = [v1, '../tests/fixtures/catalog/packs/gomoku.zip'];
      final id = (await checkPack(File(v1))).id;
      expect(await apply(selected, launch: true), id);
      expect((await store.list()).length, 2);
      final installed = (await store.list()).firstWhere((p) => p.id == id);
      expect(
        await installed.archive.readAsBytes(),
        await File(v1).readAsBytes(),
      );
      final recipient = PackStore(Directory('${directory.path}/recipient'));
      expect(
        (await recipient.install(installed.archive)).digest,
        installed.digest,
      );
      expect(await apply(selected, launch: true), isNull);
    },
  );
  test(
    'bundle updates retain origin, installation identity and shared data; no downgrade',
    () async {
      await apply([v1]);
      final before = (await store.list()).single;
      await before.sharedFiles.create(recursive: true);
      await File(
        '${before.sharedFiles.path}/save.txt',
      ).writeAsString('user save');
      final host = await LanletHost.start(store, port: 0);
      addTearDown(host.close);
      final origin = host.localUrl(before.id);
      expect(await apply([v2], launch: true), isNull);
      final after = (await store.list()).single;
      await host.refresh();
      expect(after.version, '1.1.0');
      expect(after.installationId, before.installationId);
      expect(host.localUrl(after.id), origin);
      expect(
        await File('${after.sharedFiles.path}/save.txt').readAsString(),
        'user save',
      );
      await apply([v1]);
      expect((await store.list()).single.digest, after.digest);
    },
  );
  test(
    'user-updated pack is not downgraded by first preload processing',
    () async {
      final updated = await store.install(File(v2));
      expect(await apply([v1], launch: true), isNull);
      expect((await store.list()).single.digest, updated.digest);
    },
  );
  test(
    'removed packs stay removed through newer bundles and disappear/reappear cycles',
    () async {
      await apply([v1]);
      await store.remove((await store.list()).single.id);
      await apply([]);
      expect(await apply([v2], launch: true), isNull);
      expect(await store.list(), isEmpty);
    },
  );
  test(
    'legacy marker preserves removed default packs and suppresses launch',
    () async {
      await File('${directory.path}/bundled-v1').writeAsString('1');
      expect(
        await apply(['../tests/fixtures/catalog/packs/gomoku.zip', v1], launch: true),
        isNull,
      );
      expect((await store.list()).map((p) => p.id), [
        (await checkPack(File(v1))).id,
      ]);
    },
  );
  test(
    'invalid bundled bytes do not install and temporary files are removed',
    () async {
      final settings = await config([v1], launch: true);
      await expectLater(
        preloads.apply(
          configuration: settings,
          readAsset: (_) async => Uint8List.fromList([1, 2, 3]),
        ),
        throwsFormatException,
      );
      expect(await store.list(), isEmpty);
      expect(
        await File('${directory.path}/preload-import.zip').exists(),
        isFalse,
      );
      expect(await apply([v1], launch: true), isNull);
      expect(
        jsonDecode(
          await File('${directory.path}/preloads-v1.json').readAsString(),
        )['schema'],
        1,
      );
    },
  );
}
