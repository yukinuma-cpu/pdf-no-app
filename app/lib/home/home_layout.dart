// ホーム画面の構成（設定から項目の追加・削除・並べ替え）。
//
// 初期状態はワークスペース、開く、ライブラリ、最近のファイル。
// 広告バナーはここの項目ではなく、ホーム画面の固定位置に置く（P13 で位置を決める）。
// 項目として扱わないことで、利用者の並べ替えによってボタンと広告が近接する事態を防ぐ。

enum HomeItemType {
  openFiles,
  recentFiles,
  workspaces,
  createBlankPdf,
  mergePdfs,
  folders,
}

class HomeLayout {
  const HomeLayout(this.items);

  /// 初期構成。
  static const HomeLayout defaults = HomeLayout([
    HomeItemType.workspaces,
    HomeItemType.openFiles,
    HomeItemType.folders,
    HomeItemType.recentFiles,
  ]);

  final List<HomeItemType> items;

  /// まだ追加されていない項目（追加候補）。
  List<HomeItemType> get available => [
    for (final t in HomeItemType.values)
      if (!items.contains(t)) t,
  ];

  HomeLayout add(HomeItemType t, {int? at}) {
    if (items.contains(t)) return this;
    final l = [...items];
    l.insert((at ?? l.length).clamp(0, l.length), t);
    return HomeLayout(l);
  }

  /// 削除。「開く」は最後の 1 項目として残す（ホームから何も開けなくなるのを防ぐ）。
  HomeLayout remove(HomeItemType t) {
    if (t == HomeItemType.openFiles) return this;
    return HomeLayout([
      for (final x in items)
        if (x != t) x,
    ]);
  }

  /// ReorderableListView の onReorder と同じ規約（newIndex は削除前の位置基準）。
  HomeLayout move(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= items.length) return this;
    final l = [...items];
    final t = l.removeAt(oldIndex);
    var n = newIndex > oldIndex ? newIndex - 1 : newIndex;
    n = n.clamp(0, l.length);
    l.insert(n, t);
    return HomeLayout(l);
  }

  List<String> toJson() => [for (final t in items) t.name];

  /// 未知の項目名（将来版で削除された項目など）は無視する。
  static HomeLayout fromJson(List<Object?> j, {bool legacy = false}) {
    if (j case ['openFiles', 'folders', 'recentFiles'] when legacy) {
      return defaults;
    }
    final byName = {for (final t in HomeItemType.values) t.name: t};
    final l = <HomeItemType>[];
    for (final n in j) {
      final t = byName[n];
      if (t != null && !l.contains(t)) l.add(t);
    }
    if (!l.contains(HomeItemType.openFiles)) {
      l.insert(0, HomeItemType.openFiles);
    }
    return HomeLayout(l);
  }
}
