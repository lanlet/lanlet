import 'dart:io';

import 'package:lanlet_core/lanlet_core.dart';
import 'package:lanlet_core/src/tls_listener.dart';
import 'package:test/test.dart';

void main() {
  test(
    'OS-assigned fallback retains TLS identity and rejects a wrong pin',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'lanlet-tls-fallback-',
      );
      addTearDown(() => root.delete(recursive: true));
      final identity = await NodeIdentity.load(PackStore(root));
      final listener = await bindPreferredTlsPort(40505, (port) async {
        if (port != 0) {
          throw const SocketException('reserved', osError: OSError('', 1));
        }
        return HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          port,
          identity.context(),
        );
      });
      addTearDown(() => listener.close(force: true));
      listener.listen((request) => request.response.close());
      final correct = PinnedNodeClient(identity.nodeId);
      final wrong = PinnedNodeClient('0' * 64);
      addTearDown(correct.close);
      addTearDown(wrong.close);
      final address = Uri.parse('https://127.0.0.1:${listener.port}/');
      final response = await correct.request(address);
      expect(response.statusCode, HttpStatus.ok);
      await response.drain<void>();
      await expectLater(
        wrong.request(address),
        throwsA(isA<HandshakeException>()),
      );
    },
  );

  test('available TLS ports keep the preferred address', () async {
    final attempts = <int>[];
    final result = await bindPreferredTlsPort(40505, (port) async {
      attempts.add(port);
      return port;
    });
    expect(result, 40505);
    expect(attempts, [40505]);
  });

  for (final errno in [1, 13, 10013]) {
    test(
      'forbidden TLS port ($errno) requests an OS-assigned TLS port',
      () async {
        final attempts = <int>[];
        final result = await bindPreferredTlsPort(40505, (port) async {
          attempts.add(port);
          if (port != 0) {
            throw SocketException('bind denied', osError: OSError('', errno));
          }
          return 42731;
        });
        expect(result, 42731);
        expect(attempts, [40505, 0]);
      },
    );
  }

  test('conflicts and other failures preserve the original error', () async {
    for (final error in [
      const SocketException('busy', osError: OSError('', 98)),
      const SocketException('unavailable', osError: OSError('', 99)),
      const SocketException('denied without errno'),
      const HandshakeException('invalid identity'),
    ]) {
      final attempts = <int>[];
      await expectLater(
        bindPreferredTlsPort(40505, (port) async {
          attempts.add(port);
          throw error;
        }),
        throwsA(same(error)),
      );
      expect(attempts, [40505]);
    }
  });

  test(
    'failure of OS-assigned TLS bind propagates without another retry',
    () async {
      final attempts = <int>[];
      const error = SocketException('denied', osError: OSError('', 1));
      await expectLater(
        bindPreferredTlsPort(40505, (port) async {
          attempts.add(port);
          throw error;
        }),
        throwsA(same(error)),
      );
      expect(attempts, [40505, 0]);
    },
  );
}
