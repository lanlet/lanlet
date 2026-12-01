import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late PackStore store;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lanlet-store-');
    store = PackStore(Directory('${temp.path}/state'));
  });
  tearDown(() => temp.delete(recursive: true));
  Future<File> zip(String label, Map<String, String> files) async {
    final archive = Archive();
    for (final f in files.entries) {
      archive.addFile(ArchiveFile.string(f.key, f.value));
    }
    return File('${temp.path}/$label.zip').writeAsBytes(
      ZipEncoder().encodeBytes(archive, modified: DateTime.utc(2000)),
    );
  }

  Map<String, String> files({
    String version = '1.0.0',
    String name = 'Table',
  }) => {
    'manifest.json': jsonEncode({
      'id': 'example.table',
      'name': name,
      'version': version,
      'entry': 'index.html',
    }),
    'index.html': '<!doctype html><title>$name</title>',
  };
  test(
    'updates publish the original archive, preserve origin and reject conflicts',
    () async {
      final first = await zip('first', files()),
          original = await store.install(first);
      expect(await original.archive.readAsBytes(), await first.readAsBytes());
      expect((await store.install(first)).digest, original.digest);
      final conflict = await zip('conflict', files(name: 'other'));
      await expectLater(store.install(conflict), throwsFormatException);
      await expectLater(
        store.install(await zip('wrong-version', files(version: '01.0.0'))),
        throwsFormatException,
      );
      final second = await zip('second', files(version: '1.1.0'));
      final next = await store.install(second);
      expect(next.port, original.port);
      await expectLater(store.install(first), throwsFormatException);
      expect((await store.list()).single.digest, next.digest);
      final receiver = PackStore(Directory('${temp.path}/receiver'));
      expect((await receiver.install(next.archive)).digest, next.digest);
      await store.remove(original.id);
      expect(await store.list(), isEmpty);
      expect((await store.install(second)).port, original.port);
    },
  );
  test(
    'plain builds use supplied display name without changing identity or bytes',
    () async {
      final raw = await zip('plain', {
        'index.html': 'plain',
        'assets/file.js': 'ok',
      });
      final checked = await checkPack(
        raw,
        fallbackName: 'A Friendly Offline Game.zip',
      );
      expect(checked.name, 'A Friendly Offline Game');
      final pack = await store.install(
        raw,
        fallbackName: 'A Friendly Offline Game.zip',
      );
      expect(pack.id, startsWith('web.'));
      expect(pack.name, 'A Friendly Offline Game');
      final moved = await pack.archive.copy('${temp.path}/renamed.zip');
      expect((await checkPack(moved)).id, pack.id);
      expect(await pack.archive.readAsBytes(), await raw.readAsBytes());
    },
  );
  test('manifest name wins over an untrusted fallback display name', () async {
    final raw = await zip('manifested', files(name: 'Manifest Name'));
    final checked = await checkPack(raw, fallbackName: 'Wrong\u0000Name.zip');
    expect(checked.name, 'Manifest Name');
    final installed = await store.install(
      raw,
      fallbackName: 'Also Wrong.lanlet',
    );
    expect(installed.name, 'Manifest Name');
    expect(await installed.archive.readAsBytes(), await raw.readAsBytes());
  });
  test(
    'legacy shared files survive update and are erased on uninstall',
    () async {
      final initial = await store.install(await zip('initial', files()));
      // Simulate an index created before installation generations were recorded.
      final indexFile = File('${store.root.path}/installed.json');
      final index = jsonDecode(await indexFile.readAsString()) as Map;
      (index[initial.id] as Map).remove('installationId');
      await indexFile.writeAsString(jsonEncode(index));
      final legacyFiles = Directory('${store.root.path}/uploads/${initial.id}');
      await legacyFiles.create(recursive: true);
      final shared = await File(
        '${legacyFiles.path}/old.bin',
      ).writeAsString('legacy');
      final next = await store.install(
        await zip('updated', files(version: '1.1.0')),
      );
      expect(next.installationId, 'legacy');
      expect(next.sharedFiles.path, legacyFiles.path);
      expect(await shared.readAsString(), 'legacy');
      await store.remove(initial.id);
      expect(await legacyFiles.exists(), isFalse);
      final reinstalled = await store.install(
        await zip('reinstalled', files()),
      );
      expect(reinstalled.port, initial.port);
      expect(reinstalled.installationId, isNot('legacy'));
      await expectLater(
        store.withCurrentInstallation(next, () async {}),
        throwsStateError,
      );
    },
  );
  test(
    'ambiguous paths and missing entries never replace an installed version',
    () async {
      final good = await store.install(await zip('good', files()));
      for (final member in [
        '../outside',
        'AUX.txt',
        'nonportable./file.js',
        '_lanlet/asset',
        'INDEX.HTML',
        'index.html/asset',
      ]) {
        final bad = await zip('bad', {
          ...files(version: '2.0.0'),
          member: 'bad',
        });
        await expectLater(
          store.install(bad),
          throwsFormatException,
          reason: member,
        );
      }
      await expectLater(
        store.install(await zip('empty', {'readme': 'no entry'})),
        throwsFormatException,
      );
      expect((await store.list()).single.digest, good.digest);
    },
  );
}
