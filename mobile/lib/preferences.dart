import 'dart:convert';
import 'dart:io';

class Preferences {
  Preferences({
    Set<String>? published,
    this.shareApk = false,
    this.recovered = false,
    this.communityUrl,
    this.language = 'system',
    this.theme = 'system',
  }) : published = published ?? {};
  final Set<String> published;
  final bool shareApk;
  final bool recovered;
  final String? communityUrl;
  final String language;
  final String theme;

  static Future<Preferences> load(File file) async {
    if (!await file.exists()) return Preferences();
    try {
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return Preferences(
        published: (json['published'] as List? ?? []).cast<String>().toSet(),
        shareApk: json['shareApk'] == true,
        communityUrl: json['communityUrl'] as String?,
        language: ['zh', 'en'].contains(json['language'])
            ? json['language'] as String
            : 'system',
        theme: ['light', 'dark'].contains(json['theme'])
            ? json['theme'] as String
            : 'system',
      );
    } catch (_) {
      return Preferences(recovered: true);
    }
  }

  Future<void> save(File file) async {
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'published': published.toList(),
        'shareApk': shareApk,
        'communityUrl': communityUrl,
        'language': language,
        'theme': theme,
      }),
      flush: true,
    );
    await temporary.rename(file.path);
  }
}
