// ワークスペース（タブ・分割・フローティング）の状態モデル。
//
// docs/ARCHITECTURE.md §3:
// - 同一PDFは DocumentSession を共有し（キー = documentKey）、
// - ビューごとのページ・倍率・スクロールは ViewState で独立させる。
//
// すべて不変オブジェクト。UI 層は操作関数で新しい Workspace を得る。
// toJson/fromJson でワークスペースの保存・復元を行う。

import 'dart:math' as math;

/// 1 つのビュー（タブ）の表示状態。
class ViewState {
  const ViewState({
    required this.id,
    required this.documentKey,
    this.page = 0,
    double? zoom,
    this.scrollX = 0,
    this.scrollY = 0,
    this.hasScrollPosition = false,
  }) : savedZoom = zoom;

  final String id;

  /// プラットフォーム層で正規化した文書識別子。同じキーは同じ DocumentSession を共有する。
  final String documentKey;
  final int page;

  /// 未表示のビューでは、ビューアが画面に合わせた初期倍率を選ぶ。
  final double? savedZoom;
  double get zoom => savedZoom ?? 1.0;

  /// Viewport origin relative to the current page's top-left in document units.
  final double scrollX;
  final double scrollY;
  final bool hasScrollPosition;

  ViewState copyWith({
    String? documentKey,
    int? page,
    double? zoom,
    double? scrollX,
    double? scrollY,
    bool? hasScrollPosition,
  }) => ViewState(
    id: id,
    documentKey: documentKey ?? this.documentKey,
    page: page ?? this.page,
    zoom: zoom ?? savedZoom,
    scrollX: scrollX ?? this.scrollX,
    scrollY: scrollY ?? this.scrollY,
    hasScrollPosition: hasScrollPosition ?? this.hasScrollPosition,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'doc': documentKey,
    'page': page,
    if (savedZoom != null) 'zoom': savedZoom,
    'sx': scrollX,
    'sy': scrollY,
    if (hasScrollPosition) 'hasScrollPosition': true,
  };

  static ViewState fromJson(Map<String, Object?> j) => ViewState(
    id: j['id']! as String,
    documentKey: j['doc']! as String,
    page: (j['page'] as num?)?.toInt() ?? 0,
    zoom: (j['zoom'] as num?)?.toDouble(),
    scrollX: (j['sx'] as num?)?.toDouble() ?? 0,
    scrollY: (j['sy'] as num?)?.toDouble() ?? 0,
    hasScrollPosition: j['hasScrollPosition'] == true,
  );
}

enum SplitAxis { horizontal, vertical }

/// ペイン木のノード。葉はタブ群、内部ノードは 2 分割。
sealed class PaneNode {
  const PaneNode(this.id);
  final String id;
  Map<String, Object?> toJson();

  static PaneNode fromJson(Map<String, Object?> j) {
    switch (j['type']) {
      case 'tabs':
        return TabGroup(
          id: j['id']! as String,
          tabs: [
            for (final t in j['tabs']! as List)
              ViewState.fromJson((t as Map).cast<String, Object?>()),
          ],
          activeIndex: (j['active'] as num?)?.toInt() ?? 0,
        );
      case 'split':
        final children = j['children']! as List;
        return Split(
          id: j['id']! as String,
          axis: j['axis'] == 'v' ? SplitAxis.vertical : SplitAxis.horizontal,
          ratio: (j['ratio'] as num?)?.toDouble() ?? 0.5,
          first: PaneNode.fromJson(
            (children[0] as Map).cast<String, Object?>(),
          ),
          second: PaneNode.fromJson(
            (children[1] as Map).cast<String, Object?>(),
          ),
        );
      default:
        throw FormatException('unknown pane type: ${j['type']}');
    }
  }
}

class TabGroup extends PaneNode {
  const TabGroup({
    required String id,
    this.tabs = const [],
    this.activeIndex = 0,
  }) : super(id);
  final List<ViewState> tabs;
  final int activeIndex;

  ViewState? get active =>
      tabs.isEmpty ? null : tabs[activeIndex.clamp(0, tabs.length - 1)];

  TabGroup copyWith({List<ViewState>? tabs, int? activeIndex}) {
    final t = tabs ?? this.tabs;
    final a = activeIndex ?? this.activeIndex;
    return TabGroup(
      id: id,
      tabs: t,
      activeIndex: t.isEmpty ? 0 : a.clamp(0, t.length - 1),
    );
  }

  @override
  Map<String, Object?> toJson() => {
    'type': 'tabs',
    'id': id,
    'active': activeIndex,
    'tabs': [for (final t in tabs) t.toJson()],
  };
}

class Split extends PaneNode {
  const Split({
    required String id,
    required this.axis,
    required this.first,
    required this.second,
    this.ratio = 0.5,
  }) : super(id);
  final SplitAxis axis;
  final double ratio;
  final PaneNode first;
  final PaneNode second;

  @override
  Map<String, Object?> toJson() => {
    'type': 'split',
    'id': id,
    'axis': axis == SplitAxis.vertical ? 'v' : 'h',
    'ratio': ratio,
    'children': [first.toJson(), second.toJson()],
  };
}

/// アプリ内フローティングウィンドウ。中身は 1 つのタブ群。
class FloatingWindow {
  const FloatingWindow({
    required this.group,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.minimized = false,
  });
  final TabGroup group;
  final double x, y, width, height;
  final bool minimized;

  FloatingWindow copyWith({
    TabGroup? group,
    double? x,
    double? y,
    double? width,
    double? height,
    bool? minimized,
  }) => FloatingWindow(
    group: group ?? this.group,
    x: x ?? this.x,
    y: y ?? this.y,
    width: width ?? this.width,
    height: height ?? this.height,
    minimized: minimized ?? this.minimized,
  );

  Map<String, Object?> toJson() => {
    'group': group.toJson(),
    'x': x,
    'y': y,
    'w': width,
    'h': height,
    'min': minimized,
  };

  static FloatingWindow fromJson(Map<String, Object?> j) => FloatingWindow(
    group: PaneNode.fromJson(
      (j['group']! as Map).cast<String, Object?>(),
    ) as TabGroup,
    x: (j['x'] as num).toDouble(),
    y: (j['y'] as num).toDouble(),
    width: (j['w'] as num).toDouble(),
    height: (j['h'] as num).toDouble(),
    minimized: j['min'] == true,
  );
}

/// ID 生成器（テストで差し替え可能）。
typedef IdGen = String Function();

IdGen counterIdGen([String prefix = 'n']) {
  var i = 0;
  return () => '$prefix${i++}';
}

/// ワークスペース全体。タブ数・分割数・フローティング数に人為的な上限は設けない（D-003）。
class Workspace {
  const Workspace({
    required this.root,
    this.floats = const [],
    required this.focusedGroupId,
  });

  factory Workspace.empty(IdGen ids) {
    final g = TabGroup(id: ids());
    return Workspace(root: g, focusedGroupId: g.id);
  }

  final PaneNode root;
  final List<FloatingWindow> floats;
  final String focusedGroupId;

  /// 全タブ群（ペイン木＋フローティング）。
  Iterable<TabGroup> get allGroups sync* {
    yield* _groupsIn(root);
    for (final f in floats) {
      yield f.group;
    }
  }

  /// 全ビュー。
  Iterable<ViewState> get allViews => allGroups.expand((g) => g.tabs);

  Iterable<String> get nodeIds sync* {
    yield* _nodeIds(root);
    for (final window in floats) {
      yield window.group.id;
    }
  }

  static Iterable<String> _nodeIds(PaneNode node) sync* {
    yield node.id;
    if (node is Split) {
      yield* _nodeIds(node.first);
      yield* _nodeIds(node.second);
    }
  }

  /// 開いている文書キー（DocumentSession を保持すべき集合）。
  Set<String> get openDocumentKeys => {for (final v in allViews) v.documentKey};

  /// 表示中（各タブ群のアクティブタブ。最小化フローティングを除く）のビュー。
  /// これ以外は休眠対象（タイル解放）。
  Set<String> get visibleViewIds => {
    for (final g in _groupsIn(root))
      if (g.active != null) g.active!.id,
    for (final f in floats)
      if (!f.minimized && f.group.active != null) f.group.active!.id,
  };

  TabGroup? groupById(String id) {
    for (final g in allGroups) {
      if (g.id == id) return g;
    }
    return null;
  }

  // ---- 操作 ----

  /// フォーカス中のタブ群に文書を新しいタブとして開く。
  Workspace openDocument(
    String documentKey,
    IdGen ids, {
    int page = 0,
    double? zoom,
  }) {
    final view = ViewState(
      id: ids(),
      documentKey: documentKey,
      page: page,
      zoom: zoom,
    );
    return _updateGroup(
      focusedGroupId,
      (g) => g.copyWith(tabs: [...g.tabs, view], activeIndex: g.tabs.length),
    );
  }

  /// 複数ファイルを一括で開く（先頭から順にタブを追加し、最後を表示）。
  Workspace openDocuments(Iterable<String> keys, IdGen ids) {
    var w = this;
    for (final k in keys) {
      w = w.openDocument(k, ids);
    }
    return w;
  }

  Workspace activateTab(String groupId, int index) => _updateGroup(
    groupId,
    (g) => g.copyWith(activeIndex: index),
  ).copyWith(focusedGroupId: groupId);

  Workspace updateView(String viewId, ViewState Function(ViewState) f) =>
      mapViews((view) => view.id == viewId ? f(view) : view);

  Workspace mapViews(ViewState Function(ViewState) f) {
    TabGroup upd(TabGroup g) => g.copyWith(tabs: g.tabs.map(f).toList());
    return Workspace(
      root: _mapGroups(root, upd),
      floats: [for (final fl in floats) fl.copyWith(group: upd(fl.group))],
      focusedGroupId: focusedGroupId,
    );
  }

  /// タブを閉じる。空になった分割ペインは畳む。空のフローティングは閉じる。
  Workspace closeView(String viewId) {
    TabGroup upd(TabGroup g) {
      final idx = g.tabs.indexWhere((t) => t.id == viewId);
      if (idx < 0) return g;
      final tabs = [...g.tabs]..removeAt(idx);
      final active = idx < g.activeIndex || g.activeIndex >= tabs.length
          ? g.activeIndex - 1
          : g.activeIndex;
      return g.copyWith(tabs: tabs, activeIndex: math.max(0, active));
    }

    final newRoot =
        _collapseEmpty(_mapGroups(root, upd)) ??
        TabGroup(id: _firstGroupId(root));
    final newFloats = <FloatingWindow>[];
    for (final f in floats) {
      final g = upd(f.group);
      // このタブを閉じた結果空になったフローティングだけを閉じる（元から空のものは残す）
      if (g.tabs.isEmpty && f.group.tabs.isNotEmpty) continue;
      newFloats.add(f.copyWith(group: g));
    }
    final w = Workspace(
      root: newRoot,
      floats: newFloats,
      focusedGroupId: focusedGroupId,
    );
    return w.groupById(focusedGroupId) == null
        ? w.copyWith(focusedGroupId: _firstGroupId(newRoot))
        : w;
  }

  /// フォーカス中のタブ群を分割し、新しい側に `documentKey`（省略時は同じ文書）を開く。
  /// 同一PDFの別ページ表示はこれで実現する（DocumentSession は共有される）。
  Workspace splitFocused(
    SplitAxis axis,
    IdGen ids, {
    String? documentKey,
    int? page,
  }) {
    final g = groupById(focusedGroupId);
    if (g == null) return this;
    final key = documentKey ?? g.active?.documentKey;
    final newGroup = TabGroup(
      id: ids(),
      tabs: key == null
          ? const []
          : [
              ViewState(
                id: ids(),
                documentKey: key,
                page: page ?? g.active?.page ?? 0,
              ),
            ],
    );
    final splitId = ids();
    PaneNode replace(PaneNode n) => switch (n) {
      TabGroup() when n.id == g.id => Split(
        id: splitId,
        axis: axis,
        first: n,
        second: newGroup,
      ),
      TabGroup() => n,
      Split() => Split(
        id: n.id,
        axis: n.axis,
        ratio: n.ratio,
        first: replace(n.first),
        second: replace(n.second),
      ),
    };
    if (floats.any((f) => f.group.id == g.id)) {
      // フローティング内は分割しない（新しいフローティングとして開く）
      return addFloating(
        newGroup.tabs.isEmpty ? null : newGroup.tabs.first.documentKey,
        ids,
      );
    }
    return Workspace(
      root: replace(root),
      floats: floats,
      focusedGroupId: newGroup.id,
    );
  }

  Workspace setSplitRatio(String splitId, double ratio) {
    PaneNode f(PaneNode n) => switch (n) {
      TabGroup() => n,
      Split() => Split(
        id: n.id,
        axis: n.axis,
        ratio: n.id == splitId ? ratio.clamp(0.1, 0.9) : n.ratio,
        first: f(n.first),
        second: f(n.second),
      ),
    };
    return copyWith(root: f(root));
  }

  /// フローティングウィンドウを追加する。
  Workspace addFloating(
    String? documentKey,
    IdGen ids, {
    double x = 40,
    double y = 40,
    double width = 360,
    double height = 480,
  }) {
    final group = TabGroup(
      id: ids(),
      tabs: documentKey == null
          ? const []
          : [ViewState(id: ids(), documentKey: documentKey)],
    );
    final offset = floats.length * 24.0;
    return Workspace(
      root: root,
      floats: [
        ...floats,
        FloatingWindow(
          group: group,
          x: x + offset,
          y: y + offset,
          width: width,
          height: height,
        ),
      ],
      focusedGroupId: group.id,
    );
  }

  Workspace updateFloating(
    String groupId,
    FloatingWindow Function(FloatingWindow) f,
  ) => copyWith(
    floats: [for (final fl in floats) fl.group.id == groupId ? f(fl) : fl],
  );

  /// フローティングを最前面へ（リスト末尾が最前面）。
  Workspace bringToFront(String groupId) {
    final i = floats.indexWhere((f) => f.group.id == groupId);
    if (i < 0) return this;
    final l = [...floats];
    final f = l.removeAt(i);
    return Workspace(root: root, floats: [...l, f], focusedGroupId: groupId);
  }

  /// タブを別のタブ群へ移動する。
  Workspace moveView(String viewId, String toGroupId, {int? index}) {
    ViewState? moving;
    for (final v in allViews) {
      if (v.id == viewId) moving = v;
    }
    if (moving == null || groupById(toGroupId) == null) return this;
    final removed = closeView(viewId);
    if (removed.groupById(toGroupId) == null) return removed;
    final m = moving;
    return removed
        ._updateGroup(toGroupId, (g) {
          final i = (index ?? g.tabs.length).clamp(0, g.tabs.length);
          final tabs = [...g.tabs]..insert(i, m);
          return g.copyWith(tabs: tabs, activeIndex: i);
        })
        .copyWith(focusedGroupId: toGroupId);
  }

  Workspace copyWith({
    PaneNode? root,
    List<FloatingWindow>? floats,
    String? focusedGroupId,
  }) => Workspace(
    root: root ?? this.root,
    floats: floats ?? this.floats,
    focusedGroupId: focusedGroupId ?? this.focusedGroupId,
  );

  Map<String, Object?> toJson() => {
    'v': 1,
    'root': root.toJson(),
    'floats': [for (final f in floats) f.toJson()],
    'focus': focusedGroupId,
  };

  static Workspace fromJson(Map<String, Object?> j) {
    if (j['v'] != 1) {
      throw FormatException('unsupported workspace version: ${j['v']}');
    }
    return Workspace(
      root: PaneNode.fromJson((j['root']! as Map).cast<String, Object?>()),
      floats: [
        for (final f in (j['floats'] as List? ?? const []))
          FloatingWindow.fromJson((f as Map).cast<String, Object?>()),
      ],
      focusedGroupId: j['focus']! as String,
    );
  }

  // ---- 内部 ----

  Workspace _updateGroup(String groupId, TabGroup Function(TabGroup) f) {
    TabGroup upd(TabGroup g) => g.id == groupId ? f(g) : g;
    return Workspace(
      root: _mapGroups(root, upd),
      floats: [for (final fl in floats) fl.copyWith(group: upd(fl.group))],
      focusedGroupId: focusedGroupId,
    );
  }

  static Iterable<TabGroup> _groupsIn(PaneNode n) sync* {
    switch (n) {
      case TabGroup():
        yield n;
      case Split():
        yield* _groupsIn(n.first);
        yield* _groupsIn(n.second);
    }
  }

  static PaneNode _mapGroups(PaneNode n, TabGroup Function(TabGroup) f) =>
      switch (n) {
        TabGroup() => f(n),
        Split() => Split(
          id: n.id,
          axis: n.axis,
          ratio: n.ratio,
          first: _mapGroups(n.first, f),
          second: _mapGroups(n.second, f),
        ),
      };

  /// 空のタブ群を持つ分割を畳む。全体が空なら null。
  static PaneNode? _collapseEmpty(PaneNode n) {
    switch (n) {
      case TabGroup():
        return n.tabs.isEmpty ? null : n;
      case Split():
        final a = _collapseEmpty(n.first);
        final b = _collapseEmpty(n.second);
        if (a == null) return b;
        if (b == null) return a;
        return Split(
          id: n.id,
          axis: n.axis,
          ratio: n.ratio,
          first: a,
          second: b,
        );
    }
  }

  static String _firstGroupId(PaneNode n) => _groupsIn(n).first.id;
}
