import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'store.dart';

/// Personal presentation data, never credentials or authoritative reachability.
/// Reads and mutations share the store's process lock and always reload disk,
/// so independent UI clients cannot overwrite each other's preferences.
class PersonalDesktop {
  PersonalDesktop(this.store);
  final PackStore store;
  File get _file => File(p.join(store.root.path, 'personal-desktop.json'));

  static String key(String nodeId, String packId) {
    _node(nodeId);
    if (packId.length > 96 ||
        !RegExp(r'^[a-z0-9]+(?:[.-][a-z0-9]+)*$').hasMatch(packId)) {
      throw const FormatException('Invalid pack identity');
    }
    return '$nodeId:$packId';
  }

  static void _node(String value) {
    if (value != 'local' && !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
      throw const FormatException('Expected local scope or verified node ID');
    }
  }

  static String? _label(String? value) {
    value = value?.trim();
    if (value == null || value.isEmpty) return null;
    if (value.length > 160 || RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
      throw const FormatException(
        'Label must contain up to 160 printable characters',
      );
    }
    return value;
  }

  Future<Map<String, dynamic>> _read() async {
    if (!await _file.exists()) {
      return {
        'version': 1,
        'entries': <String, dynamic>{},
        'favorites': <dynamic>[],
        'recents': <dynamic>[],
        'packAliases': <String, dynamic>{},
        'nodeAliases': <String, dynamic>{},
      };
    }
    final value = jsonDecode(await _file.readAsString());
    // Fail closed instead of silently destroying newer or damaged user data.
    if (value is! Map<String, dynamic> ||
        value['version'] != 1 ||
        value['entries'] is! Map ||
        value['favorites'] is! List ||
        value['recents'] is! List ||
        value['packAliases'] is! Map ||
        value['nodeAliases'] is! Map) {
      throw const FormatException('Unsupported personal desktop data');
    }
    return value;
  }

  Future<Map<String, dynamic>> snapshot() => store.withHostMetadata(_read);

  Future<void> _change(void Function(Map<String, dynamic>) action) =>
      store.withHostMetadata(() async {
        final value = await _read();
        final before = jsonEncode(value);
        action(value);
        final after = jsonEncode(value);
        if (after == before) return;
        final temp = File('${_file.path}.tmp');
        await temp.writeAsString(after, flush: true);
        await temp.rename(_file.path);
      });

  Future<void> preferences({String? theme, String? language}) =>
      _change((data) {
        if (theme != null && !['system', 'light', 'dark'].contains(theme)) {
          throw const FormatException('Invalid theme');
        }
        if (language != null && !['zh', 'en'].contains(language)) {
          throw const FormatException('Invalid language');
        }
        data['preferences'] = {
          ...?(data['preferences'] as Map?),
          if (theme != null) 'theme': theme,
          if (language != null) 'language': language,
        };
      });

  Future<void> remember({
    required String nodeId,
    required String packId,
    required String name,
    String? nodeName,
    String? address,
    String? version,
  }) => rememberAll([
    {
      'nodeId': nodeId,
      'packId': packId,
      'name': name,
      if (nodeName != null) 'nodeName': nodeName,
      if (address != null) 'address': address,
      if (version != null) 'version': version,
    },
  ]);

  Future<void> rememberAll(List<Map<String, dynamic>> entries) => _change((
    data,
  ) {
    for (final entry in entries) {
      final id = key(entry['nodeId'] as String, entry['packId'] as String);
      final name = _label(entry['name'] as String?);
      if (name == null) throw const FormatException('Missing original name');
      final address = entry['address'] as String?;
      if (address != null) {
        final uri = Uri.tryParse(address);
        if (uri == null ||
            !['http', 'https'].contains(uri.scheme) ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            uri.hasQuery ||
            uri.hasFragment) {
          throw const FormatException('Invalid node address');
        }
      }
      final previous = (data['entries'] as Map)[id] as Map?;
      (data['entries'] as Map)[id] = {
        ...?previous,
        'key': id,
        'nodeId': entry['nodeId'],
        'packId': entry['packId'],
        'name': name,
        if (entry['nodeName'] != null)
          'nodeName': _label(entry['nodeName'] as String),
        if (address != null) 'address': address,
        if (entry['version'] != null)
          'version': _label(entry['version'] as String),
      };
    }
  });

  void _known(Map data, String id) {
    if (!(data['entries'] as Map).containsKey(id)) {
      throw const FormatException('Unknown personal desktop entry');
    }
  }

  Future<void> pin(String id, bool value) => _change((data) {
    _known(data, id);
    final favorites = data['favorites'] as List;
    if (value && !favorites.contains(id)) favorites.add(id);
    if (!value) favorites.remove(id);
  });

  Future<void> promote(String id) => _change((data) {
    _known(data, id);
    (data['favorites'] as List)
      ..remove(id)
      ..insert(0, id);
  });

  Future<void> reorder(List<String> keys) => _change((data) {
    final favorites = data['favorites'] as List;
    if (keys.length != keys.toSet().length ||
        keys.length != favorites.length ||
        !keys.toSet().containsAll(favorites)) {
      throw const FormatException(
        'Reorder must contain every favorite exactly once',
      );
    }
    data['favorites'] = [...keys];
  });

  /// Call only after native/browser navigation has actually been initiated.
  Future<void> launched(String id) => _change((data) {
    _known(data, id);
    final recents = data['recents'] as List;
    recents.removeWhere((entry) => (entry as Map)['key'] == id);
    recents.insert(0, {
      'key': id,
      'launchedAt': DateTime.now().toUtc().toIso8601String(),
    });
    if (recents.length > 100) recents.removeRange(100, recents.length);
  });

  Future<void> removeRecent(String id) => _change((data) {
    (data['recents'] as List).removeWhere(
      (entry) => (entry as Map)['key'] == id,
    );
  });

  Future<void> aliasPack(String id, String? alias) => _change((data) {
    _known(data, id);
    final value = _label(alias);
    final aliases = data['packAliases'] as Map;
    if (value == null) {
      aliases.remove(id);
    } else {
      aliases[id] = value;
    }
  });

  Future<void> aliasNode(String nodeId, String? alias) => _change((data) {
    _node(nodeId);
    final value = _label(alias);
    final aliases = data['nodeAliases'] as Map;
    if (value == null) {
      aliases.remove(nodeId);
    } else {
      aliases[nodeId] = value;
    }
  });
}
