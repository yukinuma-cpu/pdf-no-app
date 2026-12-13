import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/workspace/workspace.dart';

void main() {
  late IdGen ids;
  setUp(() => ids = counterIdGen());

  test('open documents as tabs in focused group', () {
    var w = Workspace.empty(ids);
    w = w.openDocuments(['a.pdf', 'b.pdf', 'c.pdf'], ids);
    final g = w.groupById(w.focusedGroupId)!;
    expect(g.tabs.map((t) => t.documentKey), ['a.pdf', 'b.pdf', 'c.pdf']);
    expect(g.active!.documentKey, 'c.pdf');
    expect(w.openDocumentKeys, {'a.pdf', 'b.pdf', 'c.pdf'});
  });

  test('split shows same document with independent view state', () {
    var w = Workspace.empty(ids).openDocument('a.pdf', ids);
    final firstView = w.allViews.single;
    w = w.updateView(firstView.id, (v) => v.copyWith(page: 10, zoom: 2));
    w = w.splitFocused(SplitAxis.horizontal, ids, page: 42);
    expect(w.root, isA<Split>());
    final views = w.allViews.toList();
    expect(views.length, 2);
    // 同じ文書 = 同じ DocumentSession キー
    expect(w.openDocumentKeys, {'a.pdf'});
    // 表示状態は独立
    expect(views[0].page, 10);
    expect(views[0].zoom, 2);
    expect(views[1].page, 42);
    expect(views[1].zoom, 1);
    expect(w.visibleViewIds.length, 2);
  });

  test('closing last tab of a split pane collapses the split', () {
    var w = Workspace.empty(ids).openDocument('a.pdf', ids);
    w = w.splitFocused(SplitAxis.vertical, ids, documentKey: 'b.pdf');
    final bView = w.allViews.firstWhere((v) => v.documentKey == 'b.pdf');
    w = w.closeView(bView.id);
    expect(w.root, isA<TabGroup>());
    expect(w.openDocumentKeys, {'a.pdf'});
    expect(w.groupById(w.focusedGroupId), isNotNull);
  });

  test('no artificial limit on tabs, splits or floating windows', () {
    var w = Workspace.empty(ids);
    for (var i = 0; i < 50; i++) {
      w = w.openDocument('doc$i.pdf', ids);
    }
    for (var i = 0; i < 8; i++) {
      w = w.splitFocused(
        i.isEven ? SplitAxis.horizontal : SplitAxis.vertical,
        ids,
      );
    }
    for (var i = 0; i < 10; i++) {
      w = w.addFloating('f$i.pdf', ids);
    }
    expect(w.allViews.length, 50 + 8 + 10);
    expect(w.floats.length, 10);
  });

  test(
    'hidden tabs and minimized floats are not visible (sleep candidates)',
    () {
      var w = Workspace.empty(ids).openDocuments(['a.pdf', 'b.pdf'], ids);
      final root = w.root as TabGroup;
      final hidden = root.tabs.first;
      w = w.updateView(
        hidden.id,
        (view) => view.copyWith(
          page: 7,
          zoom: 2,
          scrollX: -13.5,
          scrollY: 128.25,
          hasScrollPosition: true,
        ),
      );
      w = w.splitFocused(SplitAxis.horizontal, ids);
      final split = w.groupById(w.focusedGroupId)!.active!;
      w = w.addFloating('c.pdf', ids);
      final floatId = w.floats.single.group.id;
      final floating = w.floats.single.group.active!;
      expect(w.visibleViewIds, {root.active!.id, split.id, floating.id});
      w = w.updateFloating(floatId, (f) => f.copyWith(minimized: true));
      expect(w.visibleViewIds, {root.active!.id, split.id});
      // 非表示でも文書は開いたまま（セッションは保持、タイルのみ解放）
      expect(w.openDocumentKeys, {'a.pdf', 'b.pdf', 'c.pdf'});
      w = w.activateTab(root.id, 0);
      expect(w.visibleViewIds, {hidden.id, split.id});
      final restored = w.groupById(root.id)!.active!;
      expect(restored.page, 7);
      expect(restored.zoom, 2);
      expect(restored.scrollX, -13.5);
      expect(restored.scrollY, 128.25);
      expect(restored.hasScrollPosition, isTrue);
      expect(
        w.groupById(root.id)!.tabs.map((view) => view.id),
        root.tabs.map((view) => view.id),
      );
      expect(w.focusedGroupId, root.id);
      w = w.updateFloating(floatId, (f) => f.copyWith(minimized: false));
      expect(w.visibleViewIds, {hidden.id, split.id, floating.id});
    },
  );

  test('move tab between groups and bring floating to front', () {
    var w = Workspace.empty(ids).openDocuments(['a.pdf', 'b.pdf'], ids);
    w = w.addFloating(null, ids);
    w = w.addFloating('x.pdf', ids);
    final emptyFloat = w.floats.first.group.id;
    final bId = w.allViews.firstWhere((v) => v.documentKey == 'b.pdf').id;
    w = w.moveView(bId, emptyFloat);
    expect(w.groupById(emptyFloat)!.tabs.single.documentKey, 'b.pdf');
    w = w.bringToFront(emptyFloat);
    expect(w.floats.last.group.id, emptyFloat);
    expect(w.focusedGroupId, emptyFloat);
  });

  test('closing the only tab in a floating window closes it', () {
    var w = Workspace.empty(ids).addFloating('a.pdf', ids);
    final v = w.floats.single.group.tabs.single;
    w = w.closeView(v.id);
    expect(w.floats, isEmpty);
    expect(w.groupById(w.focusedGroupId), isNotNull);
  });

  test('workspace json round trip (save/restore)', () {
    var w = Workspace.empty(ids).openDocuments(['a.pdf', 'b.pdf'], ids);
    w = w.splitFocused(SplitAxis.horizontal, ids, page: 3);
    w = w.addFloating('c.pdf', ids, x: 10, y: 20);
    final json = jsonEncode(w.toJson());
    final r = Workspace.fromJson(
      (jsonDecode(json) as Map).cast<String, Object?>(),
    );
    expect(jsonEncode(r.toJson()), json);
    expect(r.openDocumentKeys, w.openDocumentKeys);
  });
}
