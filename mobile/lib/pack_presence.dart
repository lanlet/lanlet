import 'dart:async';

class PackProbeTarget {
  PackProbeTarget(Map<String, dynamic> node, Map<String, dynamic> pack)
    : node = Map<String, dynamic>.from(node),
      pack = Map<String, dynamic>.from(pack);
  final Map<String, dynamic> node, pack;
  String get key => '${node['nodeId']}:${pack['id']}';
  String get revision =>
      '${node['address']}|${pack['securePort']}|${pack['access']}';
}

enum PackPresence { available, locked, closed, unreachable, unknown }

/// Ephemeral observations of the actual pack endpoint, never catalog liveness.
/// Polling does not change favorites, recents, aliases or stored credentials.
class PackPresenceCache {
  PackPresenceCache({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  final _results =
      <String, ({String revision, PackPresence state, DateTime at})>{};
  bool _busy = false, _closed = false;
  int _generation = 0;
  PackPresence state(PackProbeTarget target) {
    final value = _results[target.key];
    if (value == null ||
        value.revision != target.revision ||
        _clock().difference(value.at) >= const Duration(seconds: 30)) {
      return PackPresence.unknown;
    }
    return value.state;
  }

  void invalidate() {
    _generation++;
    _results.clear();
  }

  void invalidateNode(String nodeId) {
    _results.removeWhere((key, _) => key.startsWith('$nodeId:'));
  }

  void pause() {
    _generation++;
  }

  void close() {
    _closed = true;
    invalidate();
  }

  Future<void> refresh(
    Iterable<PackProbeTarget> candidates,
    Future<PackPresence> Function(PackProbeTarget) probe, {
    bool force = false,
    void Function()? onChanged,
  }) async {
    if (_busy || _closed) return;
    final unique = {for (final target in candidates) target.key: target};
    final now = _clock();
    final work =
        unique.values.where((target) {
          final previous = _results[target.key];
          return force ||
              previous == null ||
              previous.revision != target.revision ||
              now.difference(previous.at) >= const Duration(seconds: 10);
        }).toList()..sort(
          (a, b) => (_results[a.key]?.at ?? DateTime(0)).compareTo(
            _results[b.key]?.at ?? DateTime(0),
          ),
        );
    _busy = true;
    final generation = _generation;
    try {
      // At most eight endpoints per tick, and two concurrent pinned requests.
      final limited = work.take(8).toList();
      for (var offset = 0; offset < limited.length; offset += 2) {
        if (_closed || generation != _generation) break;
        await Future.wait(
          limited.skip(offset).take(2).map((target) async {
            PackPresence result;
            try {
              result = await probe(target);
            } catch (_) {
              result = PackPresence.unreachable;
            }
            if (_closed || generation != _generation) return;
            _results[target.key] = (
              revision: target.revision,
              state: result,
              at: _clock(),
            );
            onChanged?.call();
          }),
        );
      }
    } finally {
      _busy = false;
    }
  }
}
