import 'dart:io';
import 'package:lanlet_core/lanlet_core.dart';

class HostStart {
  HostStart(this.host, {this.error});
  final LanletHost host;
  final Object? error;
}

/// Startup diagnostics deliberately exclude exception messages, addresses and
/// file contents, which can contain credentials or identity material.
String localHostDiagnostic(Object error) => error is SocketException
    ? '${error.runtimeType} errno=${error.osError?.errorCode} port=${error.port}'
    : '${error.runtimeType}';

bool isAddressInUse(Object error) {
  if (error is! SocketException) return false;
  if (const {98, 48, 10048}.contains(error.osError?.errorCode)) return true;
  // The Dart VM detects a duplicate in-process listener before asking the OS,
  // so overlapping Flutter engines can report this exact bind conflict without
  // an EADDRINUSE errno. Do not retry arbitrary SocketException messages.
  return error.osError?.message ==
      'The shared flag to bind() needs to be `true` if binding multiple times on the same (address, port) combination.';
}

/// Android can briefly overlap old/new engines during an in-place upgrade.
/// Keep the original origin and retry only the OS's explicit EADDRINUSE error.
Future<T> retryLocalBind<T>(
  Future<T> Function() start, {
  int attempts = 8,
  Duration delay = const Duration(milliseconds: 200),
  bool Function()? shouldContinue,
}) async {
  for (var attempt = 0; ; attempt++) {
    if (shouldContinue?.call() == false) {
      throw StateError('Host initialization canceled');
    }
    try {
      return await start();
    } catch (error) {
      if (!isAddressInUse(error) || attempt + 1 >= attempts) rethrow;
      await Future<void>.delayed(delay);
    }
  }
}

/// Every failed sharing transition closes public listeners before restoring
/// private use, even if a platform API fails while shutting down advertising.
Future<HostStart> replaceHost({
  required PackStore store,
  required LanletHost? previous,
  required bool shared,
  required Set<String> published,
  required Future<File?> Function() apk,
  required Future<void> Function() stopAdvertising,
  required Future<void> Function(LanletHost) advertise,
  required Future<void> Function(bool) setHosting,
  int port = 19430,
  bool retryInitialBind = false,
  bool Function()? shouldContinue,
}) async {
  LanletHost? next;
  void requireCurrent() {
    if (shouldContinue?.call() == false) {
      throw StateError('Host initialization canceled');
    }
  }

  try {
    await previous?.close();
    requireCurrent();
    await stopAdvertising();
    requireCurrent();
    final installer = await apk();
    Future<LanletHost> start() => LanletHost.start(
      store,
      port: port,
      shared: shared,
      published: published,
      apk: installer,
    );
    final started = retryInitialBind && !shared && previous == null
        ? await retryLocalBind<LanletHost>(
            start,
            shouldContinue: shouldContinue,
          )
        : await start();
    next = started;
    requireCurrent();
    await setHosting(shared);
    requireCurrent();
    if (shared) await advertise(started);
    requireCurrent();
    return HostStart(started);
  } catch (error) {
    await next?.close();
    await previous?.close();
    // A disposed engine must not create a fallback listener, nor stop the
    // foreground service that its successor may already own.
    if (shouldContinue?.call() == false) rethrow;
    try {
      await stopAdvertising();
    } catch (_) {
      /* Public listeners are closed. */
    }
    try {
      await setHosting(false);
    } catch (_) {
      /* Private fallback stays safe. */
    }
    if (!shared && isAddressInUse(error)) rethrow;
    requireCurrent();
    final fallback = await LanletHost.start(store, port: port);
    if (shouldContinue?.call() == false) {
      await fallback.close();
      rethrow;
    }
    return HostStart(fallback, error: error);
  }
}
