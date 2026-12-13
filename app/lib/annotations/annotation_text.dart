import 'dart:math' as math;

import '../src/rust/api/annotation_api.dart';

/// Characters in extraction order, with page-relative PDF coordinates.
abstract interface class AnnotationTextSource {
  Future<List<AnnotationCharacter>> loadPage(int page);
}

typedef AnnotationCharacter = ({String text, RectDto? rect});
typedef HighlightSelection = ({
  String contents,
  List<QuadDto> quads,
  RectDto bounds,
});

bool isSelectableCharacter(AnnotationCharacter character) {
  final rect = character.rect;
  return rect != null &&
      rect.x2 > rect.x1 &&
      rect.y2 > rect.y1 &&
      character.text.trim().isNotEmpty;
}

int? _nearestCharacter(List<AnnotationCharacter> characters, PointDto point) {
  int? nearest;
  var bestDistance = double.infinity;
  var bestCenterDistance = double.infinity;
  for (var i = 0; i < characters.length; i++) {
    final character = characters[i];
    if (!isSelectableCharacter(character)) {
      continue;
    }
    final rect = character.rect!;
    final dx = point.x - point.x.clamp(rect.x1, rect.x2);
    final dy = point.y - point.y.clamp(rect.y1, rect.y2);
    final distance = dx * dx + dy * dy;
    final cx = point.x - (rect.x1 + rect.x2) / 2;
    final cy = point.y - (rect.y1 + rect.y2) / 2;
    final centerDistance = cx * cx + cy * cy;
    if (distance < bestDistance ||
        (distance == bestDistance && centerDistance < bestCenterDistance)) {
      nearest = i;
      bestDistance = distance;
      bestCenterDistance = centerDistance;
    }
  }
  return nearest;
}

/// Returns the inclusive index interval, regardless of drag direction.
({int first, int last})? highlightCharacterRange(
  List<AnnotationCharacter> characters,
  PointDto start,
  PointDto end,
) {
  final a = _nearestCharacter(characters, start);
  final b = _nearestCharacter(characters, end);
  if (a == null || b == null) {
    return null;
  }
  return (first: math.min(a, b), last: math.max(a, b));
}

RectDto _union(RectDto a, RectDto b) => RectDto(
  x1: math.min(a.x1, b.x1),
  y1: math.min(a.y1, b.y1),
  x2: math.max(a.x2, b.x2),
  y2: math.max(a.y2, b.y2),
);

/// Groups consecutive characters whose vertical spans share an overlap.
List<RectDto> highlightLineBounds(Iterable<AnnotationCharacter> characters) {
  final lines = <RectDto>[];
  var sharedBottom = 0.0;
  var sharedTop = 0.0;
  for (final character in characters.where(isSelectableCharacter)) {
    final rect = character.rect!;
    if (lines.isNotEmpty && rect.y1 < sharedTop && rect.y2 > sharedBottom) {
      lines[lines.length - 1] = _union(lines.last, rect);
      sharedBottom = math.max(sharedBottom, rect.y1);
      sharedTop = math.min(sharedTop, rect.y2);
    } else {
      lines.add(rect);
      sharedBottom = rect.y1;
      sharedTop = rect.y2;
    }
  }
  return lines;
}

HighlightSelection? selectHighlight(
  List<AnnotationCharacter> characters,
  PointDto start,
  PointDto end, {
  double extraWidth = 0,
}) {
  final range = highlightCharacterRange(characters, start, end);
  if (range == null) {
    return null;
  }
  final selected = characters.getRange(range.first, range.last + 1);
  final lines = [
    for (final line in highlightLineBounds(selected))
      RectDto(
        x1: line.x1,
        y1: line.y1 - extraWidth / 2,
        x2: line.x2,
        y2: line.y2 + extraWidth / 2,
      ),
  ];
  return (
    contents: selected.map((character) => character.text).join(),
    quads: [
      for (final line in lines)
        QuadDto(
          points: [
            PointDto(x: line.x1, y: line.y2),
            PointDto(x: line.x2, y: line.y2),
            PointDto(x: line.x1, y: line.y1),
            PointDto(x: line.x2, y: line.y1),
          ],
        ),
    ],
    bounds: lines.reduce(_union),
  );
}
