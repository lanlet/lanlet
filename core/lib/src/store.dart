import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

part 'zip_reader.dart';

const _maxPackageBytes = 64 * 1024 * 1024;
const _maxExpandedBytes = 200 * 1024 * 1024;
const _maxFiles = 4096;
final _validId = RegExp(r'^[a-z0-9]+(?:[.-][a-z0-9]+)*$');
final _installationRandom = Random.secure();
final _invalidPath = RegExp(r'[<>:"|?*\\\x00-\x1f\x7f]');
final _deviceName = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
  caseSensitive: false,
);

bool _portablePath(String value) =>
    value.length <= 1024 &&
    value
        .split('/')
        .every(
          (s) =>
              s.isNotEmpty &&
              s.length <= 200 &&
              !s.endsWith('.') &&
              !s.endsWith(' ') &&
              !_invalidPath.hasMatch(s) &&
              !_deviceName.hasMatch(s),
        );

/// The archive is the exact import, including when it originally had no manifest.
class InstalledPack {
  final String id, name, version, entry, digest;

  /// Changes on reinstall, while updates retain the same shared files.
  final String installationId;
  final Directory sharedFiles;
  final Directory web;
  final File archive;
  final int port;
  InstalledPack._(
    this.id,
    this.name,
    this.version,
    this.entry,
    this.digest,
    this.web,
    this.archive,
    this.port,
    this.installationId,
    this.sharedFiles,
  );
}

class PackInfo {
  final String id, name, version, entry, digest;
  PackInfo._(this.id, this.name, this.version, this.entry, this.digest);
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'entry': entry,
    'digest': digest,
  };
}

class _Contents {
  final Uint8List data;
  final List<_ZipItem> items;
  final PackInfo info;
  _Contents(this.data, this.items, this.info);
}

String _fallbackName(File source, String? supplied) {
  final fileName = supplied?.trim().isNotEmpty == true
      ? supplied!.trim()
      : p.basename(source.path);
  var name = p
      .basenameWithoutExtension(fileName)
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
      .trim();
  if (name.isEmpty) name = 'Web app';
  if (name.length > 160) name = name.substring(0, 160).trimRight();
  return name.isEmpty ? 'Web app' : name;
}

Future<_Contents> _read(File source, {String? fallbackName}) async {
  if (await source.length() > _maxPackageBytes) {
    throw FormatException('Pack exceeds 64 MiB');
  }
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in source.openRead()) {
    if (buffer.length + chunk.length > _maxPackageBytes)
      throw FormatException('Pack exceeds 64 MiB');
    buffer.add(chunk);
  }
  final bytes = buffer.takeBytes(), digest = sha256.convert(bytes).toString();
  final items = _inspectZip(bytes);
  final files = {
    for (final f in items)
      if (f.isFile) f.name: f,
  };
  // Reject case and directory aliases even on a case-sensitive build machine.
  final canonical = <String, String>{};
  final fileNames = files.keys.map((s) => s.toLowerCase()).toSet();
  for (final item in items) {
    var name = item.isFile
        ? item.name
        : item.name.substring(0, item.name.length - 1);
    while (true) {
      if (canonical.putIfAbsent(name.toLowerCase(), () => name) != name)
        throw FormatException('Inconsistent path case: $name');
      final slash = name.lastIndexOf('/');
      if (slash < 0) break;
      name = name.substring(0, slash);
      if (fileNames.contains(name.toLowerCase()))
        throw FormatException('File used as directory: $name');
    }
  }
  final manifest = files['manifest.json'];
  if (manifest == null && canonical.containsKey('manifest.json'))
    throw FormatException('Expected a file named manifest.json');
  dynamic m;
  if (manifest != null) {
    if (manifest.expanded > 65536)
      throw FormatException('Manifest exceeds 64 KiB');
    m = jsonDecode(utf8.decode(await _inflate(bytes, manifest)));
  } else {
    m = {
      'id': 'web.${digest.substring(0, 24)}',
      'name': _fallbackName(source, fallbackName),
      'version': '1.0.0',
      'entry': 'index.html',
    };
  }
  if (m is! Map ||
      m['id'] is! String ||
      m['name'] is! String ||
      m['version'] is! String ||
      m['entry'] is! String) {
    throw FormatException('Manifest requires string id, name, version, entry');
  }
  final String id = m['id'],
      name = m['name'],
      version = m['version'],
      entry = m['entry'];
  if (id.length > 96 ||
      !_validId.hasMatch(id) ||
      !_portablePath(id) ||
      name.trim().isEmpty ||
      name.length > 160 ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(name))
    throw FormatException('Invalid pack ID or name');
  if (version.length > 64 ||
      Version.parse(version).canonicalizedVersion != version)
    throw FormatException('Expected a semantic version');
  if (!files.containsKey(entry) ||
      !RegExp(r'\.html?$', caseSensitive: false).hasMatch(entry))
    throw FormatException('Missing HTML entry: $entry');
  return _Contents(bytes, items, PackInfo._(id, name, version, entry, digest));
}

/// Validates every ZIP member, even when it is not the application's entry.
Future<PackInfo> checkPack(File source, {String? fallbackName}) async {
  final c = await _read(source, fallbackName: fallbackName);
  for (final item in c.items.where((i) => i.isFile)) {
    await _inflate(c.data, item);
  }
  return c.info;
}

/// Mutations publish an immutable revision by atomically replacing one index.
/// A process lock serializes CLI writers. A queue orders calls in the UI isolate.
class PackStore {
  final Directory root;
  PackStore(this.root);
  static final _queues = <String, Future<void>>{};
  File get _index => File(p.join(root.path, 'installed.json'));
  Future<Map<String, dynamic>> _readIndex() async {
    if (!await _index.exists()) return {};
    return jsonDecode(await _index.readAsString()) as Map<String, dynamic>;
  }

  Future<void> _save(Map<String, dynamic> index) async {
    final tmp = File('${_index.path}.tmp');
    await tmp.writeAsString(jsonEncode(index), flush: true);
    await tmp.rename(_index.path);
  }

  Future<T> _mutate<T>(Future<T> Function() action) async {
    await root.create(recursive: true);
    final key = await root.resolveSymbolicLinks();
    final previous = _queues[key] ?? Future<void>.value();
    final job = previous.then((_) async {
      final lock = await File(
        p.join(key, 'store.lock'),
      ).open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        return await action();
      } finally {
        await lock.close();
      }
    });
    final tail = job.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _queues[key] = tail;
    try {
      return await job;
    } finally {
      if (identical(_queues[key], tail)) _queues.remove(key);
    }
  }

  Directory _revision(String id, String digest) =>
      Directory(p.join(root.path, 'packages', id, digest));
  InstalledPack _installed(Map r) {
    final dir = _revision(r['id'], r['digest']);
    final installationId = r['installationId'] as String? ?? 'legacy';
    return InstalledPack._(
      r['id'],
      r['name'],
      r['version'],
      r['entry'],
      r['digest'],
      Directory(p.join(dir.path, 'web')),
      File(p.join(dir.path, 'original.zip')),
      r['port'],
      installationId,
      Directory(
        p.joinAll([
          root.path,
          'uploads',
          r['id'],
          if (installationId != 'legacy') installationId,
        ]),
      ),
    );
  }

  Future<List<InstalledPack>> list() async {
    final index = await _readIndex();
    return [
      for (final r in index.values)
        if (r['digest'] != null) _installed(r),
    ];
  }

  Future<InstalledPack> install(File source, {String? fallbackName}) async {
    final c = await _read(source, fallbackName: fallbackName), info = c.info;
    return _mutate(() async {
      final index = await _readIndex(), old = index[info.id];
      if (old != null && old['digest'] != null) {
        if (old['digest'] == info.digest) return _installed(old);
        if (Version.parse(info.version) <= Version.parse(old['version'])) {
          throw FormatException(
            'Update requires a newer version than ${old['version']}',
          );
        }
      }
      final used = {for (final r in index.values) r['port'] as int};
      var port = old?['port'] as int?;
      if (port == null) {
        const first = 21000, count = 10000;
        if (used.length >= count) throw StateError('No pack ports available');
        var candidate =
            first +
            int.parse(
                  sha256
                      .convert(utf8.encode(info.id))
                      .toString()
                      .substring(0, 6),
                  radix: 16,
                ) %
                count;
        while (used.contains(candidate)) {
          candidate = first + (candidate - first + 1) % count;
        }
        port = candidate;
      }
      final target = _revision(info.id, info.digest);
      await target.parent.create(recursive: true);
      final stage = await target.parent.createTemp('stage-');
      try {
        for (final f in c.items.where((f) => f.isFile)) {
          final output = File(p.join(stage.path, 'web', f.name));
          await output.parent.create(recursive: true);
          await output.writeAsBytes(await _inflate(c.data, f));
        }
        await File(
          p.join(stage.path, 'original.zip'),
        ).writeAsBytes(c.data, flush: true);
        if (!await target.exists()) await stage.rename(target.path);
        final installationId = old?['digest'] != null
            ? old['installationId'] ?? 'legacy'
            : List.generate(
                16,
                (_) => _installationRandom
                    .nextInt(256)
                    .toRadixString(16)
                    .padLeft(2, '0'),
              ).join();
        final record = {
          ...info.toJson(),
          'port': port,
          'installationId': installationId,
        };
        index[info.id] = record;
        await _save(index);
        return _installed(record);
      } finally {
        if (await stage.exists()) await stage.delete(recursive: true);
      }
    });
  }

  /// Serializes private Host metadata with all other store mutations.
  Future<T> withHostMetadata<T>(Future<T> Function() action) => _mutate(action);

  /// Deletes the installed code and Host-managed shared files. Browser-local
  /// storage belongs to the browser and may remain at the stable pack origin.
  Future<void> remove(String id) => _mutate(() async {
    final index = await _readIndex(), record = index[id];
    if (record == null || record['digest'] == null)
      throw StateError('Pack is not installed: $id');
    index[id] = {
      'port': record['port'],
    }; // Never assign a previous app origin to a different pack.
    await _save(index);
    final dir = Directory(p.join(root.path, 'packages', id));
    if (await dir.exists()) await dir.delete(recursive: true);
    final shared = Directory(p.join(root.path, 'uploads', id));
    await _deleteSharedFiles(shared);
  });

  Future<bool> _deleteSharedFiles(Directory directory) async {
    if (!await directory.exists()) return true;
    var empty = true;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is Directory) {
        if (!await _deleteSharedFiles(entity)) empty = false;
        continue;
      }
      try {
        await entity.delete();
      } on FileSystemException catch (error) {
        if (error.osError?.errorCode == 2) continue;
        // Windows cannot unlink an open upload. Only its unpublished partial
        // may remain until the receiver closes it; completed files must go now.
        if (Platform.isWindows &&
            error.osError?.errorCode == 32 &&
            entity is File &&
            entity.path.endsWith('.part')) {
          empty = false;
        } else {
          rethrow;
        }
      }
    }
    if (empty) await directory.delete();
    return empty;
  }

  /// Called after an upload has closed its handle and removed its partials.
  /// Never recursively prune here: a legacy directory can now contain the
  /// replacement installation's files. New upload creation shares this lock.
  Future<void> pruneEmptyUploadDirectories(InstalledPack pack) =>
      _mutate(() async {
        for (final path in {
          pack.sharedFiles.path,
          p.join(root.path, 'uploads', pack.id),
        }) {
          final directory = Directory(path);
          if (await directory.exists() && await directory.list().isEmpty) {
            await directory.delete();
          }
        }
      });

  /// Serializes short shared-file publications with uninstall/reinstall. Do not
  /// hold this lock while receiving network bytes.
  Future<T> withCurrentInstallation<T>(
    InstalledPack pack,
    Future<T> Function() action,
  ) => _mutate(() async {
    final current = (await _readIndex())[pack.id];
    if (current == null ||
        current['digest'] == null ||
        (current['installationId'] ?? 'legacy') != pack.installationId) {
      throw StateError('Pack was uninstalled');
    }
    return action();
  });

  /// Call after serving has stopped: an older immutable revision can still be
  /// in use by a running Host even after an update publishes a newer revision.
  Future<void> pruneRevisions() => _mutate(() async {
    final index = await _readIndex();
    final packages = Directory(p.join(root.path, 'packages'));
    if (!await packages.exists()) return;
    await for (final app in packages.list(followLinks: false)) {
      if (app is! Directory) continue;
      final current = index[p.basename(app.path)]?['digest'];
      await for (final revision in app.list(followLinks: false)) {
        if (revision is Directory && p.basename(revision.path) != current) {
          await revision.delete(recursive: true);
        }
      }
    }
  });
}
