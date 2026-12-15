import 'dart:math' as math;

typedef PageRange = ({int start, int end});

/// User input is one-based and inclusive; ranges are zero-based and exclusive.
List<PageRange> parsePageRanges(String input, int pageCount) {
  final pattern = RegExp(r'^([0-9]+)(?:\s*-\s*([0-9]*))?$');
  return input.split(',').map((part) {
    final match = pattern.firstMatch(part.trim());
    final start = int.tryParse(match?.group(1) ?? '');
    final tail = match?.group(2);
    final end = switch (tail) {
      null => start,
      '' => pageCount,
      _ => int.tryParse(tail),
    };
    if (start == null ||
        end == null ||
        start < 1 ||
        end < start ||
        end > pageCount) {
      throw FormatException('page_range_out_of_bounds', pageCount);
    }
    return (start: start - 1, end: end);
  }).toList();
}

List<PageRange> splitEvery(int pageCount, int size) {
  if (size < 1) {
    throw const FormatException('page_count_must_be_positive');
  }
  return [
    for (var start = 0; start < pageCount; start += size)
      (start: start, end: start + math.min(size, pageCount - start)),
  ];
}

List<PageRange> splitSelected(Iterable<int> selection) => [
  for (final index in selection) (start: index, end: index + 1),
];
