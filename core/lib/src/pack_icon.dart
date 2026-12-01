import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as raster;
import 'package:path/path.dart' as p;

import 'store.dart';

/// A validated, metadata-free PNG thumbnail. Never a URL or executable asset.
class PackIcon {
  PackIcon(this.bytes, this.width, this.height)
    : digest = sha256.convert(bytes).toString();
  final Uint8List bytes;
  final int width, height;
  final String digest;
}

/// Installed versions are immutable; a new digest gets a new thumbnail.
/// A small cache avoids decoding artwork on each UI refresh.
class PackIconResolver {
  final _cache = <String, Future<PackIcon?>>{};
  Future<PackIcon?> resolve(InstalledPack pack) {
    final key = '${pack.web.absolute.path}:${pack.digest}';
    if (!_cache.containsKey(key)) {
      if (_cache.length >= 64) _cache.remove(_cache.keys.first);
      _cache[key] = readPackIcon(pack);
    }
    return _cache[key]!;
  }
}

const maxPackIconBytes = 1024 * 1024;
const maxPackIconDimension = 1024;

Future<Uint8List?> _containedBytes(
  Directory root,
  String name,
  int limit,
) async {
  if (name.length > 1024 ||
      name.contains(RegExp(r'[\\:\x00-\x1f\x7f]')) ||
      name.startsWith('/') ||
      name.split('/').any((s) => s.isEmpty || s == '.' || s == '..'))
    return null;
  final rootPath = await root.resolveSymbolicLinks();
  final path = await File(p.join(rootPath, name)).resolveSymbolicLinks();
  if (!p.isWithin(rootPath, path)) return null;
  final file = File(path);
  if (await file.length() > limit) return null;
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in file.openRead(0, limit + 1)) {
    bytes.add(chunk);
    if (bytes.length > limit) return null;
  }
  return bytes.takeBytes();
}

/// Only a manifest-declared, contained PNG/JPEG/WebP is eligible. Validation and
/// rasterization run off the UI isolate; bad artwork simply uses the fallback.
Future<PackIcon?> readPackIcon(InstalledPack pack) async {
  try {
    final manifest = await _containedBytes(pack.web, 'manifest.json', 65536);
    if (manifest == null) return null;
    final value = jsonDecode(utf8.decode(manifest));
    if (value is! Map || value['icon'] is! String) return null;
    final name = value['icon'] as String;
    final extension = p.extension(name).toLowerCase();
    if (!['.png', '.jpg', '.jpeg', '.webp'].contains(extension)) return null;
    final bytes = await _containedBytes(pack.web, name, maxPackIconBytes);
    if (bytes == null || bytes.isEmpty) return null;
    return await Isolate.run(() => _decodeIcon(bytes, extension));
  } on Exception {
    return null;
  }
}

bool _bounded(int width, int height) =>
    width > 0 &&
    height > 0 &&
    width <= maxPackIconDimension &&
    height <= maxPackIconDimension;

// Strip PNG metadata before decoding (including compressed text/ICC chunks).
// Bound the actual IDAT expansion too; small declared dimensions alone do not
// bound a malicious deflate stream. Animated PNG is deliberately unsupported.
Future<Uint8List?> _boundedPng(Uint8List bytes) async {
  const signature = [137, 80, 78, 71, 13, 10, 26, 10];
  if (bytes.length < 33 ||
      !List.generate(8, (i) => bytes[i] == signature[i]).every((b) => b))
    return null;
  final data = ByteData.sublistView(bytes);
  final width = data.getUint32(16), height = data.getUint32(20);
  if (!_bounded(width, height) ||
      ascii.decode(bytes.sublist(12, 16)) != 'IHDR' ||
      data.getUint32(8) != 13)
    return null;
  final clean = BytesBuilder(copy: false)..add(signature);
  final compressed = BytesBuilder(copy: false);
  var offset = 8, headers = 0, ended = false;
  while (offset + 12 <= bytes.length) {
    final length = data.getUint32(offset);
    if (length > bytes.length - offset - 12) return null;
    final type = ascii.decode(bytes.sublist(offset + 4, offset + 8));
    if (type == 'acTL' || type == 'fcTL' || type == 'fdAT') return null;
    if (type == 'IHDR' && ++headers != 1) return null;
    if (['IHDR', 'PLTE', 'tRNS', 'IDAT', 'IEND'].contains(type)) {
      clean.add(Uint8List.sublistView(bytes, offset, offset + length + 12));
    } else if (type.codeUnitAt(0) < 97) {
      return null; // Unknown critical chunks cannot be safely interpreted.
    }
    if (type == 'IDAT')
      compressed.add(
        Uint8List.sublistView(bytes, offset + 8, offset + length + 8),
      );
    offset += length + 12;
    if (type == 'IEND') {
      ended = true;
      break;
    }
  }
  if (!ended || compressed.length == 0) return null;
  final sink = _IconInflateLimit((width * 8 + 8) * height);
  final inflater = ZLibDecoder().startChunkedConversion(sink);
  final input = compressed.takeBytes();
  for (var at = 0; at < input.length; at += 4096) {
    final end = at + 4096 < input.length ? at + 4096 : input.length;
    inflater.add(Uint8List.sublistView(input, at, end));
  }
  inflater.close();
  return clean.takeBytes();
}

class _IconInflateLimit implements Sink<List<int>> {
  _IconInflateLimit(this.limit);
  final int limit;
  int count = 0;
  @override
  void add(List<int> bytes) {
    count += bytes.length;
    if (count > limit)
      throw const FormatException('Icon pixel data exceeds its dimensions');
  }

  @override
  void close() {}
}

Future<PackIcon?> _decodeIcon(Uint8List input, String extension) async {
  try {
    final bytes = extension == '.png' ? await _boundedPng(input) : input;
    if (bytes == null) return null;
    final raster.Decoder decoder = switch (extension) {
      '.png' => raster.PngDecoder(),
      '.webp' => raster.WebPDecoder(),
      _ => raster.JpegDecoder(),
    };
    final info = decoder.startDecode(bytes);
    if (info == null ||
        !_bounded(info.width, info.height) ||
        info.numFrames > 1)
      return null;
    if (info is raster.WebPInfo && info.hasAnimation) return null;
    final decoded = decoder.decodeFrame(0);
    if (decoded == null || !_bounded(decoded.width, decoded.height))
      return null;
    final largest = decoded.width > decoded.height
        ? decoded.width
        : decoded.height;
    final scale = largest > 256 ? 256 / largest : 1.0;
    final width = (decoded.width * scale).round().clamp(1, 256);
    final height = (decoded.height * scale).round().clamp(1, 256);
    final thumbnail = raster.copyResize(
      decoded,
      width: width,
      height: height,
      interpolation: raster.Interpolation.average,
    );
    final clean = raster.Image(width: width, height: height, numChannels: 4);
    raster.compositeImage(clean, thumbnail);
    return PackIcon(raster.encodePng(clean), width, height);
  } catch (_) {
    return null;
  }
}
