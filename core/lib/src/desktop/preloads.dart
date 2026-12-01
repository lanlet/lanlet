import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import '../store.dart';

File _ledger(PackStore store) =>
    File(p.join(store.root.path, 'desktop-preloads-v1.json'));

Future<void> _save(File ledger, Map state) async {
  await ledger.parent.create(recursive: true);
  final temporary = File('${ledger.path}.tmp');
  await temporary.writeAsString(jsonEncode(state), flush: true);
  await temporary.rename(ledger.path);
}

/// Updates defaults without reinstalling removals or downgrading user imports.
/// An unclaimed first launch survives a service restart before a browser opens.
Future<String?> applyDesktopPreloads(
  PackStore store,
  String assets, {
  bool allowFirstLaunch = true,
}) async {
  final manifest = File(p.join(assets, 'packs', 'preloads.json'));
  if (!await manifest.exists()) return null;
  final configuration = jsonDecode(await manifest.readAsString()) as Map;
  if (configuration['schema'] != 1) {
    throw FormatException('Unknown preload schema');
  }
  final ledger = _ledger(store);
  final exists = await ledger.exists();
  final entries = (configuration['packs'] as List).cast<Map>();
  final firstLaunch = configuration['firstLaunch'] as String?;
  if (firstLaunch != null && !entries.any((e) => e['id'] == firstLaunch)) {
    throw FormatException('First launch must name a bundled pack');
  }
  final installed = {for (final pack in await store.list()) pack.id: pack};
  final state = exists
      ? jsonDecode(await ledger.readAsString()) as Map
      : {
          'schema': 1,
          'seen': <String, dynamic>{},
          if (allowFirstLaunch && installed.isEmpty && firstLaunch != null)
            'pendingLaunch': firstLaunch,
        };
  if (state['schema'] != 1) throw FormatException('Unknown preload ledger');
  final seen = state['seen'] as Map;
  if (state['pendingLaunch'] != firstLaunch) state.remove('pendingLaunch');
  await _save(ledger, state);

  for (final entry in entries) {
    final id = entry['id'] as String;
    final old = installed[id];
    if (old == null && seen.containsKey(id)) continue;
    if (old == null ||
        Version.parse(entry['version'] as String) >
            Version.parse(old.version)) {
      final archive = File(
        p.join(assets, 'packs', p.basename(entry['asset'] as String)),
      );
      final name = entry['fallbackName'] as String?;
      final info = await checkPack(archive, fallbackName: name);
      if (info.id != id ||
          info.version != entry['version'] ||
          info.digest != entry['digest']) {
        throw FormatException('Preload does not match manifest: $id');
      }
      installed[id] = await store.install(archive, fallbackName: name);
    }
    if (seen[id] != true) {
      seen[id] = true;
      await _save(ledger, state);
    }
  }
  final pending = state['pendingLaunch'] as String?;
  if (pending != null && !installed.containsKey(pending)) {
    await setDesktopFirstLaunch(store, null);
    return null;
  }
  return pending;
}

Future<void> setDesktopFirstLaunch(PackStore store, String? id) async {
  final ledger = _ledger(store);
  final state = jsonDecode(await ledger.readAsString()) as Map;
  if (id == null) {
    state.remove('pendingLaunch');
  } else {
    state['pendingLaunch'] = id;
  }
  await _save(ledger, state);
}

/// Validates an edition's complete preload set and selects its explicit entry.
///
/// Unlike startup preloads this may reinstall a user-removed selected pack: the
/// caller is handling a fresh, authenticated OS activation of that edition.
/// An already installed newer version always wins, and equal-version conflicts
/// are rejected instead of replacing the user's original package.
Future<InstalledPack?> applyDesktopEdition(
  PackStore store,
  String assets,
) async {
  if (!p.isAbsolute(assets)) {
    throw FormatException('Edition assets path must be absolute');
  }
  final packs = Directory(p.join(assets, 'packs'));
  final manifest = File(p.join(packs.path, 'preloads.json'));
  if (!await manifest.exists()) {
    throw FormatException('Edition preload manifest does not exist');
  }
  final configuration = jsonDecode(await manifest.readAsString());
  if (configuration is! Map || configuration['schema'] != 1) {
    throw FormatException('Unknown edition preload schema');
  }
  final rawEntries = configuration['packs'];
  if (rawEntries is! List) {
    throw FormatException('Edition preload manifest requires packs');
  }
  final firstLaunch = configuration['firstLaunch'];
  if (firstLaunch != null && firstLaunch is! String) {
    throw FormatException('Edition first launch must be a pack ID');
  }

  final packRoot = await packs.resolveSymbolicLinks();
  final validated = <String, ({PackInfo info, File archive, String? name})>{};
  final assetsSeen = <String>{};
  for (final raw in rawEntries) {
    if (raw is! Map ||
        raw['id'] is! String ||
        raw['version'] is! String ||
        raw['digest'] is! String ||
        raw['asset'] is! String ||
        (raw['fallbackName'] != null && raw['fallbackName'] is! String)) {
      throw FormatException('Invalid edition preload entry');
    }
    final id = raw['id'] as String;
    final asset = raw['asset'] as String;
    final parts = p.posix.split(asset);
    final knownLayout =
        (parts.length == 2 && parts.first == 'packs') ||
        (parts.length == 3 && parts[0] == 'assets' && parts[1] == 'packs');
    final assetName = parts.last;
    if (!knownLayout ||
        assetName != p.posix.basename(assetName) ||
        !assetsSeen.add(assetName) ||
        validated.containsKey(id)) {
      throw FormatException('Invalid or duplicate edition preload: $id');
    }
    final archive = File(p.join(assets, 'packs', assetName));
    if (!await archive.exists()) {
      throw FormatException('Edition preload asset does not exist: $id');
    }
    final resolved = await archive.resolveSymbolicLinks();
    if (!p.isWithin(packRoot, resolved)) {
      throw FormatException('Edition preload leaves its assets directory: $id');
    }
    final name = raw['fallbackName'] as String?;
    final info = await checkPack(archive, fallbackName: name);
    if (info.id != id ||
        info.version != raw['version'] ||
        info.digest != raw['digest']) {
      throw FormatException('Edition preload does not match manifest: $id');
    }
    validated[id] = (info: info, archive: archive, name: name);
  }
  if (firstLaunch != null && !validated.containsKey(firstLaunch)) {
    throw FormatException('Edition first launch is not a bundled pack');
  }

  final ledger = _ledger(store);
  final state = await ledger.exists()
      ? jsonDecode(await ledger.readAsString()) as Map
      : <String, dynamic>{'schema': 1, 'seen': <String, dynamic>{}};
  if (state['schema'] != 1 || state['seen'] is! Map) {
    throw FormatException('Unknown preload ledger');
  }
  final seen = state['seen'] as Map;
  final installed = {for (final pack in await store.list()) pack.id: pack};
  final installs = <({String id, File archive, String? name})>[];

  // Preflight the whole edition before the first store or ledger write. In
  // particular, a later equal-version conflict must not leave earlier packs
  // installed. Store.install performs the same check again under its lock.
  for (final entry in validated.entries) {
    final id = entry.key;
    final supplied = entry.value;
    final current = installed[id];
    if (current == null) {
      // A seen-but-absent pack was explicitly removed. Only the edition's
      // requested target may be restored by an explicit activation.
      if (seen.containsKey(id) && id != firstLaunch) continue;
      installs.add((id: id, archive: supplied.archive, name: supplied.name));
      continue;
    }
    if (current.digest == supplied.info.digest) continue;
    final suppliedVersion = Version.parse(supplied.info.version);
    final currentVersion = Version.parse(current.version);
    if (suppliedVersion < currentVersion) continue;
    if (suppliedVersion == currentVersion) {
      throw FormatException(
        'Edition package conflicts with installed $id ${current.version}',
      );
    }
    installs.add((id: id, archive: supplied.archive, name: supplied.name));
  }

  for (final install in installs) {
    installed[install.id] = await store.install(
      install.archive,
      fallbackName: install.name,
    );
  }
  for (final id in validated.keys) {
    if (installed.containsKey(id)) seen[id] = true;
  }
  await _save(ledger, state);
  return firstLaunch == null ? null : installed[firstLaunch];
}
