import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'font_fallback.dart' show CjkScript;

/// Font collections (TTC) hold one face per region, e.g. Android's
/// NotoSansCJK-Regular.ttc: "Noto Sans CJK JP", "... KR", "... SC", "... TC".
/// The faces share their glyph outlines, but each maps the same Unicode
/// ideograph to its own region's shape (直, 骨, 角 differ between them).
///
/// pdfrx registers a collection by its first face only, so a substitute taken
/// from the file as it is always draws Japanese shapes. These helpers find the
/// face for a script and write it out once as a standalone OpenType file.

/// Family names (name ID 1, English where present) of every face in the
/// collection [file], or null if it is not a collection.
List<String>? readCollectionFamilies(RandomAccessFile file) {
  file.setPositionSync(0);
  final header = file.readSync(12);
  if (header.length < 12 || _u32(header, 0) != _ttcf) return null;
  final count = _u32(header, 8);
  if (count < 1 || count > 64) return null;
  final offsets = file.readSync(4 * count);
  if (offsets.length < 4 * count) return null;
  return [
    for (var i = 0; i < count; i++) _familyAt(file, _u32(offsets, 4 * i)) ?? '',
  ];
}

/// The face in [families] for [script], preferring proportional faces over
/// "Mono" ones; null when the collection has no face for that region.
int? pickCollectionFace(List<String> families, CjkScript script) {
  final tags = switch (script) {
    CjkScript.japanese => ['JP'],
    CjkScript.korean => ['KR'],
    CjkScript.simplifiedChinese => ['SC'],
    CjkScript.traditionalChinese => ['TC', 'HK'],
  };
  for (final tag in tags) {
    int? mono;
    for (var i = 0; i < families.length; i++) {
      final words = families[i].split(RegExp(r'\s+'));
      if (!words.contains(tag)) continue;
      if (words.contains('Mono')) {
        mono ??= i;
      } else {
        return i;
      }
    }
    if (mono != null) return mono;
  }
  return null;
}

/// Face [index] of the collection [data] as a standalone sfnt file. Tables are
/// copied unchanged (with their checksums), in the face's own order.
Uint8List extractCollectionFace(Uint8List data, int index) {
  if (data.length < 12 || _u32(data, 0) != _ttcf) {
    throw const FormatException('not a font collection');
  }
  final faces = _u32(data, 8);
  if (index < 0 || index >= faces || 16 + 4 * index > data.length) {
    throw RangeError.range(index, 0, faces - 1, 'face');
  }
  final dir = _u32(data, 12 + 4 * index);
  if (dir + 12 > data.length) {
    throw const FormatException('face outside the collection');
  }
  final count = _u16(data, dir + 4);
  if (dir + 12 + 16 * count > data.length) {
    throw const FormatException('table directory outside the collection');
  }
  final records = <({int tag, int checksum, int offset, int length})>[];
  for (var i = 0; i < count; i++) {
    final at = dir + 12 + 16 * i;
    final record = (
      tag: _u32(data, at),
      checksum: _u32(data, at + 4),
      offset: _u32(data, at + 8),
      length: _u32(data, at + 12),
    );
    if (record.offset + record.length > data.length) {
      throw const FormatException('table outside the collection');
    }
    records.add(record);
  }
  var size = 12 + 16 * count;
  for (final r in records) {
    size += (r.length + 3) & ~3;
  }
  final out = Uint8List(size);
  final view = ByteData.sublistView(out);
  // sfnt version, numTables, searchRange, entrySelector, rangeShift.
  out.setRange(0, 12, data, dir);
  var offset = 12 + 16 * count;
  for (var i = 0; i < count; i++) {
    final r = records[i];
    final at = 12 + 16 * i;
    view
      ..setUint32(at, r.tag)
      ..setUint32(at + 4, r.checksum)
      ..setUint32(at + 8, offset)
      ..setUint32(at + 12, r.length);
    out.setRange(offset, offset + r.length, data, r.offset);
    offset += (r.length + 3) & ~3;
  }
  return out;
}

/// The file to register for [script] from the system font [path].
///
/// Returns [path] itself unless it is a collection whose first face is for
/// another region; then the region's face is written once to
/// `[cacheDir]/cjk-faces/` (keyed by the system file's size and date, so an OS
/// update makes a new one and the old one is removed) and that file is
/// returned. Run it off the UI isolate: the first extraction reads the whole
/// collection.
String regionalFontFile(String path, CjkScript script, String cacheDir) {
  final source = File(path);
  final List<String>? families;
  final raf = source.openSync();
  try {
    families = readCollectionFamilies(raf);
  } finally {
    raf.closeSync();
  }
  if (families == null) return path;
  final index = pickCollectionFace(families, script);
  if (index == null || index == 0) return path;
  final expected = _faceSize(source, index);
  final stat = source.statSync();
  final base = source.uri.pathSegments.last.replaceAll(RegExp(r'\.ttc$'), '');
  final family = families[index].replaceAll(RegExp('[^A-Za-z0-9]+'), '');
  final prefix = '$base-$family-v$_extractorVersion-';
  final dir = Directory('$cacheDir/cjk-faces')..createSync(recursive: true);
  final name =
      '$prefix${stat.size}-${stat.modified.millisecondsSinceEpoch}.otf';
  final target = File('${dir.path}/$name');
  final stem = '$base-$family-';
  for (final old in dir.listSync().whereType<File>()) {
    final oldName = old.uri.pathSegments.last;
    // Older system files or extractor versions; never another writer's .tmp.
    if (oldName.startsWith(stem) &&
        oldName.endsWith('.otf') &&
        oldName != name) {
      try {
        old.deleteSync();
      } on FileSystemException {
        // Already gone.
      }
    }
  }
  if (target.existsSync() && target.lengthSync() == expected) {
    return target.path;
  }
  final face = extractCollectionFace(source.readAsBytesSync(), index);
  // A name of its own, so concurrent writers never share or truncate a file.
  final temporary = File(
    '${target.path}.$pid-${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  try {
    temporary.writeAsBytesSync(face, flush: true);
    temporary.renameSync(target.path);
  } finally {
    if (temporary.existsSync()) temporary.deleteSync();
  }
  return target.path;
}

/// Bumped when [extractCollectionFace] changes, so old cache files are redone.
const _extractorVersion = 1;

/// Byte size [extractCollectionFace] gives for face [index] of [file].
int _faceSize(File file, int index) {
  final raf = file.openSync();
  try {
    raf.setPositionSync(12 + 4 * index);
    final dir = _u32(raf.readSync(4), 0);
    raf.setPositionSync(dir + 4);
    final count = _u16(raf.readSync(2), 0);
    raf.setPositionSync(dir + 12);
    final records = raf.readSync(16 * count);
    if (records.length < 16 * count) {
      throw const FormatException('table directory outside the collection');
    }
    var size = 12 + 16 * count;
    for (var i = 0; i < count; i++) {
      size += (_u32(records, 16 * i + 12) + 3) & ~3;
    }
    return size;
  } finally {
    raf.closeSync();
  }
}

const _ttcf = 0x74746366; // 'ttcf'
const _name = 0x6E616D65; // 'name'

String? _familyAt(RandomAccessFile file, int dir) {
  file.setPositionSync(dir);
  final head = file.readSync(12);
  if (head.length < 12) return null;
  final count = _u16(head, 4);
  final records = file.readSync(16 * count);
  if (records.length < 16 * count) return null;
  for (var i = 0; i < count; i++) {
    if (_u32(records, 16 * i) != _name) continue;
    final offset = _u32(records, 16 * i + 8);
    final length = _u32(records, 16 * i + 12);
    if (length > 1 << 20) return null;
    file.setPositionSync(offset);
    return _family(file.readSync(length));
  }
  return null;
}

/// Name ID 1 from a 'name' table: Windows English first, then any Unicode one.
String? _family(Uint8List table) {
  if (table.length < 6) return null;
  final count = _u16(table, 2);
  final strings = _u16(table, 4);
  String? fallback;
  for (var i = 0; i < count; i++) {
    final at = 6 + 12 * i;
    if (at + 12 > table.length) break;
    final platform = _u16(table, at);
    final encoding = _u16(table, at + 2);
    final language = _u16(table, at + 4);
    // UTF-16BE only: Unicode platform, or Windows Unicode BMP / full.
    final utf16 =
        platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10));
    if (_u16(table, at + 6) != 1 || !utf16) continue;
    final length = _u16(table, at + 8);
    final start = strings + _u16(table, at + 10);
    if (start + length > table.length) continue;
    final units = <int>[
      for (var k = start; k + 1 < start + length; k += 2) _u16(table, k),
    ];
    final value = String.fromCharCodes(units);
    if (platform == 3 && language == 0x409) return value;
    fallback ??= value;
  }
  return fallback ?? _asciiFamily(table, count, strings);
}

String? _asciiFamily(Uint8List table, int count, int strings) {
  for (var i = 0; i < count; i++) {
    final at = 6 + 12 * i;
    if (at + 12 > table.length) break;
    // Macintosh, Roman encoding, English.
    if (_u16(table, at) != 1 ||
        _u16(table, at + 2) != 0 ||
        _u16(table, at + 4) != 0 ||
        _u16(table, at + 6) != 1) {
      continue;
    }
    final start = strings + _u16(table, at + 10);
    final end = start + _u16(table, at + 8);
    if (end > table.length) continue;
    return latin1.decode(table.sublist(start, end));
  }
  return null;
}

int _u16(List<int> b, int o) => (b[o] << 8) | b[o + 1];

int _u32(List<int> b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
