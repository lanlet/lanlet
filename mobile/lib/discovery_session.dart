import 'dart:async';

bool wantsNearbyDiscovery({required int tab, required bool foreground}) =>
    tab == 1 && foreground;

/// Serializes NSD transitions so quick tab/lifecycle changes cannot leave a
/// stale scan running. Advertising is intentionally managed elsewhere.
class DiscoverySession {
  DiscoverySession({required this.start, required this.stop});

  final Future<void> Function(int scanId) start;
  final Future<void> Function(int scanId) stop;

  bool _wanted = false;
  bool _active = false;
  bool _closed = false;
  int _scanId = 0;
  Future<void> _tail = Future<void>.value();

  bool get active => _active;
  int get scanId => _scanId;

  Future<void> setWanted(bool value) {
    if (!_closed) _wanted = value;
    return _enqueue(_reconcile);
  }

  Future<void> restartIfWanted() => _enqueue(() async {
    if (!_wanted || _closed) return;
    await _stop();
    if (_wanted && !_closed) await _start();
  });

  Future<void> close() {
    _closed = true;
    _wanted = false;
    return _enqueue(_reconcile);
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _reconcile() async {
    while (_active != (_wanted && !_closed)) {
      if (_wanted && !_closed) {
        await _start();
      } else {
        await _stop();
      }
    }
  }

  Future<void> _start() async {
    final id = ++_scanId;
    await start(id);
    _active = true;
  }

  Future<void> _stop() async {
    if (!_active) return;
    final id = _scanId;
    await stop(id);
    _active = false;
  }
}
