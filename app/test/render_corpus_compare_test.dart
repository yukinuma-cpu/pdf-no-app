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
};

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
