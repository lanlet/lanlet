import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/pack_import.dart';
import 'package:lanlet_core/lanlet_core.dart';

void main() {
  late Directory directory;
  late PackStore store;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lanlet-import-');
    store = PackStore(Directory('${directory.path}/store'));
  });
  tearDown(() => directory.delete(recursive: true));

  Future<File> stage(String version, {String extension = 'zip'}) => File(
    'test/fixtures/confirm-$version.zip',
  ).copy('${directory.path}/incoming.$extension');

  test('cancel validates and previews metadata but installs nothing', () async {
    final source = await stage('1.0.0');
    final result = await importConfirmedPack(
      source: source,
      store: store,
      fallbackName: 'Ignored Human Filename.zip',
      confirm: (info, existing) async {
        expect(info.name, '确认测试');
        expect(info.version, '1.0.0');
        expect(existing, isNull);
        expect(await store.list(), isEmpty);
        return false;
      },
    );
    expect(result, isNull);
    expect(await store.list(), isEmpty);
    expect(await source.exists(), isFalse);
  });

  test(
    'ZIP and lanlet update share confirmation and retain local origin and shared data',
    () async {
      final first = await importConfirmedPack(
        source: await stage('1.0.0'),
        store: store,
        confirm: (_, _) async => true,
      );
      final host = await LanletHost.start(store, port: 0);
      addTearDown(host.close);
      final origin = host.localUrl(first!.id);
      await first.sharedFiles.create(recursive: true);
      await File(
        '${first.sharedFiles.path}/save.txt',
      ).writeAsString('saved game');
      final update = await importConfirmedPack(
        source: await stage('1.1.0', extension: 'lanlet'),
        store: store,
        confirm: (info, existing) async {
          expect(info.version, '1.1.0');
          expect(existing!.version, '1.0.0');
          expect((await store.list()).single.version, '1.0.0');
          return true;
        },
      );
      await host.refresh();
      expect(host.localUrl(update!.id), origin);
      expect(update.port, first.port);
      expect(
        await File('${update.sharedFiles.path}/save.txt').readAsString(),
        'saved game',
      );
      expect(
        await update.archive.readAsBytes(),
        await File('test/fixtures/confirm-1.1.0.zip').readAsBytes(),
      );
    },
  );

  test(
    'cancelled update and invalid files preserve installed revision',
    () async {
      final first = await importConfirmedPack(
        source: await stage('1.0.0'),
        store: store,
        confirm: (_, _) async => true,
      );
      await importConfirmedPack(
        source: await stage('1.1.0'),
        store: store,
        confirm: (_, _) async => false,
      );
      final bad = await File(
        '${directory.path}/bad.lanlet',
      ).writeAsString('invalid');
      await expectLater(
        importConfirmedPack(
          source: bad,
          store: store,
          confirm: (_, _) async {
            fail('Invalid file must not prompt');
          },
        ),
        throwsFormatException,
      );
      expect((await store.list()).single.digest, first!.digest);
      expect(await bad.exists(), isFalse);
    },
  );
  for (final fixture in ['1.1.0', '1.0.0', 'same-version']) {
    test(
      'opening $fixture after 1.1.0 does not write or replace installation',
      () async {
        final current = await importConfirmedPack(
          source: await stage('1.1.0'),
          store: store,
          confirm: (_, _) async => true,
        );
        final index = File('${store.root.path}/installed.json');
        final before = await index.readAsBytes();
        final reopened = await importConfirmedPack(
          source: await stage(fixture),
          store: store,
          confirm: (info, existing) async {
            expect(
              packImportAction(info, existing),
              fixture == '1.1.0'
                  ? PackImportAction.openExisting
                  : PackImportAction.keepExisting,
            );
            return true;
          },
        );
        expect(reopened!.digest, current!.digest);
        expect(reopened.installationId, current.installationId);
        expect(await index.readAsBytes(), before);
        expect((await store.list()).single.version, '1.1.0');
      },
    );
  }
}
