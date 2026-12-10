enum PageEditKind { rotate, delete, reorder, insertBlank }

typedef OrganizedPage = ({int id, int? original, int? sizeSource, int turns});

class PageEdit {
  PageEdit(this.kind, List<int> indices, {this.turns = 0})
    : indices = List.unmodifiable(indices);

  final PageEditKind kind;
  final List<int> indices;
  final int turns;

  void apply(List<OrganizedPage> pages, int? blankId) {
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
          id: blankId!,
          original: null,
          sizeSource: adjacent.sizeSource,
          turns: adjacent.turns,
        ));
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

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  Iterable<PageEdit> get edits => _undo.map((entry) => entry.edit);
  bool isSelected(int id) => _selection.contains(id);

  List<int> get selectedIndices => [
    for (var i = 0; i < pages.length; i++)
      if (isSelected(pages[i].id)) i,
  ];

  void toggle(int id) {
    if (!_selection.remove(id)) _selection.add(id);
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
    _apply(PageEdit(PageEditKind.insertBlank, [index]), blankId: _nextId++);
  }

  /// [to] is the final position after removing the dragged item.
  void move(int from, int to) {
    if (from == to) return;
    final order = List.generate(pages.length, (index) => index)
      ..removeAt(from)
      ..insert(to, from);
    _apply(PageEdit(PageEditKind.reorder, order));
  }

  void undo() {
    if (!canUndo) return;
    final entry = _undo.removeLast();
    _redo.add(entry);
    _show(entry.before);
  }

  void redo() {
    if (!canRedo) return;
    final entry = _redo.removeLast();
    _undo.add(entry);
    _show(entry.after);
  }

  void _apply(PageEdit edit, {int? blankId}) {
    final updated = pages.toList();
    edit.apply(updated, blankId);
    final after = List<OrganizedPage>.unmodifiable(updated);
    _undo.add((edit: edit, before: pages, after: after));
    _redo.clear();
    _show(after);
  }

  void _show(List<OrganizedPage> updated) {
    _pages = updated;
    _selection.retainAll(updated.map((page) => page.id));
  }

  int mappedPosition(int original) {
    final index = pages.indexWhere((page) => page.original == original);
    return index >= 0 ? index : original.clamp(0, pages.length - 1);
  }
}
