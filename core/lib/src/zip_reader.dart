part of 'store.dart';

// Adapted from offline-game-hub/packages/gpk/lib/gpk.dart at ac6c6afd765b3f6c20e766d411436340d157d94a.
// Copyright (c) 2026 Lanlet contributors. Licensed under the MIT License (see LICENSE).
class _ZipItem {
  final String name;
  final int start, compressed, expanded, method, crc;
  bool get isFile => !name.endsWith('/');
  _ZipItem(
    this.name,
    this.start,
    this.compressed,
    this.expanded,
    this.method,
    this.crc,
  );
}

Future<List<int>> _inflate(Uint8List data, _ZipItem f) async {
  try {
    final source = Stream<List<int>>.fromIterable([
      Uint8List.sublistView(data, f.start, f.start + f.compressed),
    ]);
    final stream = f.method == 8
        ? source.transform(ZLibDecoder(raw: true))
        : source;
    final out = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in stream) {
      length += chunk.length;
      if (length > f.expanded || length > _maxExpandedBytes)
        throw FormatException('inflated size exceeded');
      out.add(chunk);
    }
    final result = out.takeBytes();
    if (length != f.expanded || getCrc32(result) != f.crc)
      throw FormatException('ZIP size or CRC mismatch');
    return result;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw FormatException('invalid compressed data');
  }
}

List<_ZipItem> _inspectZip(Uint8List data) {
  final b = ByteData.sublistView(data);
  int u16(int p) => b.getUint16(p, Endian.little);
  int u32(int p) => b.getUint32(p, Endian.little);
  try {
    int end = -1;
    for (int i = data.length - 22; i >= 0 && i >= data.length - 65557; i--) {
      if (u32(i) == 0x06054b50 && i + 22 + u16(i + 20) == data.length) {
        end = i;
        break;
      }
    }
    if (end < 0 ||
        u16(end + 4) != 0 ||
        u16(end + 6) != 0 ||
        u16(end + 8) != u16(end + 10))
      throw FormatException('invalid ZIP directory');
    final count = u16(end + 10), size = u32(end + 12), offset = u32(end + 16);
    if (count == 0 || count > _maxFiles || offset + size != end)
      throw FormatException('ZIP directory limits');
    int pos = offset, total = 0;
    final names = <String>{};
    final ranges = <List<int>>[];
    final items = <_ZipItem>[];
    for (int i = 0; i < count; i++) {
      if (u32(pos) != 0x02014b50) throw FormatException('invalid ZIP entry');
      final made = u16(pos + 4),
          flags = u16(pos + 8),
          method = u16(pos + 10),
          compressed = u32(pos + 20),
          expanded = u32(pos + 24),
          nl = u16(pos + 28),
          el = u16(pos + 30),
          cl = u16(pos + 32),
          external = u32(pos + 38),
          local = u32(pos + 42);
      if ((flags & 1) != 0 ||
          ![0, 8].contains(method) ||
          compressed == 0xffffffff ||
          expanded == 0xffffffff ||
          local >= offset)
        throw FormatException('unsupported ZIP entry');
      final raw = data.sublist(pos + 46, pos + 46 + nl);
      final name = utf8.decode(raw);
      final clean = name.endsWith('/')
          ? name.substring(0, name.length - 1)
          : name;
      if (!_portablePath(clean) ||
          !names.add(clean.toLowerCase()) ||
          clean.split('/').first.toLowerCase() == '_lanlet')
        throw FormatException('unsafe ZIP path');
      final type = (external >> 16) & 0xf000;
      if ((made >> 8) == 3 && type != 0 && type != 0x8000 && type != 0x4000)
        throw FormatException('link or special file');
      total += expanded;
      if (total > _maxExpandedBytes ||
          (expanded > 1024 * 1024 && expanded > compressed * 100))
        throw FormatException('expansion limit');
      if (u32(local) != 0x04034b50 ||
          u16(local + 6) != flags ||
          u16(local + 8) != method)
        throw FormatException('invalid local header');
      final localNameLength = u16(local + 26), extra = u16(local + 28);
      final crc = u32(pos + 16),
          localCrc = u32(local + 14),
          localCompressed = u32(local + 18),
          localExpanded = u32(local + 22);
      if ((flags & 8) == 0
          ? (localCrc != crc ||
                localCompressed != compressed ||
                localExpanded != expanded)
          : ((localCrc != 0 && localCrc != crc) ||
                (localCompressed != 0 && localCompressed != compressed) ||
                (localExpanded != 0 && localExpanded != expanded)))
        throw FormatException('ZIP size or CRC mismatch');
      final dataEnd = local + 30 + localNameLength + extra + compressed;
      if (ranges.any((r) => local < r[1] && dataEnd > r[0]))
        throw FormatException('overlapping ZIP entries');
      ranges.add([local, dataEnd]);
      items.add(
        _ZipItem(
          name,
          local + 30 + localNameLength + extra,
          compressed,
          expanded,
          method,
          crc,
        ),
      );
      if (local + 30 + localNameLength + extra + compressed > offset ||
          utf8.decode(data.sublist(local + 30, local + 30 + localNameLength)) !=
              name)
        throw FormatException('ZIP header mismatch');
      pos += 46 + nl + el + cl;
    }
    if (pos != end) throw FormatException('invalid directory size');
    return items;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw FormatException('malformed ZIP');
  }
}
