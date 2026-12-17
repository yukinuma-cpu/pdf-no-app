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

// ---------------------------------------------------------------------------
// Whole-page colour fidelity (tool/fixtures/render_corpus/fidelity_metrics.py)

/// Tile boundaries: `round(length / tilePx)` tiles of near-equal size.
List<int> tileEdges(int length, int tilePx) {
  final count = math.max(1, (length + tilePx ~/ 2) ~/ tilePx);
  return [for (var i = 0; i <= count; i++) (i * length) ~/ count];
}

/// Per-tile mean colour, flat `[r, g, b, ...]` row-major, rounded half up.
({int rows, int cols, List<int> rgb}) colorGrid(RgbImage img, int tilePx) {
  final xs = tileEdges(img.width, tilePx);
  final ys = tileEdges(img.height, tilePx);
  final rows = ys.length - 1, cols = xs.length - 1;
  final out = List<int>.filled(rows * cols * 3, 0);
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < cols; c++) {
      var sr = 0, sg = 0, sb = 0;
      for (var y = ys[r]; y < ys[r + 1]; y++) {
        var o = (y * img.width + xs[c]) * 3;
        for (var x = xs[c]; x < xs[c + 1]; x++, o += 3) {
          sr += img.rgb[o];
          sg += img.rgb[o + 1];
          sb += img.rgb[o + 2];
        }
      }
      final n = (xs[c + 1] - xs[c]) * (ys[r + 1] - ys[r]);
      final i = (r * cols + c) * 3;
      out[i] = (2 * sr + n) ~/ (2 * n);
      out[i + 1] = (2 * sg + n) ~/ (2 * n);
      out[i + 2] = (2 * sb + n) ~/ (2 * n);
    }
  }
  return (rows: rows, cols: cols, rgb: out);
}

List<int> decodeHexGrid(String hex) => [
  for (var i = 0; i + 1 < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];

/// Tiles whose colour differs from both references beyond tolerance: a base
/// allowance plus the Poppler/MuPDF distance in that tile.
List<String> compareColorGrid(
  String label,
  int cols,
  List<int> app,
  List<int> poppler,
  List<int> mupdf, {
  required double baseTolerance,
  required double referenceGain,
  Set<int> skip = const {},
}) {
  if (app.length != poppler.length || app.length != mupdf.length) {
    return [
      '$label: colour grid size ${app.length ~/ 3} != reference ${poppler.length ~/ 3}',
    ];
  }
  int maxDiff(List<int> a, List<int> b, int i) => math.max(
    (a[i] - b[i]).abs(),
    math.max((a[i + 1] - b[i + 1]).abs(), (a[i + 2] - b[i + 2]).abs()),
  );
  final failures = <String>[];
  var count = 0;
  for (var i = 0; i < app.length; i += 3) {
    // Text in fonts the PDF does not embed: checked per character instead.
    if (skip.contains(i ~/ 3)) continue;
    final tolerance =
        baseTolerance + referenceGain * maxDiff(poppler, mupdf, i);
    final toP = maxDiff(app, poppler, i);
    final toM = maxDiff(app, mupdf, i);
    final diff = math.min(toP, toM);
    if (diff <= tolerance) continue;
    count++;
    if (failures.length < 12) {
      final ref = toP <= toM ? poppler : mupdf;
      final tile = i ~/ 3;
      failures.add(
        '$label tile(${tile ~/ cols},${tile % cols}): '
        'app rgb(${app[i]},${app[i + 1]},${app[i + 2]}) vs ref rgb(${ref[i]},${ref[i + 1]},${ref[i + 2]}), '
        'diff $diff > ${tolerance.toStringAsFixed(0)}',
      );
    }
  }
  if (count > failures.length) {
    failures.add('$label: ${count - failures.length} more tile(s) differ');
  }
  return failures;
}

/// Page-level colour comparison of [app] (rendered at the reference size).
List<String> comparePageFidelity(
  RgbImage app,
  Map<String, dynamic> fidelity,
  Map<String, dynamic> metric,
) {
  final grid = colorGrid(app, fidelity['tile_px'] as int);
  if (grid.rows != fidelity['rows'] || grid.cols != fidelity['cols']) {
    return [
      'page colour grid ${grid.rows}x${grid.cols} != reference ${fidelity['rows']}x${fidelity['cols']}',
    ];
  }
  return compareColorGrid(
    'page',
    grid.cols,
    grid.rgb,
    decodeHexGrid(fidelity['poppler'] as String),
    decodeHexGrid(fidelity['mupdf'] as String),
    baseTolerance: (metric['fidelity_base_tolerance'] as num).toDouble(),
    referenceGain: (metric['fidelity_reference_gain'] as num).toDouble(),
    skip: _skipTiles(fidelity),
  );
}

/// Colour comparison of one magnified region; [app] is the region's pixels.
List<String> compareZoomFidelity(
  RgbImage app,
  Map<String, dynamic> zoom,
  Map<String, dynamic> metric,
) {
  final label = 'zoom ${zoom['name']}';
  final grid = colorGrid(app, zoom['tile_px'] as int);
  if (grid.rows != zoom['rows'] || grid.cols != zoom['cols']) {
    return [
      '$label: colour grid ${grid.rows}x${grid.cols} != reference ${zoom['rows']}x${zoom['cols']}',
    ];
  }
  return compareColorGrid(
    label,
    grid.cols,
    grid.rgb,
    decodeHexGrid(zoom['poppler'] as String),
    decodeHexGrid(zoom['mupdf'] as String),
    baseTolerance: (metric['zoom_base_tolerance'] as num).toDouble(),
    referenceGain: (metric['zoom_reference_gain'] as num).toDouble(),
    skip: _skipTiles(zoom),
  );
}

Set<int> _skipTiles(Map<String, dynamic> entry) =>
    ((entry['skip'] as List?) ?? const []).cast<int>().toSet();

/// On pages with colour data, keeps an ink-tile failure (`tile(r,c): ...` from
/// [compareWithReference]) only when the tile's colour changed visibly too.
///
/// The ink metric counts pixels darker than a fixed threshold, so faint lines
/// near it (light-grey spreadsheet gridlines) flip between viewers through
/// anti-aliasing alone. Lost ink that matters changes the tile's mean colour:
/// a missing 1 px black line in a 24 px tile moves it by ~10, a faint gridline
/// by ~1. Text is checked per character by [compareGlyphs] in any case.
List<String> dropInvisibleInkLoss(
  List<String> failures,
  RgbImage app,
  int inkRows,
  int inkCols,
  Map<String, dynamic> fidelity, {
  int minColourChange = 4,
}) {
  final tilePx = fidelity['tile_px'] as int;
  final grid = colorGrid(app, tilePx);
  if (grid.rows != fidelity['rows'] || grid.cols != fidelity['cols']) {
    return failures;
  }
  final refs = [
    decodeHexGrid(fidelity['poppler'] as String),
    decodeHexGrid(fidelity['mupdf'] as String),
  ];
  final xs = tileEdges(app.width, tilePx);
  final ys = tileEdges(app.height, tilePx);
  // Mean colour of the colour tiles whose centres lie in ink tile (r, c),
  // app against the nearer reference (largest channel difference).
  int colourChange(int r, int c) {
    final x0 = (c * app.width / inkCols).floor();
    final x1 = ((c + 1) * app.width / inkCols).floor();
    final y0 = (r * app.height / inkRows).floor();
    final y1 = ((r + 1) * app.height / inkRows).floor();
    final sums = List.filled(9, 0);
    var n = 0;
    for (var gr = 0; gr < grid.rows; gr++) {
      final cy = (ys[gr] + ys[gr + 1]) ~/ 2;
      if (cy < y0 || cy >= y1) continue;
      for (var gc = 0; gc < grid.cols; gc++) {
        final cx = (xs[gc] + xs[gc + 1]) ~/ 2;
        if (cx < x0 || cx >= x1) continue;
        final i = (gr * grid.cols + gc) * 3;
        for (var k = 0; k < 3; k++) {
          sums[k] += grid.rgb[i + k];
          sums[3 + k] += refs[0][i + k];
          sums[6 + k] += refs[1][i + k];
        }
        n++;
      }
    }
    if (n == 0) return minColourChange; // no colour tile inside: keep it
    var best = 1 << 30;
    for (final ref in [3, 6]) {
      var worst = 0;
      for (var k = 0; k < 3; k++) {
        final d = ((sums[k] - sums[ref + k]) / n).abs().round();
        if (d > worst) worst = d;
      }
      if (worst < best) best = worst;
    }
    return best;
  }

  final pattern = RegExp(r'^tile\((\d+),(\d+)\)');
  return [
    for (final failure in failures)
      if (pattern.firstMatch(failure) case final m?)
        if (colourChange(int.parse(m.group(1)!), int.parse(m.group(2)!)) >=
            minColourChange)
          failure
        else
          ...const <String>[]
      else
        failure,
  ];
}
