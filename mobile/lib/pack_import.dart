import 'dart:io';

import 'package:lanlet_core/lanlet_core.dart';
import 'package:pub_semver/pub_semver.dart';

enum PackImportAction { install, update, openExisting, keepExisting }

PackImportAction packImportAction(PackInfo info, InstalledPack? existing) {
  if (existing == null) return PackImportAction.install;
  if (existing.digest == info.digest) return PackImportAction.openExisting;
  if (Version.parse(info.version) <= Version.parse(existing.version)) {
    return PackImportAction.keepExisting;
  }
  return PackImportAction.update;
}

/// Both the Android document picker and external intents use this transaction.
/// Validation and confirmation precede all store mutations; staging is disposable.
Future<InstalledPack?> importConfirmedPack({
  required File source,
  required PackStore store,
  String? fallbackName,
  required Future<bool> Function(PackInfo info, InstalledPack? existing)
  confirm,
}) async {
  try {
    final info = await checkPack(source, fallbackName: fallbackName);
    final installed = await store.list();
    final existing = installed.where((pack) => pack.id == info.id).firstOrNull;
    final action = packImportAction(info, existing);
    if (!await confirm(info, existing)) return null;
    if (action == PackImportAction.openExisting ||
        action == PackImportAction.keepExisting) {
      return existing;
    }
    return await store.install(source, fallbackName: fallbackName);
  } finally {
    if (await source.exists()) await source.delete();
  }
}
