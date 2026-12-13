import 'dart:ui';

enum PageEditKind {
  rotate,
  delete,
  reorder,
  insertBlank,
  duplicate,
  crop,
  resetCrop,
  resize,
  pageNumbers,
  textWatermark,
}

typedef PageSizeChange = ({double widthPt, double heightPt, bool contain});

typedef PageNumberSettings = ({
  String format,
  String position,
  double fontSizePt,
  double marginPt,
  int startNumber,
});

typedef WatermarkSettings = ({
  String text,
  double fontSizePt,
  double colorR,
  double colorG,
  double colorB,
  double opacity,
  double angleDeg,
  String position,
});

typedef OrganizedPage = ({int id, int? original, int? sizeSource, int turns});

class PageEdit {
  PageEdit(
    this.kind,
    List<int> indices, {
    this.turns = 0,
    this.crop,
    this.size,
    this.pageNumbers,
    this.watermark,
  }) : indices = List.unmodifiable(indices);

  final PageEditKind kind;
  final List<int> indices;
  final int turns;
  final Rect? crop;
  final PageSizeChange? size;
  final PageNumberSettings? pageNumbers;
  final WatermarkSettings? watermark;

  void apply(List<OrganizedPage> pages, List<int> newIds) {
    switch (kind) {
      case PageEditKind.rotate:
        for (final index in indices) {
          final page = pages[index];
          pages[index] = (
            id: page.id,
            original: page.original,
            sizeSource: page.sizeSource,
            turns: (page.turns + turns) % 4,
          );
        }
      case PageEditKind.delete:
        for (final index in indices.reversed) {
          pages.removeAt(index);
        }
      case PageEditKind.reorder:
        final order = [for (final index in indices) pages[index]];
        pages
          ..clear()
          ..addAll(order);
      case PageEditKind.insertBlank:
        final index = indices.single;
        final adjacent = pages[index == 0 ? 0 : index - 1];
        pages.insert(index, (
          id: newIds.single,
          original: null,
          sizeSource: adjacent.sizeSource,
          turns: adjacent.turns,
        ));
      case PageEditKind.duplicate:
        for (var i = indices.length - 1; i >= 0; i--) {
          final index = indices[i];
          final page = pages[index];
          pages.insert(index + 1, (
            id: newIds[i],
            original: page.original,
            sizeSource: page.sizeSource,
            turns: page.turns,
          ));
        }
      case PageEditKind.crop:
      case PageEditKind.resetCrop:
      case PageEditKind.resize:
      case PageEditKind.pageNumbers:
      case PageEditKind.textWatermark:
        break;
    }
  }
}

class PageHistory {
  PageHistory(int count)
    : _pages = List.unmodifiable([
        for (var i = 0; i < count; i++)
          (id: i, original: i, sizeSource: i, turns: 0),
      ]),
      _nextId = count;

  List<OrganizedPage> _pages;
  List<OrganizedPage> get pages => _pages;
  final _undo =
      <
        ({PageEdit edit, List<OrganizedPage> before, List<OrganizedPage> after})
      >[];
  final _redo =
      <
        ({PageEdit edit, List<OrganizedPage> before, List<OrganizedPage> after})
      >[];
  final _selection = <int>{};
  int _nextId;
  void Function()? onEdited;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  Iterable<PageEdit> get edits => _undo.map((entry) => entry.edit);
  bool isSelected(int id) => _selection.contains(id);

  List<int> get selectedIndices => [
    for (var i = 0; i < pages.length; i++)
      if (isSelected(pages[i].id)) i,
  ];

  void toggle(int id) {
    if (!_selection.remove(id)) {
      _selection.add(id);
    }
  }

  void rotate(int turns) {
    final selected = selectedIndices;
    if (selected.isNotEmpty) {
      _apply(PageEdit(PageEditKind.rotate, selected, turns: turns));
    }
  }

  void deleteSelected() {
    final selected = selectedIndices;
    if (selected.isNotEmpty && selected.length < pages.length) {
      _apply(PageEdit(PageEditKind.delete, selected));
    }
  }

  void insertBlank() {
    final index = (selectedIndices.lastOrNull ?? (pages.length - 1)) + 1;
    _apply(PageEdit(PageEditKind.insertBlank, [index]), newIds: [_nextId++]);
  }

  void duplicateSelected() {
    final selected = selectedIndices;
    if (selected.isNotEmpty) {
      _apply(
        PageEdit(PageEditKind.duplicate, selected),
        newIds: [for (final _ in selected) _nextId++],
      );
    }
  }

  void cropSelected(Rect? rect) {
    final selected = selectedIndices;
    if (selected.isNotEmpty) {
      _apply(
        PageEdit(
          rect == null ? PageEditKind.resetCrop : PageEditKind.crop,
          selected,
          crop: rect,
        ),
      );
    }
  }

  void resizeSelected(PageSizeChange size) {
    final selected = selectedIndices;
    if (selected.isNotEmpty) {
      _apply(PageEdit(PageEditKind.resize, selected, size: size));
    }
  }

  List<int> get _selectedOrAllIndices {
    final selected = selectedIndices;
    return selected.isNotEmpty
        ? selected
        : List.generate(pages.length, (index) => index);
  }

  void addPageNumbers(PageNumberSettings settings) {
    final targets = _selectedOrAllIndices;
    if (targets.isNotEmpty) {
      _apply(
        PageEdit(PageEditKind.pageNumbers, targets, pageNumbers: settings),
      );
    }
  }

  void addTextWatermark(WatermarkSettings settings) {
    final targets = _selectedOrAllIndices;
    if (targets.isNotEmpty) {
      _apply(
        PageEdit(PageEditKind.textWatermark, targets, watermark: settings),
      );
    }
  }

  /// [to] is the final position after removing the dragged item.
  void move(int from, int to) {
    if (from == to) {
      return;
    }
    final order = List.generate(pages.length, (index) => index)
      ..removeAt(from)
      ..insert(to, from);
    _apply(PageEdit(PageEditKind.reorder, order));
  }

  void undo() {
    if (!canUndo) {
      return;
    }
    final entry = _undo.removeLast();
    _redo.add(entry);
    _show(entry.before);
  }

  void redo() {
    if (!canRedo) {
      return;
    }
    final entry = _redo.removeLast();
    _undo.add(entry);
    _show(entry.after);
  }

  void _apply(PageEdit edit, {List<int> newIds = const []}) {
    final updated = pages.toList();
    edit.apply(updated, newIds);
    final after = List<OrganizedPage>.unmodifiable(updated);
    _undo.add((edit: edit, before: pages, after: after));
    _redo.clear();
    _show(after);
  }

  void _show(List<OrganizedPage> updated) {
    _pages = updated;
    _selection.retainAll(updated.map((page) => page.id));
    onEdited?.call();
  }

  int mappedPosition(int original) {
    final index = pages.indexWhere((page) => page.original == original);
    return index >= 0 ? index : original.clamp(0, pages.length - 1);
  }
}
