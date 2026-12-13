import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/annotations/annotation_text.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';

void main() {
  const first = RectDto(x1: 10, y1: 30, x2: 20, y2: 40);
  const second = RectDto(x1: 25, y1: 32, x2: 50, y2: 42);
  const third = RectDto(x1: 10, y1: 10, x2: 20, y2: 20);
  const characters = <AnnotationCharacter>[
    (text: 'あ', rect: first),
    (text: ' ', rect: null),
    (text: '𠮷', rect: second),
    (text: '\r', rect: second),
    (text: '\n', rect: second),
    (text: 'B', rect: third),
  ];

  test(
    'maps a reverse drag to an inclusive range using distance to bounds',
    () {
      const start = PointDto(x: 18, y: 15);
      const end = PointDto(x: 26, y: 35);
      expect(highlightCharacterRange(characters, start, end), (
        first: 2,
        last: 5,
      ));
      expect(highlightCharacterRange(characters, end, start), (
        first: 2,
        last: 5,
      ));
    },
  );

  test('merges vertically overlapping characters and keeps separate lines', () {
    expect(highlightLineBounds(characters), [
      const RectDto(x1: 10, y1: 30, x2: 50, y2: 42),
      third,
    ]);
  });

  test('preserves extracted text and emits PDF corners in markup order', () {
    final selection = selectHighlight(
      characters,
      const PointDto(x: 12, y: 37),
      const PointDto(x: 15, y: 15),
    )!;
    expect(selection.contents, 'あ 𠮷\r\nB');
    expect(selection.bounds, const RectDto(x1: 10, y1: 10, x2: 50, y2: 42));
    expect(selection.quads.first.points, const [
      PointDto(x: 10, y: 42),
      PointDto(x: 50, y: 42),
      PointDto(x: 10, y: 30),
      PointDto(x: 50, y: 30),
    ]);
    expect(selection.quads, hasLength(2));
  });

  test('does not select whitespace or zero-area boxes', () {
    expect(
      selectHighlight(
        const [
          (text: '\n', rect: first),
          (text: 'A', rect: RectDto(x1: 10, y1: 20, x2: 10, y2: 30)),
        ],
        const PointDto(x: 10, y: 35),
        const PointDto(x: 20, y: 35),
      ),
      isNull,
    );
  });
}
