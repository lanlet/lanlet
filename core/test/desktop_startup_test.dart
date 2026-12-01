import 'dart:convert';
import 'dart:io';

import 'package:lanlet_core/lanlet_core.dart';
import 'package:lanlet_core/src/desktop/manager.dart';
import 'package:lanlet_core/src/desktop/startup.dart';
import 'package:test/test.dart';

final class _FakeStartup implements DesktopStartupControl {
  bool enabled = false;
  int statusCalls = 0;
  int mutationCalls = 0;

  @override
  Future<DesktopStartupStatus> status() async {
    statusCalls++;
    return DesktopStartupStatus(
      enabled: enabled,
      available: true,
      registered: enabled,
    );
  }

  @override
  Future<DesktopStartupStatus> setEnabled(bool value) async {
    mutationCalls++;
    enabled = value;
    return status();
  }
}

void main() {
  test(
    'native startup uses only the fixed profile and running ports',
    () async {
      final calls = <({String executable, List<String> arguments})>[];
      var enabled = false;
      Future<ProcessResult> runner(
        String executable,
        List<String> arguments,
      ) async {
        calls.add((executable: executable, arguments: [...arguments]));
        switch (arguments[1]) {
          case 'enable':
            enabled = true;
          case 'disable':
            enabled = false;
        }
        return ProcessResult(
          1,
          0,
          jsonEncode({
            'enabled': enabled,
            'available': true,
            'registered': enabled,
          }),
          '',
        );
      }

      final startup = NativeDesktopStartup(
        helper: '/distribution/lanlet-service',
        dataPath: '/profile/owned-by-manager',
        managerPort: 19431,
        catalogPort: 19430,
        syntax: DesktopStartupSyntax.linux,
        runner: runner,
      );
      expect((await startup.status()).enabled, false);
      expect((await startup.setEnabled(true)).enabled, true);
      expect(calls.map((call) => call.arguments[1]), [
        'status',
        'enable',
        'status',
      ]);
      for (final call in calls) {
        expect(call.executable, '/distribution/lanlet-service');
        expect(call.arguments, [
          'autostart',
          call.arguments[1],
          '--data',
          '/profile/owned-by-manager',
          '--port',
          '19431',
          '--catalog-port',
          '19430',
        ]);
      }
    },
  );

  test(
    'native startup reports a missing helper without caching a preference',
    () async {
      final startup = NativeDesktopStartup(
        helper: '/missing/helper',
        dataPath: '/profile',
        managerPort: 1,
        catalogPort: 2,
        syntax: DesktopStartupSyntax.windows,
        runner: (executable, arguments) async =>
            throw ProcessException(executable, arguments, 'missing', 2),
      );
      final first = await startup.status();
      final second = await startup.status();
      expect(first.toJson(), {
        'enabled': false,
        'available': false,
        'registered': false,
      });
      expect(second.toJson(), first.toJson());
    },
  );

  test('Windows startup uses its native switch contract', () async {
    late List<String> arguments;
    final startup = NativeDesktopStartup(
      helper: r'C:\Lanlet\desktop\Lanlet.Native.exe',
      dataPath: r'C:\Fixture Profiles\Lanlet',
      managerPort: 19431,
      catalogPort: 19430,
      syntax: DesktopStartupSyntax.windows,
      runner: (executable, received) async {
        arguments = [...received];
        return ProcessResult(
          1,
          0,
          '{"enabled":false,"available":true,"registered":false}',
          '',
        );
      },
    );
    await startup.status();
    expect(arguments, [
      '--startup',
      'status',
      '--data',
      r'C:\Fixture Profiles\Lanlet',
      '--port',
      '19431',
      '--catalog-port',
      '19430',
    ]);
  });

  test(
    'startup mutations require action-specific OS readback postconditions',
    () async {
      var calls = 0;
      final vanishedAfterEnable = NativeDesktopStartup(
        helper: '/helper',
        dataPath: '/profile',
        managerPort: 1,
        catalogPort: 2,
        syntax: DesktopStartupSyntax.linux,
        runner: (executable, arguments) async {
          if (calls++ == 0) {
            return ProcessResult(
              1,
              0,
              '{"enabled":true,"available":true,"registered":true}',
              '',
            );
          }
          throw ProcessException(executable, arguments, 'missing', 2);
        },
      );
      await expectLater(
        vanishedAfterEnable.setEnabled(true),
        throwsA(
          isA<StateError>().having(
            (error) => '$error',
            'message',
            contains('could not be enabled'),
          ),
        ),
      );

      final retainedAfterDisable = NativeDesktopStartup(
        helper: '/helper',
        dataPath: '/profile',
        managerPort: 1,
        catalogPort: 2,
        syntax: DesktopStartupSyntax.linux,
        runner: (executable, arguments) async => ProcessResult(
          1,
          0,
          '{"enabled":false,"available":false,"registered":true}',
          '',
        ),
      );
      await expectLater(
        retainedAfterDisable.setEnabled(false),
        throwsA(
          isA<StateError>().having(
            (error) => '$error',
            'message',
            contains('could not be disabled'),
          ),
        ),
      );

      final missingDuringDisable = NativeDesktopStartup(
        helper: '/missing/helper',
        dataPath: '/profile',
        managerPort: 1,
        catalogPort: 2,
        syntax: DesktopStartupSyntax.linux,
        runner: (executable, arguments) async =>
            throw ProcessException(executable, arguments, 'missing', 2),
      );
      await expectLater(
        missingDuringDisable.setEnabled(false),
        throwsA(
          isA<StateError>().having(
            (error) => '$error',
            'message',
            contains('could not be disabled'),
          ),
        ),
      );

      final alreadyClear = NativeDesktopStartup(
        helper: '/helper',
        dataPath: '/profile',
        managerPort: 1,
        catalogPort: 2,
        syntax: DesktopStartupSyntax.linux,
        runner: (executable, arguments) async => ProcessResult(
          1,
          0,
          '{"enabled":false,"available":false,"registered":false}',
          '',
        ),
      );
      expect((await alreadyClear.setEnabled(false)).registered, false);
    },
  );

  test(
    'startup API is authenticated, explicit and absent from state polls',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lanlet-startup-api-',
      );
      final startup = _FakeStartup();
      final manager = await DesktopManager.start(
        PackStore(directory),
        assets: Directory('../desktop').absolute.path,
        port: 0,
        catalogPort: 0,
        startup: startup,
      );
      final client = HttpClient();
      Future<HttpClientResponse> call(
        String path, {
        Map<String, Object?>? body,
        bool authorized = true,
        bool origin = true,
      }) async {
        final request = await client.openUrl(
          body == null ? 'GET' : 'POST',
          Uri.parse('${manager.origin}/api/$path'),
        );
        if (authorized) {
          request.headers.set('Authorization', 'Bearer ${manager.token}');
        }
        if (body != null) {
          if (origin) request.headers.set('Origin', manager.origin);
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(body));
        }
        return request.close();
      }

      Future<Map<String, dynamic>> read(HttpClientResponse response) async {
        final text = await utf8.decoder.bind(response).join();
        return text.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(text) as Map<String, dynamic>;
      }

      try {
        var response = await call('state');
        expect(response.statusCode, 200);
        final managerState = await read(response);
        expect(managerState['desktopVersion'], '0.4.7');
        expect(managerState.containsKey('startup'), false);
        expect(startup.statusCalls, 0);

        response = await call('startup', authorized: false);
        expect(response.statusCode, 401);
        await response.drain<void>();

        response = await call('startup');
        expect(response.statusCode, 200);
        expect(await read(response), {
          'enabled': false,
          'available': true,
          'registered': false,
        });
        expect(startup.statusCalls, 1);

        for (final body in <Map<String, Object?>>[
          {'enabled': true, 'userAction': false},
          {'enabled': true, 'userAction': true, 'data': '/other-profile'},
        ]) {
          response = await call('startup', body: body);
          expect(response.statusCode, 400);
          await response.drain<void>();
        }
        expect(startup.mutationCalls, 0);

        response = await call(
          'startup',
          body: {'enabled': true, 'userAction': true},
          origin: false,
        );
        expect(response.statusCode, 403);
        await response.drain<void>();
        expect(startup.mutationCalls, 0);

        response = await call(
          'startup',
          body: {'enabled': true, 'userAction': true},
        );
        expect(response.statusCode, 200);
        expect(await read(response), {
          'enabled': true,
          'available': true,
          'registered': true,
        });
        expect(startup.mutationCalls, 1);
        expect(startup.statusCalls, 2);
      } finally {
        client.close(force: true);
        await manager.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
