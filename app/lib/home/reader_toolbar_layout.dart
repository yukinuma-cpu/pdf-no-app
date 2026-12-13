enum ReaderToolbarItem {
  page,
  search,
  outline,
  thumbnails,
  bookmarkAdd,
  bookmarks,
  annotations,
  forms,
  organize,
  print,
  share,
  pageLayout,
  bindingDirection,
}

class ReaderToolbarLayout {
  const ReaderToolbarLayout({required this.items, required this.visibleItems});

  static const defaults = ReaderToolbarLayout(
    items: ReaderToolbarItem.values,
    visibleItems: {
      ReaderToolbarItem.page,
      ReaderToolbarItem.search,
      ReaderToolbarItem.outline,
      ReaderToolbarItem.thumbnails,
      ReaderToolbarItem.bookmarkAdd,
      ReaderToolbarItem.bookmarks,
    },
  );

  final List<ReaderToolbarItem> items;
  final Set<ReaderToolbarItem> visibleItems;

  ReaderToolbarLayout move(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= items.length) return this;
    final next = [...items];
    final item = next.removeAt(oldIndex);
    var target = newIndex > oldIndex ? newIndex - 1 : newIndex;
    target = target.clamp(0, next.length);
    next.insert(target, item);
    return ReaderToolbarLayout(items: next, visibleItems: visibleItems);
  }

  ReaderToolbarLayout setVisible(ReaderToolbarItem item, bool visible) {
    final next = {...visibleItems};
    if (visible) {
      next.add(item);
    } else {
      next.remove(item);
    }
    return ReaderToolbarLayout(items: items, visibleItems: next);
  }

  List<Map<String, Object>> toJson() => [
    for (final item in items)
      {'id': item.name, 'visible': visibleItems.contains(item)},
  ];

  static ReaderToolbarLayout fromJson(Object? json) {
    if (json is! List) return defaults;
    final byName = {
      for (final item in ReaderToolbarItem.values) item.name: item,
    };
    final items = <ReaderToolbarItem>[];
    final visible = <ReaderToolbarItem>{};
    for (final entry in json) {
      final id = entry is Map ? entry['id'] : entry;
      final item = byName[id];
      if (item == null || items.contains(item)) continue;
      items.add(item);
      final value = entry is Map ? entry['visible'] : null;
      if (value is bool ? value : defaults.visibleItems.contains(item)) {
        visible.add(item);
      }
    }

    for (final item in ReaderToolbarItem.values) {
      if (items.contains(item)) continue;
      final laterIndex = items.indexWhere(
        (existing) =>
            ReaderToolbarItem.values.indexOf(existing) >
            ReaderToolbarItem.values.indexOf(item),
      );
      if (laterIndex < 0) {
        items.add(item);
      } else {
        items.insert(laterIndex, item);
      }
      if (defaults.visibleItems.contains(item)) visible.add(item);
    }
    return ReaderToolbarLayout(items: items, visibleItems: visible);
  }
}
