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

  group('colour fidelity (mirrors fidelity_metrics.py)', () {
    RgbImage solid(int w, int h, List<int> c) {
      final rgb = Uint8List(w * h * 3);
      for (var i = 0; i < rgb.length; i += 3) {
        rgb[i] = c[0];
        rgb[i + 1] = c[1];
        rgb[i + 2] = c[2];
      }
      return RgbImage(w, h, rgb);
    }

    test('tile edges match Python', () {
      expect(tileEdges(100, 24), [0, 25, 50, 75, 100]);
      expect(tileEdges(10, 24), [0, 10]);
      final edges = tileEdges(1754, 24);
      expect([edges.first, edges.last, edges.length - 1], [0, 1754, 73]);
    });

    test('tile means round half up like Python', () {
      final img = RgbImage(2, 1, Uint8List.fromList([0, 10, 255, 1, 11, 254]));
      final grid = colorGrid(img, 24);
      expect([grid.rows, grid.cols], [1, 1]);
      expect(grid.rgb, [1, 11, 255]);
    });

    test('hex grids decode', () {
      expect(decodeHexGrid('000fff80'), [0, 15, 255, 128]);
    });

    test('identical colours pass, a wrong fill fails', () {
      final ref = colorGrid(solid(48, 48, [255, 230, 150]), 24).rgb;
      expect(
        compareColorGrid(
          'page',
          2,
          ref,
          ref,
          ref,
          baseTolerance: 28,
          referenceGain: 1,
        ),
        isEmpty,
      );
      final wrong = colorGrid(solid(48, 48, [150, 200, 255]), 24).rgb;
      final failures = compareColorGrid(
        'page',
        2,
        wrong,
        ref,
        ref,
        baseTolerance: 28,
        referenceGain: 1,
      );
      expect(failures, hasLength(4));
      expect(failures.first, contains('tile(0,0)'));
    });

    test('tiles of substituted-font text are skipped', () {
      final entry = <String, dynamic>{
        'name': 'r',
        'tile_px': 24,
        'rows': 1,
        'cols': 2,
        'poppler': 'ffffff000000',
        'mupdf': 'ffffff000000',
        'skip': [1],
      };
      const metric = {'zoom_base_tolerance': 32, 'zoom_reference_gain': 1.0};
      final white = RgbImage(
        48,
        24,
        Uint8List(48 * 24 * 3)..fillRange(0, 48 * 24 * 3, 255),
      );
      expect(compareZoomFidelity(white, entry, metric), isEmpty);
      entry['skip'] = <int>[];
      expect(compareZoomFidelity(white, entry, metric), hasLength(1));
    });
    test('ink loss counts only when the tile colour changes visibly', () {
      // 48x48 page, one horizontal 1 px line at y=10 across the left tile.
      RgbImage withLine(int grey) {
        final rgb = Uint8List(48 * 48 * 3)..fillRange(0, 48 * 48 * 3, 255);
        for (var x = 0; x < 24; x++) {
          rgb.fillRange((10 * 48 + x) * 3, (10 * 48 + x) * 3 + 3, grey);
        }
        return RgbImage(48, 48, rgb);
      }

      String hex(RgbImage img) => colorGrid(
        img,
        24,
      ).rgb.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
      final white = withLine(255);
      Map<String, dynamic> fidelityOf(RgbImage ref) => {
        'tile_px': 24,
        'rows': 2,
        'cols': 2,
        'poppler': hex(ref),
        'mupdf': hex(ref),
      };
      const failure = ['tile(0,0): app=0.0000 < 0.0125', 'glyph(x)'];
      // A faint grey gridline (#e0) lost: mean colour moves by ~1.
      expect(
        dropInvisibleInkLoss(failure, white, 2, 2, fidelityOf(withLine(224))),
        ['glyph(x)'],
      );
      // A black line lost: mean colour moves by ~11, the failure stays.
      expect(
        dropInvisibleInkLoss(failure, white, 2, 2, fidelityOf(withLine(0))),
        failure,
      );
    });
    test('reference disagreement widens the tolerance', () {
      expect(
        compareColorGrid(
          'page',
          1,
          [100, 100, 100],
          [140, 100, 100],
          [140, 100, 100],
          baseTolerance: 28,
          referenceGain: 1,
        ),
        hasLength(1),
      );
      expect(
        compareColorGrid(
          'page',
          1,
          [100, 100, 100],
          [140, 100, 100],
          [110, 100, 100],
          baseTolerance: 28,
          referenceGain: 1,
        ),
        isEmpty,
      );
    });

    test('page and zoom comparisons read the manifest entry', () {
      final app = solid(48, 24, [255, 255, 255]);
      final entry = <String, dynamic>{
        'name': 'r',
        'tile_px': 24,
        'rows': 1,
        'cols': 2,
        'poppler': 'ffffff000000',
        'mupdf': 'ffffff000000',
      };
      const metric = {
        'fidelity_base_tolerance': 28,
        'fidelity_reference_gain': 1.0,
        'zoom_base_tolerance': 32,
        'zoom_reference_gain': 1.0,
      };
      // The second tile should be black (a missing chart bar, say).
      expect(comparePageFidelity(app, entry, metric), hasLength(1));
      expect(
        compareZoomFidelity(app, entry, metric).single,
        startsWith('zoom r tile(0,1)'),
      );
      expect(
        compareZoomFidelity(
          solid(24, 24, [255, 255, 255]),
          entry,
          metric,
        ).single,
        contains('colour grid 1x1 != reference 1x2'),
      );
    });
  });
}
