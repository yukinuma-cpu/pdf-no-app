import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/ui/page_layout.dart';

void main() {
  const expectedRows = {
    PageLayoutMode.single: [
      [1, 1, 1, 1],
      [1, 1, 1, 1, 1],
    ],
    PageLayoutMode.spread: [
      [2, 2],
      [2, 2, 1],
    ],
    PageLayoutMode.spreadCover: [
      [1, 2, 1],
      [1, 2, 2],
    ],
  };

  for (final mode in PageLayoutMode.values) {
    for (final count in [4, 5]) {
      for (final direction in BindingDirection.values) {
        test('${mode.name} groups $count pages in ${direction.name}', () {
          const gap = 10.0;
          final result = spreadLayout(
            List.filled(count, const Size(100, 200)),
            mode,
            gap: gap,
            bindingDirection: direction,
          );
          final rows = expectedRows[mode]![count - 4];
          final width = mode == PageLayoutMode.single ? 120.0 : 230.0;
          expect(result.documentSize, Size(width, gap + rows.length * 210));
          expect(result.pageRects, hasLength(count));

          var page = 0;
          for (var row = 0; row < rows.length; row++) {
            final paired = rows[row] == 2;
            final y = gap + row * 210;
            final start = paired ? gap : (width - 100) / 2;
            final reversed =
                paired && direction == BindingDirection.rightToLeft;
            expect(
              result.pageRects[page++],
              Rect.fromLTWH(reversed ? 120 : start, y, 100, 200),
            );
            if (paired) {
              expect(
                result.pageRects[page++],
                Rect.fromLTWH(reversed ? start : 120, y, 100, 200),
              );
            }
          }
        });
      }
    }
  }

  test('paired pages share a height and preserve aspect ratios', () {
    final result = spreadLayout(
      const [Size(80, 100), Size(100, 200), Size(40, 60)],
      PageLayoutMode.spread,
      gap: 4,
    );
    expect(result.pageRects, const [
      Rect.fromLTWH(4, 4, 160, 200),
      Rect.fromLTWH(168, 4, 100, 200),
      Rect.fromLTWH(116, 208, 40, 60),
    ]);
    expect(result.documentSize, const Size(272, 272));
  });

  test('right binding preserves page order and mixed-size geometry', () {
    final result = spreadLayout(
      const [Size(80, 100), Size(100, 200), Size(40, 60)],
      PageLayoutMode.spread,
      gap: 4,
      bindingDirection: BindingDirection.rightToLeft,
    );
    expect(result.pageRects, const [
      Rect.fromLTWH(108, 4, 160, 200),
      Rect.fromLTWH(4, 4, 100, 200),
      Rect.fromLTWH(116, 208, 40, 60),
    ]);
    expect(result.documentSize, const Size(272, 272));
  });

  test(
    'zero gap places pages flush with each other and the document edges',
    () {
      final result = spreadLayout(
        const [Size(100, 200), Size(100, 200)],
        PageLayoutMode.spread,
        gap: 0,
      );
      expect(result.pageRects, const [
        Rect.fromLTWH(0, 0, 100, 200),
        Rect.fromLTWH(100, 0, 100, 200),
      ]);
      expect(result.documentSize, const Size(200, 200));
    },
  );

  test('empty documents have no page rectangles', () {
    final result = spreadLayout(const [], PageLayoutMode.spread);
    expect(result.pageRects, isEmpty);
    expect(result.documentSize, Size.zero);
  });
}
