import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

final class DesktopStartupStatus {
  const DesktopStartupStatus({
    required this.enabled,
    required this.available,
    required this.registered,
    this.confirmed = true,
  });

  final bool enabled;
  final bool available;
  final bool registered;

  /// False only when the native helper itself could not be reached. This is
  /// intentionally not exposed to the browser as OS availability.
  final bool confirmed;

  Map<String, bool> toJson() => {
    'enabled': enabled,
    'available': available,
    'registered': registered,
  };
}

abstract interface class DesktopStartupControl {
  Future<DesktopStartupStatus> status();

  Future<DesktopStartupStatus> setEnabled(bool enabled);
}

typedef StartupProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

enum DesktopStartupSyntax { windows, linux }

/// Runs the fixed native startup helper for this desktop distribution.
///
/// Callers can choose only the desired boolean state. The executable, profile,
/// ports and command-line shape are supplied by the running manager and never
/// accepted from the browser.
final class NativeDesktopStartup implements DesktopStartupControl {
  NativeDesktopStartup({
    required this.helper,
    required this.dataPath,
    required this.managerPort,
    required this.catalogPort,
    required this.syntax,
    StartupProcessRunner? runner,
  }) : _runner = runner ?? _runProcess;

  factory NativeDesktopStartup.forCurrentPlatform({
    required String assets,
    required Directory data,
    required int managerPort,
    required int catalogPort,
  }) {
    if (!Platform.isWindows && !Platform.isLinux) {
      return NativeDesktopStartup(
        helper: '',
        dataPath: data.absolute.path,
        managerPort: managerPort,
        catalogPort: catalogPort,
        syntax: DesktopStartupSyntax.linux,
        runner: _unavailableRunner,
      );
    }
    final helper = Platform.isWindows
        ? p.join(assets, 'Lanlet.Native.exe')
        : _linuxHelper(assets);
    return NativeDesktopStartup(
      helper: helper,
      dataPath: data.absolute.path,
      managerPort: managerPort,
      catalogPort: catalogPort,
      syntax: Platform.isWindows
          ? DesktopStartupSyntax.windows
          : DesktopStartupSyntax.linux,
    );
  }

  final String helper;
  final String dataPath;
  final int managerPort;
  final int catalogPort;
  final DesktopStartupSyntax syntax;
  final StartupProcessRunner _runner;

  static String _linuxHelper(String assets) {
    final packaged = p.normalize(p.join(assets, '..', 'lanlet-service'));
    if (File(packaged).existsSync()) return packaged;
    // Source-tree runs keep the script below desktop/linux. Packaged builds
    // always use the sibling path above.
    return p.join(assets, 'linux', 'lanlet-service');
  }

  static Future<ProcessResult> _unavailableRunner(
    String executable,
    List<String> arguments,
  ) async => ProcessResult(
    0,
    0,
    '{"enabled":false,"available":false,"registered":false}',
    '',
  );

  static Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments,
  ) async {
    final process = await Process.start(executable, arguments);
    final output = systemEncoding.decoder.bind(process.stdout).join();
    final errors = systemEncoding.decoder.bind(process.stderr).join();
    try {
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 10),
      );
      return ProcessResult(process.pid, exitCode, await output, await errors);
    } on TimeoutException {
      process.kill();
      await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
      throw TimeoutException('Startup helper timed out');
    }
  }

  List<String> _arguments(String action) => [
    if (syntax == DesktopStartupSyntax.windows) '--startup' else 'autostart',
    action,
    '--data',
    dataPath,
    '--port',
    '$managerPort',
    '--catalog-port',
    '$catalogPort',
  ];

  Future<DesktopStartupStatus> _run(String action) async {
    ProcessResult result;
    try {
      result = await _runner(helper, _arguments(action));
    } on ProcessException catch (error) {
      if (error.errorCode == 2 || error.errorCode == 3) {
        return const DesktopStartupStatus(
          enabled: false,
          available: false,
          registered: false,
          confirmed: false,
        );
      }
      throw StateError('Startup helper could not start');
    } on TimeoutException {
      throw StateError('Startup helper timed out');
    }
    if (result.exitCode != 0) {
      final detail = '${result.stderr}'.trim();
      throw StateError(
        'Startup helper failed (${result.exitCode})'
        '${detail.isEmpty ? '' : ': $detail'}',
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode('${result.stdout}');
    } on FormatException {
      throw const FormatException('Startup helper returned invalid JSON');
    }
    if (decoded is! Map ||
        decoded['enabled'] is! bool ||
        decoded['available'] is! bool) {
      throw const FormatException('Startup helper returned invalid status');
    }
    return DesktopStartupStatus(
      enabled: decoded['enabled'] as bool,
      available: decoded['available'] as bool,
      registered: decoded['registered'] is bool
          ? decoded['registered'] as bool
          : decoded['enabled'] as bool,
    );
  }

  @override
  Future<DesktopStartupStatus> status() => _run('status');

  @override
  Future<DesktopStartupStatus> setEnabled(bool enabled) async {
    final action = enabled ? 'enabled' : 'disabled';
    try {
      final mutation = await _run(enabled ? 'enable' : 'disable');
      if (!mutation.confirmed) {
        throw StateError('Startup helper is unavailable');
      }
    } catch (error) {
      throw StateError('Startup could not be $action: $error');
    }
    // The mutation result is not treated as state. Always read the OS back.
    late DesktopStartupStatus current;
    try {
      current = await status();
    } catch (error) {
      throw StateError(
        'Startup could not be $action: final state was not confirmed',
      );
    }
    if (!current.confirmed) {
      throw StateError(
        'Startup could not be $action: final state was not confirmed',
      );
    }
    if (enabled && (!current.enabled || !current.registered)) {
      throw StateError(
        'Startup could not be enabled: the operating system reports it off',
      );
    }
    if (!enabled && (current.enabled || current.registered)) {
      throw StateError(
        'Startup could not be disabled: the operating system still reports a registration',
      );
    }
    return current;
  }
}
