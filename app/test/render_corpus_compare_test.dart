import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/render_corpus_compare.dart';

const defaults = <String, dynamic>{
  'active_tile_threshold': 0.025,
  'min_tile_ink_ratio': 0.40,
  'empty_tile_max_ref': 0.001,
  'empty_tile_max_app': 0.03,
  'empty_tile_neighbor_guard': 0.01,
  'active_region_threshold': 0.005,
  'min_region_ink_ratio': 0.40,
  'glyph_min_ref_ink': 0.05,
  'glyph_min_share': 0.20,
  'glyph_ink_delta': 48,
};

/// Six square outlines in a row; [stroke] sets the weight, [blank] leaves one out.
RgbImage glyphLine({int stroke = 3, int? blank}) {
  const w = 400, h = 100;
  final rgb = Uint8List(w * h * 3)..fillRange(0, w * h * 3, 255);
  void dot(int x, int y) =>
      rgb.fillRange((y * w + x) * 3, (y * w + x) * 3 + 3, 0);
  for (var i = 0; i < 6; i++) {
    if (i == blank) continue;
    final x0 = 24 + i * 60, y0 = 34, x1 = 56 + i * 60, y1 = 66;
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        final edge =
            x < x0 + stroke ||
            x >= x1 - stroke ||
            y < y0 + stroke ||
            y >= y1 - stroke;
        if (edge) dot(x, y);
      }
    }
  }
  return RgbImage(w, h, rgb);
}

List<List<Object>> glyphRefs(RgbImage ref) => [
  for (var i = 0; i < 6; i++)
    () {
      final box = [(20 + i * 60) / 400, 0.3, (60 + i * 60) / 400, 0.7];
      return <Object>['字', ...box, glyphInk(ref, box)];
    }(),
];

/// 40x40 white page; a dark "text" block and a light-blue band with dark text.
RgbImage page({bool blankText = false, bool blankBandText = false}) {
  const w = 40, h = 40;
  final rgb = Uint8List(w * h * 3)..fillRange(0, w * h * 3, 255);
  void fill(int x0, int y0, int x1, int y1, List<int> c) {
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        rgb.setRange((y * w + x) * 3, (y * w + x) * 3 + 3, c);
      }
    }
  }

  if (!blankText) fill(4, 4, 20, 8, const [0, 0, 0]);
  fill(0, 20, 40, 30, const [220, 232, 248]);
  if (!blankBandText) fill(4, 23, 20, 27, const [0, 0, 0]);
  return RgbImage(w, h, rgb);
}

Map<String, dynamic> manifestPage(RgbImage ref) => {
  'grid': inkGrid(ref, 4, 4),
  'regions': [
    {
      'name': 'band_text',
      'bbox': [0.0, 0.5, 1.0, 0.75],
      'background_rgb': [220, 232, 248],
      'ref_ink': regionInk(
        ref,
        const [0.0, 0.5, 1.0, 0.75],
        const [220, 232, 248],
      ),
    },
  ],
};

void main() {
  final ref = manifestPage(page());

  group('glyph presence', () {
    final refs = glyphRefs(glyphLine());

    test('a lighter substitute font passes', () {
      expect(compareGlyphs(glyphLine(stroke: 1), refs, defaults), isEmpty);
    });

    test('one missing character fails', () {
      final failures = compareGlyphs(glyphLine(blank: 2), refs, defaults);
      expect(failures, hasLength(1));
      expect(failures.single, startsWith('glyph(字 at 0.350'));
    });

    test('a white edge pixel on a band is not taken as the background', () {
      const w = 40, h = 40;
      final rgb = Uint8List(w * h * 3);
      for (var i = 0; i < w * h; i++) {
        rgb.setAll(i * 3, const [254, 243, 199]);
      }
      rgb.fillRange(0, w * 3, 255); // 1 px white line along the top edge
      expect(glyphInk(RgbImage(w, h, rgb), [0, 0, 1, 1]), lessThan(0.05));
    });

    test('a box on the last pixel stays in bounds', () {
      final img = RgbImage(4, 4, Uint8List(48)..fillRange(0, 48, 255));
      expect(glyphInk(img, [1, 1, 1, 1]), 0);
    });
  });
  test('an intact render passes', () {
    expect(compareWithReference(page(), ref, defaults), isEmpty);
  });

  test('missing text fails', () {
    expect(
      compareWithReference(page(blankText: true), ref, defaults),
      isNotEmpty,
    );
  });

  test('text missing only on a coloured band fails', () {
    final failures = compareWithReference(
      page(blankBandText: true),
      ref,
      defaults,
    );
    expect(failures.any((f) => f.startsWith('region(band_text)')), isTrue);
  });

  test('BGRA input is composited over white', () {
    final img = RgbImage.fromBgra(
      Uint8List.fromList([10, 20, 30, 255, 0, 0, 0, 0]),
      2,
      1,
    );
    expect(img.rgb, [30, 20, 10, 255, 255, 255]);
  });
}
