import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/editor/page_ranges.dart';

void main() {
  test('parses closed, single-page and open-ended ranges', () {
    expect(parsePageRanges('1-3, 5, 7-', 10), [
      (start: 0, end: 3),
      (start: 4, end: 5),
      (start: 6, end: 10),
    ]);
  });

  test('rejects malformed or out-of-bounds ranges', () {
    for (final input in [
      '',
      '1,',
      '0',
      '3-1',
      '11-',
      '5--7',
      '1-11',
      '-5',
      'abc',
    ]) {
      expect(
        () => parsePageRanges(input, 10),
        throwsFormatException,
        reason: input,
      );
    }
    expect(() => splitEvery(10, 0), throwsFormatException);
  });

  test('builds fixed-size and selected-page ranges', () {
    expect(splitEvery(7, 3), [
      (start: 0, end: 3),
      (start: 3, end: 6),
      (start: 6, end: 7),
    ]);
    expect(splitEvery(2, 5), [(start: 0, end: 2)]);
    expect(splitSelected([1, 3]), [(start: 1, end: 2), (start: 3, end: 4)]);
  });
}
