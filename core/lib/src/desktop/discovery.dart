import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

/// Uses the operating system's DNS-SD implementation, shared with Android NSD.
class DesktopDiscovery {
  DesktopDiscovery(this.assets);
  final String assets;
  final Map<String, Map<String, dynamic>> nodes = {};
  final List<Process> _processes = [];
  String? error;
  Future<void> start({int? port, String? label}) async {
    await stop();
    error = null;
    try {
      if (Platform.isWindows) {
        final process =
            await Process.start(p.join(assets, 'Lanlet.Native.exe'), [
              '--discovery',
              '${port ?? 0}',
              label ?? 'Lanlet-${Platform.localHostname}',
              '$pid',
            ]);
        _listen(process, (line) {
          final item = jsonDecode(line) as Map<String, dynamic>;
          if (item['event'] == 'error') {
            error = item['message'] as String;
            return;
          }
          if (item['event'] == 'registered') return;
          final name = item['name'] as String;
          if (item['event'] == 'lost') {
            nodes.remove(name);
          } else {
            nodes[name] = item;
          }
        });
      } else {
        String executable(String name) {
          final bundled = File(p.join(assets, name));
          return bundled.existsSync() ? bundled.path : name;
        }

        final browse = await Process.start(executable('avahi-browse'), [
          '--parsable',
          '--resolve',
          '--no-db-lookup',
          '--ignore-local',
          '_lanlet._tcp',
        ]);
        _listen(browse, (line) {
          final parts = line.split(';');
          if (parts.length < 6) return;
          final key = '${parts[1]}:${parts[2]}:${parts[3]}';
          if (parts[0] == '-') {
            nodes.remove(key);
            return;
          }
          if (parts[0] != '=' || parts.length < 9 || parts[2] != 'IPv4') return;
          final host = InternetAddress.tryParse(parts[7]);
          final port = int.tryParse(parts[8]);
          if (host == null || port == null || port < 1 || port > 65535) return;
          nodes[key] = {
            'name': parts[3].replaceAllMapped(
              RegExp(r'\\(\d{3})'),
              (m) => String.fromCharCode(int.parse(m[1]!)),
            ),
            'host': host.address,
            'port': port,
          };
        });
        if (port != null) {
          final publish =
              await Process.start(executable('avahi-publish-service'), [
                label ?? 'Lanlet-${Platform.localHostname}',
                '_lanlet._tcp',
                '$port',
                'version=1',
              ]);
          _listen(publish, (_) {});
        }
      }
    } catch (e) {
      error = 'Discovery unavailable: $e';
    }
  }

  void _listen(Process process, void Function(String) onLine) {
    _processes.add(process);
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (!_processes.contains(process)) return;
          try {
            onLine(line);
          } catch (_) {
            /* Ignore malformed/unrelated records. */
          }
        });
    process.stderr.transform(utf8.decoder).listen((line) {
      if (!_processes.contains(process)) return;
      if (!line.startsWith('Failed to resolve service')) error = line.trim();
    });
    unawaited(
      process.exitCode.then((code) {
        if (_processes.contains(process) && code != 0) {
          error =
              'Discovery process exited ($code). Install/start Avahi on Linux.';
        }
      }),
    );
  }

  Future<void> stop() async {
    final processes = List<Process>.of(_processes);
    _processes.clear();
    nodes.clear();
    for (final process in processes) {
      process.kill();
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {
        process.kill(ProcessSignal.sigkill);
      }
    }
  }
}
