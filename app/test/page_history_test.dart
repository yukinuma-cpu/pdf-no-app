import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/editor/page_history.dart';

void main() {
  test('selection follows pages and playback uses the current order', () {
    final history = PageHistory(4)
      ..toggle(2)
      ..toggle(0)
      ..move(2, 0)
      ..rotate(-1);
    expect(history.selectedIndices, [0, 1]);
    expect(history.pages.map((page) => page.original), [2, 0, 1, 3]);
    expect(history.pages.map((page) => page.turns), [3, 3, 0, 0]);
    expect(history.edits.map((edit) => edit.indices), [
      [2, 0, 1, 3],
      [0, 1],
    ]);
    expect(history.mappedPosition(2), 0);

    history.deleteSelected();
    expect(history.selectedIndices, isEmpty);
    expect(history.pages.map((page) => page.original), [1, 3]);
    history.undo();
    expect(history.pages.map((page) => page.original), [2, 0, 1, 3]);
    expect(history.selectedIndices, isEmpty);
    history.redo();
    expect(history.pages.map((page) => page.original), [1, 3]);
  });

  test('undo/redo retains blank identity and branching drops redo', () {
    final history = PageHistory(2)
      ..toggle(0)
      ..insertBlank();
    final blank = history.pages[1];
    expect(blank.original, isNull);
    expect(blank.sizeSource, 0);
    history.toggle(blank.id);
    history.undo();
    expect(history.selectedIndices, [0]);
    history.redo();
    expect(history.pages[1], blank);
    history.undo();
    history.rotate(1);
    expect(history.canRedo, isFalse);
    expect(history.edits.single.kind, PageEditKind.rotate);
    history.undo();
    expect(history.canUndo, isFalse);
    history.toggle(1);
    history.deleteSelected();
    expect(history.pages, hasLength(2));
    expect(history.canUndo, isFalse);
  });

  test(
    'page numbers and watermark target selection or all pages with undo/redo',
    () {
      final history = PageHistory(3);
      const numberSettings = (
        format: '{n} / {total}',
        position: 'bottom_center',
        fontSizePt: 12.0,
        marginPt: 24.0,
        startNumber: 1,
      );
      const watermarkSettings = (
        text: '社外秘',
        fontSizePt: 48.0,
        colorR: 0.5,
        colorG: 0.5,
        colorB: 0.5,
        opacity: 0.25,
        angleDeg: 45.0,
        position: 'center',
      );

      // No selection -> applies to all pages.
      history.addPageNumbers(numberSettings);
      expect(history.edits.single.kind, PageEditKind.pageNumbers);
      expect(history.edits.single.indices, [0, 1, 2]);
      expect(history.edits.single.pageNumbers, numberSettings);

      // With selection -> applies only to selected pages.
      history
        ..toggle(1)
        ..addTextWatermark(watermarkSettings);
      expect(history.edits.last.kind, PageEditKind.textWatermark);
      expect(history.edits.last.indices, [1]);
      expect(history.edits.last.watermark, watermarkSettings);

      history.undo();
      expect(history.edits, hasLength(1));
      expect(history.edits.single.kind, PageEditKind.pageNumbers);
      history.redo();
      expect(history.edits, hasLength(2));
      expect(history.edits.last.kind, PageEditKind.textWatermark);
    },
  );
}
