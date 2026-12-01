import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart' show getCrc32;
import 'package:image/image.dart' as image;
import 'package:lanlet_core/lanlet_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late InstalledPack pack;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lanlet-artwork-');
    pack = await PackStore(
      directory,
    ).install(File('test/fixtures/manifest-icon.lanlet'));
  });
  tearDown(() => directory.delete(recursive: true));
  Future<void> declare(String path) async {
    final file = File('${pack.web.path}/manifest.json');
    final value = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    value['icon'] = path;
    await file.writeAsString(jsonEncode(value));
  }

  test('declared PNG JPEG and WebP become bounded PNG thumbnails', () async {
    for (final extension in ['png', 'jpg', 'webp']) {
      final bytes = await File(
        'test/fixtures/icons/custom.$extension',
      ).readAsBytes();
      await File('${pack.web.path}/custom.$extension').writeAsBytes(bytes);
      await declare('custom.$extension');
      final icon = await readPackIcon(pack);
      expect(icon, isNotNull, reason: extension);
      expect(icon!.width, 32);
      expect(icon.height, 32);
      expect(icon.bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      expect(image.decodePng(icon.bytes)!.getPixel(15, 15).r, greaterThan(230));
    }
  });
  test(
    'absolute, traversal, remote and executable artwork is ignored',
    () async {
      for (final path in [
        '../secret.png',
        '/tmp/icon.png',
        'https://example.com/icon.png',
        r'assets\custom.png',
        'icon.svg',
        'assets/./custom.png',
      ]) {
        await declare(path);
        expect(await readPackIcon(pack), isNull, reason: path);
      }
      final outside = await File('${directory.path}/outside.png').writeAsBytes(
        await File('test/fixtures/icons/custom.png').readAsBytes(),
      );
      await Link('${pack.web.path}/escape.png').create(outside.path);
      await declare('escape.png');
      expect(await readPackIcon(pack), isNull);
    },
  );
  test(
    'corrupt, oversized encoded or decoded images never reach the UI',
    () async {
      await declare('bad.png');
      final file = File('${pack.web.path}/bad.png');
      await file.writeAsString('<svg onload="alert(1)"></svg>');
      expect(await readPackIcon(pack), isNull);
      await file.writeAsBytes(Uint8List(maxPackIconBytes + 1));
      expect(await readPackIcon(pack), isNull);
      await file.writeAsBytes(
        image.encodePng(
          image.Image(width: maxPackIconDimension + 1, height: 1),
        ),
      );
      expect(await readPackIcon(pack), isNull);
      final small = image.encodePng(image.Image(width: 1, height: 1));
      List<int> chunk(String type, List<int> body) {
        final data = [...ascii.encode(type), ...body];
        final length = ByteData(4)..setUint32(0, body.length);
        final crc = ByteData(4)..setUint32(0, getCrc32(data));
        return [
          ...length.buffer.asUint8List(),
          ...data,
          ...crc.buffer.asUint8List(),
        ];
      }

      final bomb = [
        ...small.take(33),
        ...chunk('IDAT', ZLibEncoder().convert(List.filled(100000, 0))),
        ...chunk('IEND', []),
      ];
      await file.writeAsBytes(bomb);
      expect(
        await readPackIcon(pack),
        isNull,
        reason: 'inflation exceeds declared pixels',
      );
    },
  );
  test(
    'normal large icons are reduced and immutable version cache is reused',
    () async {
      await declare('large.png');
      await File(
        '${pack.web.path}/large.png',
      ).writeAsBytes(image.encodePng(image.Image(width: 512, height: 256)));
      final resolver = PackIconResolver();
      final first = resolver.resolve(pack);
      expect(identical(first, resolver.resolve(pack)), isTrue);
      final icon = await first;
      expect(icon!.width, 256);
      expect(icon.height, 128);
    },
  );
}
