import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:pub_semver/pub_semver.dart';

/// Preloads use the same validated installer and stable origins as user imports.
/// The ledger remembers removals across bundle changes and APK upgrades.
class Preloads {
  Preloads(this.store, this.directory);
  final PackStore store;
  final Directory directory;
  File get _state => File('${directory.path}/preloads-v1.json');
  static const legacyIds = {'file-album', 'gomoku', 'live-im', 'snake-solo'};

  Future<String?> apply({
    AssetBundle? bundle,
    Map<String, dynamic>? configuration,
    Future<Uint8List> Function(String)? readAsset,
  }) async {
    final assets = bundle ?? rootBundle;
    final config =
        configuration ??
        jsonDecode(await assets.loadString('assets/packs/preloads.json'))
            as Map<String, dynamic>;
    if (config['schema'] != 1) {
      throw const FormatException('Unknown preload schema');
    }
    final entries = (config['packs'] as List).cast<Map<String, dynamic>>();
    final installed = {for (final p in await store.list()) p.id: p};
    final exists = await _state.exists();
    final legacy = await File('${directory.path}/bundled-v1').exists();
    final fresh = !exists && !legacy && installed.isEmpty;
    final state = exists
        ? jsonDecode(await _state.readAsString()) as Map<String, dynamic>
        : <String, dynamic>{'schema': 1, 'seen': <String, dynamic>{}};
    if (state['schema'] != 1) {
      throw const FormatException('Unknown preload state');
    }
    final seen = Map<String, dynamic>.from(state['seen'] as Map);
    if (legacy) {
      for (final id in legacyIds) {
        seen.putIfAbsent(id, () => true);
      }
    }
    // Record initialization before processing so interruption never replays launch.
    Future<void> save() async {
      await directory.create(recursive: true);
      final temporary = File('${_state.path}.tmp');
      await temporary.writeAsString(
        jsonEncode({'schema': 1, 'seen': seen}),
        flush: true,
      );
      await temporary.rename(_state.path);
    }

    await save();
    for (final entry in entries) {
      final id = entry['id'] as String;
      final old = installed[id];
      // An absent, previously processed ID was removed by the user.
      if (old == null && seen.containsKey(id)) continue;
      if (old == null ||
          Version.parse(entry['version'] as String) >
              Version.parse(old.version)) {
        final path = entry['asset'] as String;
        final bytes = readAsset != null
            ? await readAsset(path)
            : await (() async {
                final data = await assets.load(path);
                return data.buffer.asUint8List(
                  data.offsetInBytes,
                  data.lengthInBytes,
                );
              })();
        final temporary = File('${directory.path}/preload-import.zip');
        await temporary.writeAsBytes(bytes, flush: true);
        try {
          final info = await checkPack(
            temporary,
            fallbackName: entry['fallbackName'] as String?,
          );
          if (info.id != id ||
              info.version != entry['version'] ||
              info.digest != entry['digest']) {
            throw FormatException(
              'Preload does not match its build manifest: $id',
            );
          }
          installed[id] = await store.install(
            temporary,
            fallbackName: entry['fallbackName'] as String?,
          );
        } finally {
          await temporary.delete();
        }
      }
      seen[id] = true;
      await save();
    }
    final launch = config['firstLaunch'] as String?;
    return fresh && launch != null && installed.containsKey(launch)
        ? launch
        : null;
  }
}
