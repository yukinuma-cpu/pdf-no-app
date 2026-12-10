import 'dart:math' as math;
import 'dart:ui';

import '../home/settings_store.dart';

String pageLayoutLabel(PageLayoutMode mode) => switch (mode) {
  PageLayoutMode.single => '1ページ',
  PageLayoutMode.spread => '見開き',
  PageLayoutMode.spreadCover => '見開き（表紙単独）',
};

/// Centers each row in the document. Paired pages share the taller page's
/// height and keep their original aspect ratios. The gap also pads the edges.
({List<Rect> pageRects, Size documentSize}) spreadLayout(
  List<Size> pageSizes,
  PageLayoutMode mode, {
  double gap = 8,
}) {
  if (pageSizes.isEmpty) {
    return (pageRects: const [], documentSize: Size.zero);
  }

  final rows = <({Size left, Size? right, double width})>[];
  var widest = 0.0;
  for (var index = 0; index < pageSizes.length;) {
    var left = pageSizes[index++];
    Size? right;
    final pair =
        mode != PageLayoutMode.single &&
        !(mode == PageLayoutMode.spreadCover && index == 1) &&
        index < pageSizes.length;
    if (pair) {
      right = pageSizes[index++];
      final height = math.max(left.height, right.height);
      left = Size(left.width * height / left.height, height);
      right = Size(right.width * height / right.height, height);
    }
    final width = left.width + (right == null ? 0 : gap + right.width);
    widest = math.max(widest, width);
    rows.add((left: left, right: right, width: width));
  }

  final rects = <Rect>[];
  var top = gap;
  for (final row in rows) {
    final x = gap + (widest - row.width) / 2;
    rects.add(Offset(x, top) & row.left);
    final right = row.right;
    if (right != null) {
      rects.add(Offset(x + row.left.width + gap, top) & right);
    }
    top += row.left.height + gap;
  }
  return (pageRects: rects, documentSize: Size(widest + 2 * gap, top));
}
