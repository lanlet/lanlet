import 'dart:convert';
import 'dart:io';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late PersonalDesktop personal;
  final remote = 'a' * 64;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('personal-desktop-');
    personal = PersonalDesktop(PackStore(root));
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'ordered favorites, deduplicated launches and aliases survive metadata updates and restart',
    () async {
      await personal.remember(
        nodeId: 'local',
        packId: 'game',
        name: 'Game',
        version: '1',
      );
      await personal.remember(
        nodeId: remote,
        packId: 'game',
        name: 'Remote game',
        address: 'http://192.0.2.1/',
      );
      final localKey = PersonalDesktop.key('local', 'game');
      final remoteKey = PersonalDesktop.key(remote, 'game');
      await personal.pin(localKey, true);
      await personal.pin(remoteKey, true);
      await personal.aliasPack(localKey, 'My game');
      await personal.aliasNode(remote, 'Office');
      await personal.launched(localKey);
      await personal.launched(remoteKey);
      await personal.launched(localKey);
      await personal.promote(remoteKey);
      await personal.remember(
        nodeId: 'local',
        packId: 'game',
        name: 'Game 2',
        version: '2',
      );
      final reopened = PersonalDesktop(PackStore(root));
      var state = await reopened.snapshot();
      expect(state['favorites'], [remoteKey, localKey]);
      expect((state['recents'] as List).map((entry) => entry['key']), [
        localKey,
        remoteKey,
      ]);
      expect(state['packAliases'][localKey], 'My game');
      expect(state['entries'][localKey]['name'], 'Game 2');
      expect(state['entries'][remoteKey]['address'], 'http://192.0.2.1/');
      await reopened.removeRecent(remoteKey);
      await reopened.aliasPack(localKey, '');
      await reopened.aliasNode(remote, null);
      await reopened.reorder([localKey, remoteKey]);
      state = await personal.snapshot();
      expect(state['favorites'], [localKey, remoteKey]);
      expect(state['packAliases'], isEmpty);
      expect(state['nodeAliases'], isEmpty);
      expect((state['recents'] as List).map((entry) => entry['key']), [
        localKey,
      ]);
      expect(
        state['entries'].length,
        2,
      ); // Offline metadata is never discarded.
    },
  );

  test(
    'concurrent independent instances preserve all changes without stale snapshots',
    () async {
      await Future.wait(
        List.generate(20, (index) async {
          final client = PersonalDesktop(PackStore(root));
          await client.remember(
            nodeId: 'local',
            packId: 'app.$index',
            name: 'App $index',
          );
          await client.pin('local:app.$index', true);
          await client.launched('local:app.$index');
        }),
      );
      final state = await personal.snapshot();
      expect(state['entries'].length, 20);
      expect(state['favorites'].length, 20);
      expect(state['recents'].length, 20);
      expect(
        await File('${root.path}/personal-desktop.json.tmp').exists(),
        false,
      );
    },
  );

  test(
    'probes never become recent; malformed reorder and identities cannot corrupt data',
    () async {
      await personal.remember(nodeId: 'local', packId: 'app', name: 'App');
      expect((await personal.snapshot())['recents'], isEmpty);
      await personal.pin('local:app', true);
      await expectLater(personal.reorder([]), throwsFormatException);
      await expectLater(
        personal.reorder(['local:app', 'local:app']),
        throwsFormatException,
      );
      await expectLater(
        personal.remember(
          nodeId: '192.0.2.1',
          packId: 'app',
          name: 'Unverified',
        ),
        throwsFormatException,
      );
      await expectLater(
        personal.remember(
          nodeId: remote,
          packId: 'app',
          name: 'Bad',
          address: 'http://user:secret@192.0.2.1/',
        ),
        throwsFormatException,
      );
      final state = await personal.snapshot();
      expect(state['favorites'], ['local:app']);
      expect(state['entries'].length, 1);
    },
  );

  test(
    'future schema and malformed data are preserved rather than erased',
    () async {
      final file = File('${root.path}/personal-desktop.json');
      for (final content in [
        '{broken',
        jsonEncode({'version': 99}),
      ]) {
        await file.writeAsString(content);
        await expectLater(
          personal.aliasNode('local', 'Home'),
          throwsFormatException,
        );
        expect(await file.readAsString(), content);
      }
    },
  );

  test(
    'durable preferences validate values and remain independent from entries',
    () async {
      await personal.preferences(theme: 'dark', language: 'en');
      await personal.preferences(theme: 'light');
      expect(
        (await PersonalDesktop(PackStore(root)).snapshot())['preferences'],
        {'theme': 'light', 'language': 'en'},
      );
      await expectLater(
        personal.preferences(language: 'invalid'),
        throwsFormatException,
      );
    },
  );
}
