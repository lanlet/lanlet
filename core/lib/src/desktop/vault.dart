import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

/// Passwords never enter argv or preferences. Linux requires an unlocked Secret
/// Service; headless users can use session-only credentials when none exists.
class DesktopVault {
  DesktopVault(this.assets, this.data);
  final String assets, data;
  String tool(String name) =>
      File(p.join(assets, name)).existsSync() ? p.join(assets, name) : name;
  Future<String?> read(String node, String pack) => _run('get', node, pack);
  Future<void> write(String node, String pack, String password) async {
    await _run('put', node, pack, password);
  }

  Future<void> remove(String node, String pack) async {
    await _run('delete', node, pack);
  }

  Future<String?> _run(
    String operation,
    String node,
    String pack, [
    String? password,
  ]) async {
    final String executable;
    final List<String> arguments;
    if (Platform.isWindows) {
      executable = tool('Lanlet.Native.exe');
      arguments = ['--vault', operation, data, '$node:$pack'];
    } else {
      executable = tool('secret-tool');
      arguments = [
        if (operation == 'put') ...[
          'store',
          '--label=Lanlet $pack',
        ] else
          operation == 'get' ? 'lookup' : 'clear',
        'application',
        'lanlet',
        'node',
        node,
        'pack',
        pack,
      ];
    }
    final process = await Process.start(executable, arguments);
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    if (password != null) process.stdin.write(password);
    await process.stdin.close();
    final code = await process.exitCode.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        process.kill();
        throw StateError(
          'Unlock the OS credential store or use session-only access',
        );
      },
    );
    final result = await output, error = await errors;
    if (code != 0) {
      if (operation == 'get' && error.trim().isEmpty) return null;
      throw StateError('OS credential store unavailable: $error');
    }
    return result.isEmpty
        ? null
        : Platform.isWindows
        ? result
        : result.replaceFirst(RegExp(r'\n$'), '');
  }
}
