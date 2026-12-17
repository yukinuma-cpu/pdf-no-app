import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/pdf/font_collection.dart';
import 'package:pdf_no_app/pdf/font_fallback.dart';

/// A 'name' table with name ID 1 = [family] (Windows, English).
Uint8List nameTable(String family) {
  final text = <int>[
    for (final c in family.codeUnits) ...[c >> 8, c & 0xff],
  ];
  final b = BytesBuilder()
    ..add(_u16(0))
    ..add(_u16(1))
    ..add(_u16(18))
    ..add(_u16(3))
    ..add(_u16(1))
    ..add(_u16(0x409))
    ..add(_u16(1))
    ..add(_u16(text.length))
    ..add(_u16(0))
    ..add(text);
  return b.toBytes();
}

/// A collection whose faces have a shared 'glyf' table and their own 'name'.
Uint8List collection(List<String> families) {
  final shared = Uint8List.fromList(List.generate(10, (i) => i + 1));
  final names = [for (final f in families) nameTable(f)];
  final header = 12 + 4 * families.length;
  final dirSize = 12 + 16 * 2;
  var data = header + dirSize * families.length;
  final sharedAt = data;
  data += (shared.length + 3) & ~3;
  final nameAt = <int>[];
  for (final n in names) {
    nameAt.add(data);
    data += (n.length + 3) & ~3;
  }
  final out = Uint8List(data);
  final v = ByteData.sublistView(out)
    ..setUint32(0, 0x74746366)
    ..setUint32(4, 0x00010000)
    ..setUint32(8, families.length);
  for (var i = 0; i < families.length; i++) {
    final dir = header + dirSize * i;
    v
      ..setUint32(12 + 4 * i, dir)
      ..setUint32(dir, 0x4F54544F)
      ..setUint16(dir + 4, 2)
      ..setUint32(dir + 12, 0x676C7966) // glyf
      ..setUint32(dir + 16, 0x1111)
      ..setUint32(dir + 20, sharedAt)
      ..setUint32(dir + 24, shared.length)
      ..setUint32(dir + 28, 0x6E616D65) // name
      ..setUint32(dir + 32, 0x2222 + i)
      ..setUint32(dir + 36, nameAt[i])
      ..setUint32(dir + 40, names[i].length);
  }
  out.setAll(sharedAt, shared);
  for (var i = 0; i < names.length; i++) {
    out.setAll(nameAt[i], names[i]);
  }
  return out;
}

List<int> _u16(int v) => [v >> 8, v & 0xff];

void main() {
  const families = [
    'Noto Sans CJK JP',
    'Noto Sans CJK KR',
    'Noto Sans CJK SC',
    'Noto Sans CJK TC',
    'Noto Sans CJK HK',
    'Noto Sans Mono CJK SC',
  ];
  late Directory dir;
  late File ttc;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('font-collection');
    ttc = File('${dir.path}/NotoSansCJK-Regular.ttc')
      ..writeAsBytesSync(collection(families));
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('reads every face family of a collection', () {
    final raf = ttc.openSync();
    addTearDown(raf.closeSync);
    expect(readCollectionFamilies(raf), families);
  });

  test('a single font is not a collection', () {
    final otf = File('${dir.path}/single.otf')
      ..writeAsBytesSync([0x4F, 0x54, 0x54, 0x4F, ...List.filled(20, 0)]);
    final raf = otf.openSync();
    addTearDown(raf.closeSync);
    expect(readCollectionFamilies(raf), isNull);
    expect(
      regionalFontFile(otf.path, CjkScript.simplifiedChinese, dir.path),
      otf.path,
    );
  });

  test('picks the region face, proportional before Mono', () {
    expect(pickCollectionFace(families, CjkScript.japanese), 0);
    expect(pickCollectionFace(families, CjkScript.korean), 1);
    expect(pickCollectionFace(families, CjkScript.simplifiedChinese), 2);
    expect(pickCollectionFace(families, CjkScript.traditionalChinese), 3);
    expect(
      pickCollectionFace([
        'Noto Sans CJK JP',
        'Noto Sans CJK HK',
      ], CjkScript.traditionalChinese),
      1,
    );
    expect(
      pickCollectionFace(['Droid Sans Fallback'], CjkScript.korean),
      isNull,
    );
  });

  test('extracts a face as a standalone font with its own tables', () {
    final face = extractCollectionFace(ttc.readAsBytesSync(), 2);
    final out = File('${dir.path}/sc.otf')..writeAsBytesSync(face);
    final raf = out.openSync();
    addTearDown(raf.closeSync);
    expect(readCollectionFamilies(raf), isNull);
    final v = ByteData.sublistView(face);
    expect(v.getUint32(0), 0x4F54544F);
    expect(v.getUint16(4), 2);
    final glyfAt = v.getUint32(12 + 8);
    expect(face.sublist(glyfAt, glyfAt + 10), List.generate(10, (i) => i + 1));
    expect(v.getUint32(12 + 16 + 4), 0x2222 + 2);
    final nameAt = v.getUint32(12 + 16 + 8);
    final nameLength = v.getUint32(12 + 16 + 12);
    expect(
      face.sublist(nameAt, nameAt + nameLength),
      nameTable('Noto Sans CJK SC'),
    );
  });

  test('writes the region face once and keeps the first face in place', () {
    final cache = '${dir.path}/cache';
    expect(regionalFontFile(ttc.path, CjkScript.japanese, cache), ttc.path);
    final sc = regionalFontFile(ttc.path, CjkScript.simplifiedChinese, cache);
    expect(sc, isNot(ttc.path));
    expect(sc, contains('/cjk-faces/NotoSansCJK-Regular-NotoSansCJKSC-'));
    File(sc).setLastModifiedSync(DateTime(2001));
    final written = File(sc).lastModifiedSync();
    expect(regionalFontFile(ttc.path, CjkScript.simplifiedChinese, cache), sc);
    expect(File(sc).lastModifiedSync(), written);
    expect(
      File(sc).readAsBytesSync(),
      extractCollectionFace(ttc.readAsBytesSync(), 2),
    );

    // A changed system file (OS update) replaces the old face file.
    ttc.setLastModifiedSync(DateTime(2030));
    final updated = regionalFontFile(
      ttc.path,
      CjkScript.simplifiedChinese,
      cache,
    );
    expect(updated, isNot(sc));
    expect(File(sc).existsSync(), isFalse);
    expect(File(updated).existsSync(), isTrue);
  });
}
