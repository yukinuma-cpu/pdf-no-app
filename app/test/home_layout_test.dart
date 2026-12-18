import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/home/home_layout.dart';

void main() {
  test('defaults are simple', () {
    expect(HomeLayout.defaults.items, [
      HomeItemType.workspaces,
      HomeItemType.openFiles,
      HomeItemType.folders,
      HomeItemType.recentFiles,
    ]);
    expect(
      HomeLayout.defaults.available,
      isNot(contains(HomeItemType.openFiles)),
    );
  });

  test('add, remove, move', () {
    var l = HomeLayout.defaults
        .add(HomeItemType.mergePdfs)
        .add(HomeItemType.createBlankPdf, at: 0);
    expect(l.items, [
      HomeItemType.createBlankPdf,
      HomeItemType.workspaces,
      HomeItemType.openFiles,
      HomeItemType.folders,
      HomeItemType.recentFiles,
      HomeItemType.mergePdfs,
    ]);
    l = l.add(HomeItemType.createBlankPdf); // 重複追加しない
    expect(l.items.length, 6);
    l = l.move(0, l.items.length); // 先頭を末尾へ（ReorderableListView 規約）
    expect(l.items.last, HomeItemType.createBlankPdf);
    l = l.remove(HomeItemType.recentFiles);
    expect(l.items, isNot(contains(HomeItemType.recentFiles)));
  });

  test('only the unchanged legacy default gains the workspace box', () {
    final old = ['openFiles', 'folders', 'recentFiles'];
    expect(
      HomeLayout.fromJson(old, legacy: true).items,
      HomeLayout.defaults.items,
    );
    expect(HomeLayout.fromJson(old).toJson(), old);
    expect(
      HomeLayout.fromJson([
        ...old,
        'favorites',
        'historyCalendar',
        'historyTimeline',
      ], legacy: true).toJson(),
      old,
    );
  });

  test('open item cannot be removed', () {
    expect(
      HomeLayout.defaults.remove(HomeItemType.openFiles).items,
      contains(HomeItemType.openFiles),
    );
  });

  test('json round trip ignores unknown and restores open', () {
    final l = HomeLayout.fromJson([
      'recentFiles',
      'unknownFuture',
      'recentFiles',
      'mergePdfs',
    ]);
    expect(l.items, [
      HomeItemType.openFiles,
      HomeItemType.recentFiles,
      HomeItemType.mergePdfs,
    ]);
    expect(HomeLayout.fromJson(l.toJson()).items, l.items);
  });
}
