// Compares an app render with the reference ink manifest of the render corpus
// (tool/fixtures/render_corpus/README.md, manifest schema v1). Pure Dart so the
// unit tests in app/test can check it without a device.
import 'dart:math' as math;
import 'dart:typed_data';

/// An 8-bit RGB raster (3 bytes per pixel, row-major).
class RgbImage {
  RgbImage(this.width, this.height, this.rgb)
    : assert(rgb.length == width * height * 3);

  /// Composites pdfrx's BGRA8888 pixels over white, as the reference does.
  factory RgbImage.fromBgra(Uint8List bgra, int width, int height) {
    final rgb = Uint8List(width * height * 3);
    for (var i = 0, o = 0; i < bgra.length; i += 4, o += 3) {
      final a = bgra[i + 3];
      int over(int v) => (v * a + 255 * (255 - a) + 127) ~/ 255;
      rgb[o] = over(bgra[i + 2]);
      rgb[o + 1] = over(bgra[i + 1]);
      rgb[o + 2] = over(bgra[i]);
    }
    return RgbImage(width, height, rgb);
  }

  final int width;
  final int height;
  final Uint8List rgb;
}

double _inkInBox(
  RgbImage img,
  int x0,
  int y0,
  int x1,
  int y1,
  List<int> bg,
  int threshold,
) {
  final total = (x1 - x0) * (y1 - y0);
  if (total <= 0) return 0;
  var ink = 0;
  for (var y = y0; y < y1; y++) {
    var o = (y * img.width + x0) * 3;
    for (var x = x0; x < x1; x++, o += 3) {
      if ((img.rgb[o] - bg[0]).abs() >= threshold ||
          (img.rgb[o + 1] - bg[1]).abs() >= threshold ||
          (img.rgb[o + 2] - bg[2]).abs() >= threshold) {
        ink++;
      }
    }
  }
  return ink / total;
}

List<List<double>> inkGrid(
  RgbImage img,
  int rows,
  int cols, {
  int threshold = 24,
}) {
  final xs = [for (var c = 0; c <= cols; c++) (c * img.width / cols).floor()];
  final ys = [for (var r = 0; r <= rows; r++) (r * img.height / rows).floor()];
  return [
    for (var r = 0; r < rows; r++)
      [
        for (var c = 0; c < cols; c++)
          _inkInBox(img, xs[c], ys[r], xs[c + 1], ys[r + 1], const [
            255,
            255,
            255,
          ], threshold),
      ],
  ];
}

double regionInk(
  RgbImage img,
  List<num> bbox,
  List<int> background, {
  int threshold = 24,
}) {
  final x0 = (bbox[0] * img.width).floor().clamp(0, img.width);
  final y0 = (bbox[1] * img.height).floor().clamp(0, img.height);
  final x1 = math.max(x0 + 1, (bbox[2] * img.width).ceil().clamp(0, img.width));
  final y1 = math.max(
    y0 + 1,
    (bbox[3] * img.height).ceil().clamp(0, img.height),
  );
  return _inkInBox(img, x0, y0, x1, y1, background, threshold);
}

/// Ink fraction inside one character box, against the box's own background.
///
/// Mirrors `glyph_ink` in tool/fixtures/render_corpus/ink_metrics.py: the
/// background is the median pixel of the box outline (ordered by R+G+B, then
/// row-major position) and ink is any channel differing from it by [threshold].
double glyphInk(RgbImage img, List<num> bbox, {int threshold = 48}) {
  final x0 = (bbox[0] * img.width).floor().clamp(0, img.width - 1);
  final y0 = (bbox[1] * img.height).floor().clamp(0, img.height - 1);
  final x1 = math.max(x0 + 1, (bbox[2] * img.width).ceil().clamp(0, img.width));
  final y1 = math.max(
    y0 + 1,
    (bbox[3] * img.height).ceil().clamp(0, img.height),
  );
  final outline = <(int, int)>[]; // (R+G+B, offset)
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      if (y != y0 && y != y1 - 1 && x != x0 && x != x1 - 1) continue;
      final o = (y * img.width + x) * 3;
      outline.add((img.rgb[o] + img.rgb[o + 1] + img.rgb[o + 2], o));
    }
  }
  outline.sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  final o = outline[outline.length ~/ 2].$2;
  final bg = [img.rgb[o], img.rgb[o + 1], img.rgb[o + 2]];
  final ink = _inkInBox(img, x0, y0, x1, y1, bg, threshold);
  return (ink * 10000).roundToDouble() / 10000;
}

/// Characters the reference draws but [app] leaves (nearly) blank.
///
/// A lighter or differently shaped substitute font keeps well over
/// `glyph_min_share` of the reference ink in each character box; a character
/// that is not drawn keeps ~0. This separates missing characters from weight
/// and shape differences, which tile and region ratios cannot.
List<String> compareGlyphs(
  RgbImage app,
  List<dynamic> glyphs,
  Map<String, dynamic> defaults,
) {
  double cfg(String key, double fallback) =>
      (defaults[key] as num?)?.toDouble() ?? fallback;
  final minRef = cfg('glyph_min_ref_ink', 0.05);
  final minShare = cfg('glyph_min_share', 0.20);
  final delta = cfg('glyph_ink_delta', 48).round();
  final failures = <String>[];
  for (final g in glyphs.cast<List<dynamic>>()) {
    final want = (g[5] as num).toDouble();
    if (want < minRef) continue;
    final box = g.sublist(1, 5).cast<num>();
    final got = glyphInk(app, box, threshold: delta);
    if (got < want * minShare) {
      failures.add(
        'glyph(${g[0]} at ${box[0].toStringAsFixed(3)},${box[1].toStringAsFixed(3)}): '
        'app=${got.toStringAsFixed(4)} < ${(want * minShare).toStringAsFixed(4)}',
      );
    }
  }
  if (failures.length > 20) {
    return [
      ...failures.take(20),
      '... ${failures.length - 20} more missing glyph(s)',
    ];
  }
  return failures;
}

double _max3x3(List<List<num>> grid, int r, int c) {
  var m = 0.0;
  for (var dr = -1; dr <= 1; dr++) {
    for (var dc = -1; dc <= 1; dc++) {
      final rr = r + dr, cc = c + dc;
      if (rr < 0 || cc < 0 || rr >= grid.length || cc >= grid[rr].length) {
        continue;
      }
      m = math.max(m, grid[rr][cc].toDouble());
    }
  }
  return m;
}

/// Returns the failures of [app] against one manifest page; empty means pass.
///
/// Mirrors `compare_app_render` in tool/fixtures/render_corpus/ink_metrics.py.
List<String> compareWithReference(
  RgbImage app,
  Map<String, dynamic> page,
  Map<String, dynamic> defaults, {
  int threshold = 24,
}) {
  double cfg(String key) => (defaults[key] as num).toDouble();
  final ref = [
    for (final row in page['grid'] as List) (row as List).cast<num>(),
  ];
  final rows = ref.length;
  final cols = rows == 0 ? 0 : ref[0].length;
  final grid = inkGrid(app, rows, cols, threshold: threshold);
  final failures = <String>[];
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < cols; c++) {
      final want = ref[r][c].toDouble();
      final got = grid[r][c];
      if (want >= cfg('active_tile_threshold')) {
        final min = want * cfg('min_tile_ink_ratio');
        if (got < min) {
          failures.add(
            'tile($r,$c): app=${got.toStringAsFixed(4)} < ${min.toStringAsFixed(4)}',
          );
        }
      } else if (want <= cfg('empty_tile_max_ref') &&
          _max3x3(ref, r, c) < cfg('empty_tile_neighbor_guard')) {
        if (got > cfg('empty_tile_max_app')) {
          failures.add('empty_tile($r,$c): app=${got.toStringAsFixed(4)}');
        }
      }
    }
  }
  for (final region
      in (page['regions'] as List? ?? const []).cast<Map<String, dynamic>>()) {
    final want = (region['ref_ink'] as num).toDouble();
    if (want < cfg('active_region_threshold')) continue;
    final bg =
        (region['background_rgb'] as List?)?.cast<int>() ??
        const [255, 255, 255];
    final got = regionInk(
      app,
      (region['bbox'] as List).cast<num>(),
      bg,
      threshold: threshold,
    );
    final min = want * cfg('min_region_ink_ratio');
    if (got < min) {
      failures.add(
        'region(${region['name']}): app=${got.toStringAsFixed(4)} < ${min.toStringAsFixed(4)}',
      );
    }
  }
  failures.addAll(
    compareGlyphs(app, page['glyphs'] as List? ?? const [], defaults),
  );
  return failures;
}
