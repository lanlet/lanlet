import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:args/args.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:path/path.dart' as p;
import 'package:lanlet_core/src/desktop/manager.dart';

const usage = '''
Lanlet CLI · Local Web 1.0
  lanlet [--data DIR] serve [--port 19430] [--share ID ... | --share-all] [--apk FILE]
  lanlet pack WEB_DIR OUTPUT.zip
  lanlet check FILE
  lanlet [--data DIR] install FILE
  lanlet [--data DIR] list
  lanlet [--data DIR] export ID OUTPUT.zip
  lanlet [--data DIR] remove ID
  lanlet [--data DIR] desktop [--assets DIR] [--port 19431] [--catalog-port 19430]
  lanlet version

serve starts Lanlet Host. By default only this computer can connect.
--share publishes the selected programs, their downloads and their shared files.''';

List<String> _operands(ArgResults cmd, int count) {
  if (cmd.rest.length != count)
    throw FormatException(
      'Wrong arguments for ${cmd.name}. See lanlet --help.',
    );
  return cmd.rest;
}

Future<void> _atomicFile(File target, Future<void> Function(File) write) async {
  await target.absolute.parent.create(recursive: true);
  final stage = await target.absolute.parent.createTemp('.lanlet-output-');
  try {
    final temp = File(p.join(stage.path, p.basename(target.path)));
    await write(temp);
    await temp.rename(target.absolute.path);
  } finally {
    await stage.delete(recursive: true);
  }
}

Future<void> _pack(Directory source, File output) async {
  final base = await source.resolveSymbolicLinks();
  final outputDir = output.absolute.parent;
  await outputDir.create(recursive: true);
  final dest = p.join(
    await outputDir.resolveSymbolicLinks(),
    p.basename(output.path),
  );
  if (p.isWithin(base, dest) || base == dest)
    throw FormatException('Choose an output outside the Web directory');
  final files = <File>[];
  Future<void> collect(Directory dir) async {
    await for (final member in dir.list(followLinks: false)) {
      if (p.basename(member.path).startsWith('.')) continue;
      if (member is Directory) {
        await collect(member);
      } else if (member is File) {
        if (files.length >= 4096) throw FormatException('Maximum 4096 files');
        files.add(member);
      } else {
        throw FormatException('Unsupported file type: ${member.path}');
      }
    }
  }

  await collect(Directory(base));
  files.sort((a, b) => a.path.compareTo(b.path));
  final archive = Archive();
  var total = 0;
  for (final file in files) {
    total += await file.length();
    if (total > 200 * 1024 * 1024)
      throw FormatException('Web build exceeds 200 MiB');
    final member = p.posix.joinAll(p.split(p.relative(file.path, from: base)));
    archive.addFile(ArchiveFile.bytes(member, await file.readAsBytes()));
  }
  await _atomicFile(output, (temp) async {
    await temp.writeAsBytes(
      ZipEncoder().encodeBytes(archive, modified: DateTime.utc(2000)),
      flush: true,
    );
    final info = await checkPack(temp);
    stdout.writeln('${info.id} ${info.version}  sha256 ${info.digest}');
  });
}

Future<void> _serve(PackStore store, ArgResults cmd) async {
  _operands(cmd, 0);
  final port = int.tryParse(cmd['port'] as String);
  if (port == null || port < 0 || port > 65535)
    throw FormatException('Invalid catalog port');
  final ids = (cmd['share'] as List<String>).toSet(),
      all = cmd['share-all'] as bool;
  if (ids.isNotEmpty && all)
    throw FormatException('Choose --share or --share-all');
  final installed = await store.list(),
      missing = ids.difference(installed.map((p) => p.id).toSet());
  if (missing.isNotEmpty)
    throw FormatException('Unknown pack: ${missing.join(', ')}');
  final file = cmd['apk'] == null ? null : File(cmd['apk'] as String);
  if (file != null && !await file.exists())
    throw FormatException('APK file does not exist');
  final shared = all || ids.isNotEmpty || file != null;
  final host = await LanletHost.start(
    store,
    port: port,
    shared: shared,
    published: all ? null : ids,
    apk: file,
  );
  stdout.writeln('Lanlet Host  http://127.0.0.1:${host.port}/');
  if (shared) {
    for (final net in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    )) {
      for (final ip in net.addresses) {
        stdout.writeln('LAN (${net.name})  http://${ip.address}:${host.port}/');
      }
    }
  }
  final stop = Completer<void>();
  final signals = [
    ProcessSignal.sigint.watch().listen((_) {
      if (!stop.isCompleted) stop.complete();
    }),
    if (!Platform.isWindows)
      ProcessSignal.sigterm.watch().listen((_) {
        if (!stop.isCompleted) stop.complete();
      }),
  ];
  // Poll the small atomic index. Some filesystems coalesce change notifications.
  // Compare against the running snapshot so installs concurrent with startup are seen.
  String? installedStamp;
  try {
    while (!stop.isCompleted) {
      try {
        final current = await store.list();
        final stamp = current
            .map((p) => '${p.id}:${p.installationId}:${p.digest}')
            .join(',');
        if (stamp != installedStamp) {
          await host.refresh();
          installedStamp = stamp;
        }
      } catch (e) {
        stderr.writeln('Reload: $e');
      }
      await Future.any([
        stop.future,
        Future<void>.delayed(const Duration(seconds: 1)),
      ]);
    }
  } finally {
    for (final signal in signals) {
      await signal.cancel();
    }
    await host.close();
  }
}

Future<void> main(List<String> args) async {
  try {
    final parser = ArgParser()
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption(
        'data',
        defaultsTo:
            Platform.environment['LANLET_DATA'] ??
            p.join(
              Platform.environment[Platform.isWindows
                      ? 'USERPROFILE'
                      : 'HOME'] ??
                  '.',
              '.lanlet',
            ),
      );
    for (final name in [
      'pack',
      'check',
      'install',
      'list',
      'export',
      'remove',
      'version',
    ]) {
      parser.addCommand(name);
    }
    parser.addCommand('serve')
      ..addOption('port', defaultsTo: '19430')
      ..addMultiOption('share', splitCommas: true)
      ..addFlag('share-all', negatable: false)
      ..addOption('apk');
    parser.addCommand('desktop')
      ..addOption(
        'assets',
        defaultsTo: Platform.script.path.endsWith('.dart')
            ? Platform.script.resolve('../../desktop/').toFilePath()
            : p.join(File(Platform.resolvedExecutable).parent.path, 'desktop'),
      )
      ..addOption('port', defaultsTo: '19431')
      ..addOption('catalog-port', defaultsTo: '19430');
    final options = parser.parse(args);
    if (options['help'] || args.isEmpty) {
      stdout.writeln(usage);
      return;
    }
    final cmd = options.command;
    if (cmd == null)
      throw FormatException('Unknown command. See lanlet --help.');
    final store = PackStore(Directory(options['data'] as String));
    switch (cmd.name) {
      case 'version':
        stdout.writeln(
          'Lanlet CLI / Lanlet Host / Lanlet Desktop $desktopVersion',
        );
      case 'pack':
        final v = _operands(cmd, 2);
        await _pack(Directory(v[0]), File(v[1]));
      case 'check':
        final info = await checkPack(File(_operands(cmd, 1).single));
        stdout.writeln('${info.id} ${info.version}  sha256 ${info.digest}');
      case 'install':
        final pack = await store.install(File(_operands(cmd, 1).single));
        stdout.writeln(
          '${pack.id} ${pack.version}  ${pack.name}  sha256 ${pack.digest}',
        );
      case 'list':
        _operands(cmd, 0);
        for (final pack in await store.list()) {
          stdout.writeln('${pack.id}\t${pack.version}\t${pack.name}');
        }
      case 'export':
        final v = _operands(cmd, 2), installed = await store.list();
        final pack = installed.where((pack) => pack.id == v[0]).firstOrNull;
        if (pack == null) throw FormatException('Unknown pack: ${v[0]}');
        await _atomicFile(File(v[1]), (temp) async {
          await pack.archive.copy(temp.path);
        });
        stdout.writeln('${v[1]}  sha256 ${pack.digest}');
      case 'remove':
        await store.remove(_operands(cmd, 1).single);
      case 'serve':
        await _serve(store, cmd);
      case 'desktop':
        _operands(cmd, 0);
        final manager = await DesktopManager.start(
          store,
          assets: cmd['assets'] as String,
          port: int.parse(cmd['port'] as String),
          catalogPort: int.parse(cmd['catalog-port'] as String),
        );
        stdout.writeln('Lanlet Desktop ${manager.url}');
        final signals = [
          ProcessSignal.sigint.watch().listen((_) {
            if (!manager.done.isCompleted) manager.done.complete();
          }),
          if (!Platform.isWindows)
            ProcessSignal.sigterm.watch().listen((_) {
              if (!manager.done.isCompleted) manager.done.complete();
            }),
        ];
        await manager.done.future;
        for (final signal in signals) {
          await signal.cancel();
        }
        await manager.close();
    }
  } catch (e) {
    stderr.writeln('Lanlet: $e');
    exitCode = 1;
  }
}
