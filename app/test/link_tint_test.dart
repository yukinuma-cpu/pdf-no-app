import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdfrx/pdfrx.dart';

class _Page implements PdfPage {
  @override
  double get width => 100;

  @override
  double get height => 200;

  @override
  PdfPageRotation get rotation => PdfPageRotation.none;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Canvas implements Canvas {
  final rects = <Rect>[];

  @override
  void drawRect(Rect rect, Paint paint) => rects.add(rect);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('only links the viewer can follow are tinted', () {
    const area = PdfRect(10, 190, 50, 170);
    final canvas = _Canvas();
    paintNavigableLinks(canvas, const Rect.fromLTWH(0, 0, 100, 200), _Page(), [
      PdfLink([area], url: Uri.parse('https://example.com/')),
      PdfLink([area], dest: PdfDest(2, PdfDestCommand.xyz, null)),
      // A highlight with a comment: pdfrx lists it as a link without a target.
      PdfLink([area], annotation: PdfAnnotation(content: 'note')),
    ]);
    expect(canvas.rects, hasLength(2));
    expect(canvas.rects.first, const Rect.fromLTRB(10, 10, 50, 30));
  });
}
