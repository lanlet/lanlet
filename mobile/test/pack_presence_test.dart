import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/pack_presence.dart';

PackProbeTarget target(int id, {String address = 'http://127.0.0.1:19430/'}) =>
    PackProbeTarget(
      {'nodeId': 'a' * 64, 'address': address},
      {'id': 'app.$id', 'securePort': 24000 + id, 'access': 'public'},
    );

void main() {
  test(
    'offline favorites recover without reordering and evidence expires',
    () async {
      var now = DateTime.utc(2026);
      final cache = PackPresenceCache(clock: () => now);
      final savedOrder = [target(2), target(1)];
      final before = savedOrder.map((t) => t.key).toList();
      await cache.refresh(savedOrder, (_) async => PackPresence.unreachable);
      expect(cache.state(savedOrder.first), PackPresence.unreachable);
      now = now.add(const Duration(seconds: 11));
      await cache.refresh(savedOrder, (_) async => PackPresence.available);
      expect(cache.state(savedOrder.first), PackPresence.available);
      expect(savedOrder.map((t) => t.key), before);
      expect(
        cache.state(target(2, address: 'http://127.0.0.2:19430/')),
        PackPresence.unknown,
      );
      now = now.add(const Duration(seconds: 31));
      expect(cache.state(savedOrder.first), PackPresence.unknown);
    },
  );
  test(
    'background batches are bounded and invalidation discards late results',
    () async {
      final cache = PackPresenceCache();
      final targets = List.generate(12, target);
      final gate = Completer<void>();
      var active = 0, peak = 0, calls = 0;
      final pending = cache.refresh(targets, (_) async {
        calls++;
        active++;
        if (active > peak) peak = active;
        await gate.future;
        active--;
        return PackPresence.available;
      });
      await Future<void>.delayed(Duration.zero);
      expect(calls, 2);
      gate.complete();
      await pending;
      expect(calls, 8);
      expect(peak, 2);
      expect(
        targets.where((t) => cache.state(t) == PackPresence.available),
        hasLength(8),
      );
      await cache.refresh(targets, (_) async => PackPresence.locked);
      expect(
        targets.where((t) => cache.state(t) == PackPresence.locked),
        hasLength(4),
      );
      final slow = Completer<PackPresence>();
      final stale = cache.refresh(
        [targets.first],
        (_) => slow.future,
        force: true,
      );
      cache.invalidate();
      slow.complete(PackPresence.available);
      await stale;
      expect(cache.state(targets.first), PackPresence.unknown);
    },
  );
}
