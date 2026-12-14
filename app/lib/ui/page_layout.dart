import 'dart:math' as math;
import 'dart:ui';

import '../home/settings_store.dart';
import '../l10n/app_localizations.dart';

String pageLayoutLabel(AppLocalizations l10n, PageLayoutMode mode) =>
    switch (mode) {
      PageLayoutMode.single => l10n.singlePageLayout,
      PageLayoutMode.spread => l10n.spreadPageLayout,
      PageLayoutMode.spreadCover => l10n.spreadCoverPageLayout,
    };

String bindingDirectionLabel(
  AppLocalizations l10n,
  BindingDirection direction,
) => switch (direction) {
  BindingDirection.leftToRight => l10n.leftToRightBinding,
  BindingDirection.rightToLeft => l10n.rightToLeftBinding,
};

/// Centers each row in the document. Paired pages share the taller page's
/// height and keep their original aspect ratios. The gap also pads the edges.
({List<Rect> pageRects, Size documentSize}) spreadLayout(
  List<Size> pageSizes,
  PageLayoutMode mode, {
  double gap = 8,
  BindingDirection bindingDirection = BindingDirection.leftToRight,
}) {
  if (pageSizes.isEmpty) {
    return (pageRects: const [], documentSize: Size.zero);
  }

  final rows = <({Size first, Size? second, double width})>[];
  var widest = 0.0;
  for (var index = 0; index < pageSizes.length;) {
    var first = pageSizes[index++];
    Size? second;
    final pair =
        mode != PageLayoutMode.single &&
        !(mode == PageLayoutMode.spreadCover && index == 1) &&
        index < pageSizes.length;
    if (pair) {
      second = pageSizes[index++];
      final height = math.max(first.height, second.height);
      first = Size(first.width * height / first.height, height);
      second = Size(second.width * height / second.height, height);
    }
    final width = first.width + (second == null ? 0 : gap + second.width);
    widest = math.max(widest, width);
    rows.add((first: first, second: second, width: width));
  }

  final rects = <Rect>[];
  var top = gap;
  for (final row in rows) {
    final x = gap + (widest - row.width) / 2;
    final second = row.second;
    // Keep the rectangles indexed by PDF page number in both directions.
    if (second == null) {
      rects.add(Offset(x, top) & row.first);
    } else if (bindingDirection == BindingDirection.rightToLeft) {
      rects.add(Offset(x + second.width + gap, top) & row.first);
      rects.add(Offset(x, top) & second);
    } else {
      rects.add(Offset(x, top) & row.first);
      rects.add(Offset(x + row.first.width + gap, top) & second);
    }
    top += row.first.height + gap;
  }
  return (pageRects: rects, documentSize: Size(widest + 2 * gap, top));
}
