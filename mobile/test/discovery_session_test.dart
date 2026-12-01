import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/discovery_session.dart';

void main() {
  test('file-only library flow never starts discovery', () async {
    final calls = <String>[];
    final session = DiscoverySession(
      start: (id) async => calls.add('start:$id'),
      stop: (id) async => calls.add('stop:$id'),
    );

    expect(wantsNearbyDiscovery(tab: 0, foreground: true), isFalse);
    await session.setWanted(false);
    expect(calls, isEmpty);
  });

  test(
    'nearby tab starts, leaving stops, and re-entry gets a fresh scan',
    () async {
      final calls = <String>[];
      final session = DiscoverySession(
        start: (id) async => calls.add('start:$id'),
        stop: (id) async => calls.add('stop:$id'),
      );

      await session.setWanted(true);
      await session.setWanted(false);
      await session.setWanted(true);
      expect(calls, ['start:1', 'stop:1', 'start:2']);
    },
  );

  test(
    'background stops and foreground restart preserves serialized order',
    () async {
      final calls = <String>[];
      final session = DiscoverySession(
        start: (id) async => calls.add('start:$id'),
        stop: (id) async => calls.add('stop:$id'),
      );

      await session.setWanted(wantsNearbyDiscovery(tab: 1, foreground: true));
      await session.setWanted(wantsNearbyDiscovery(tab: 1, foreground: false));
      await session.setWanted(wantsNearbyDiscovery(tab: 1, foreground: true));
      await session.restartIfWanted();
      await session.close();
      expect(calls, [
        'start:1',
        'stop:1',
        'start:2',
        'stop:2',
        'start:3',
        'stop:3',
      ]);
    },
  );

  test('restart is inert when nearby discovery is not wanted', () async {
    final calls = <String>[];
    final session = DiscoverySession(
      start: (id) async => calls.add('start:$id'),
      stop: (id) async => calls.add('stop:$id'),
    );
    await session.restartIfWanted();
    expect(calls, isEmpty);
  });
}
