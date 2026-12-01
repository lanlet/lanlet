// Stage a clean distribution from the same declared public files and packs as
// the portable builder. Uses only the Dart SDK and the just-built native CLI.
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final [platform, root, bundle] = args;
  final assets = jsonDecode(
    await File('$root/desktop/release-assets.json').readAsString(),
  ) as Map;
  final cli = platform == 'windows' ? '$bundle/lanlet.exe' : '$bundle/lanlet';
  Future<String> run(List<String> args) async {
    final result = await Process.run(cli, args);
    if (result.exitCode != 0) throw StateError(result.stderr as String);
    return (result.stdout as String).trim();
  }

  final version = assets['version'] as String;
  if (!(await run(['version'])).endsWith(' $version')) {
    throw StateError('Expected Lanlet runtime $version');
  }
  final public = {...assets['common'] as Map, ...?assets[platform] as Map?};
  for (final entry in public.entries) {
    final target = File('$bundle/${entry.key}');
    await target.parent.create(recursive: true);
    await File('$root/${entry.value}').copy(target.path);
  }
  final folder = Directory('$bundle/desktop/packs');
  await folder.create();
  final source = File('$root/mobile/assets/packs/preloads.json');
  final bytes = await source.readAsBytes();
  final config = jsonDecode(utf8.decode(bytes)) as Map;
  if (config['schema'] != 1 || config['firstLaunch'] != null) {
    throw FormatException('Expected the standard desktop preload manifest');
  }
  final ids = <String>{};
  final paths = <String>{};
  for (final entry in config['packs'] as List) {
    final asset = entry['asset'] as String;
    final id = entry['id'] as String;
    if (!RegExp(r'^assets/packs/[A-Za-z0-9_-]+\.zip$').hasMatch(asset) ||
        !ids.add(id) ||
        !paths.add(asset.toLowerCase())) {
      throw FormatException('Invalid or duplicate preload: $asset');
    }
    final target = await File('$root/mobile/$asset')
        .copy('${folder.path}/${asset.split('/').last}');
    final actual = (await run(['check', target.path])).split(RegExp(r'\s+'));
    if (actual.length != 4 ||
        actual[0] != id ||
        actual[1] != entry['version'] ||
        actual[2] != 'sha256' ||
        actual[3] != entry['digest']) {
      throw FormatException('Preload does not match declaration: $asset');
    }
  }
  await File('${folder.path}/preloads.json').writeAsBytes(bytes);
  await File('$bundle/desktop/distribution.json').writeAsString(
    '${jsonEncode({'product': 'Lanlet', 'version': version, 'platform': platform, 'architecture': 'x64'})}\n',
  );
}
