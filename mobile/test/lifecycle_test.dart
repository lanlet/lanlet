import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/hosting.dart';
import 'package:lanlet/preferences.dart';
import 'package:lanlet_core/lanlet_core.dart';

void main() {
  test('local Host diagnostics expose errno without exception secrets', () {
    const socket = SocketException(
      'secret-key-content',
      osError: OSError('secret-address', 13),
      port: 19430,
    );
    expect(localHostDiagnostic(socket), 'SocketException errno=13 port=19430');
    expect(
      localHostDiagnostic(const FormatException('private-key-content')),
      'FormatException',
    );
  });

  test(
    'corrupt preferences recover safely and next write replaces atomically',
    () async {
      final dir = await Directory.systemTemp.createTemp('lanlet-preferences-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/settings.json');
      await file.writeAsString('{broken');
      final recovered = await Preferences.load(file);
      expect(recovered.recovered, isTrue);
      expect(recovered.published, isEmpty);
      expect(recovered.shareApk, isFalse);
      await Preferences(published: {'example'}, shareApk: true).save(file);
      expect((await Preferences.load(file)).published, {'example'});
      expect(await File('${file.path}.tmp').exists(), isFalse);
    },
  );
  test(
    'transient app-origin bind conflict retries in place after release',
    () async {
      final dir = await Directory.systemTemp.createTemp('lanlet-bind-retry-');
      addTearDown(() => dir.delete(recursive: true));
      final store = PackStore(dir);
      final installed = await store.install(
        File('test/fixtures/confirm-1.0.0.zip'),
      );
      final blocker = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        installed.port,
      );
      final catalogReservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final catalogPort = catalogReservation.port;
      await catalogReservation.close();
      var attempts = 0;
      final host = await retryLocalBind(
        () async {
          attempts++;
          try {
            return await LanletHost.start(store, port: catalogPort);
          } on SocketException {
            if (attempts == 1) {
              unawaited(
                Future<void>.delayed(
                  const Duration(milliseconds: 30),
                  blocker.close,
                ),
              );
            }
            rethrow;
          }
        },
        delay: const Duration(milliseconds: 50),
        attempts: 4,
      );
      addTearDown(host.close);
      expect(attempts, greaterThan(1));
      expect(host.port, catalogPort);
      expect(host.localUrl(installed.id).port, installed.port);
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final response = await (await http.getUrl(
        host.localUrl(installed.id),
      )).close();
      expect(response.statusCode, 200);
      await response.drain<void>();
    },
  );
  test(
    'persistent EADDRINUSE is bounded and other failures are not retried',
    () async {
      var attempts = 0;
      const occupied = SocketException(
        'occupied',
        osError: OSError('in use', 98),
      );
      await expectLater(
        retryLocalBind(
          () async {
            attempts++;
            throw occupied;
          },
          attempts: 3,
          delay: Duration.zero,
        ),
        throwsA(same(occupied)),
      );
      expect(attempts, 3);
      for (final error in [
        const SocketException('denied', osError: OSError('denied', 13)),
        const FormatException('invalid local data'),
      ]) {
        attempts = 0;
        await expectLater(
          retryLocalBind(() async {
            attempts++;
            throw error;
          }, delay: Duration.zero),
          throwsA(same(error)),
        );
        expect(attempts, 1);
      }
    },
  );
  test(
    'canceled engine closes a late host without starting fallback listeners',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'lanlet-canceled-start-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final store = PackStore(dir);
      final pack = await store.install(File('test/fixtures/confirm-1.0.0.zip'));
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = reservation.port;
      await reservation.close();
      var current = true, serviceCalls = 0;
      await expectLater(
        replaceHost(
          store: store,
          previous: null,
          shared: false,
          published: {},
          port: port,
          retryInitialBind: true,
          shouldContinue: () => current,
          apk: () async => null,
          stopAdvertising: () async {},
          advertise: (_) async {},
          setHosting: (_) async {
            serviceCalls++;
            current = false;
          },
        ),
        throwsStateError,
      );
      expect(serviceCalls, 1);
      final catalog = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      final app = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        pack.port,
      );
      await catalog.close();
      await app.close();
    },
  );

  for (final failure in ['start-service', 'advertise', 'stop-advertise']) {
    test(
      '$failure failure closes shared host and falls back to private listeners',
      () async {
        final dir = await Directory.systemTemp.createTemp('lanlet-host-');
        addTearDown(() => dir.delete(recursive: true));
        final store = PackStore(dir);
        final previous = await LanletHost.start(store, shared: true, port: 0);
        final port = previous.port;
        final hosting = <bool>[];
        final result = await replaceHost(
          store: store,
          previous: previous,
          shared: failure != 'stop-advertise',
          published: {},
          port: port,
          apk: () async => null,
          stopAdvertising: () async {
            if (failure == 'stop-advertise') {
              throw StateError('NSD stop failed');
            }
          },
          advertise: (_) async {
            if (failure == 'advertise') {
              throw StateError('NSD advertise failed');
            }
          },
          setHosting: (enabled) async {
            hosting.add(enabled);
            if (enabled && failure == 'start-service') {
              throw StateError('FGS failed');
            }
          },
        );
        addTearDown(result.host.close);
        expect(result.error, isNotNull);
        expect(result.host.shared, isFalse);
        expect(result.host.port, port);
        expect(hosting.last, isFalse);
      },
    );
  }
}
