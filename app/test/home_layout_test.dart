import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/home/home_layout.dart';

void main() {
  test('defaults are simple', () {
    expect(HomeLayout.defaults.items, [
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
        .add(HomeItemType.historyCalendar)
        .add(HomeItemType.favorites, at: 0);
    expect(l.items, [
      HomeItemType.favorites,
      HomeItemType.openFiles,
      HomeItemType.folders,
      HomeItemType.recentFiles,
      HomeItemType.historyCalendar,
    ]);
    l = l.add(HomeItemType.favorites); // 重複追加しない
    expect(l.items.length, 5);
    l = l.move(0, l.items.length); // 先頭を末尾へ（ReorderableListView 規約）
    expect(l.items.last, HomeItemType.favorites);
    l = l.remove(HomeItemType.recentFiles);
    expect(l.items, isNot(contains(HomeItemType.recentFiles)));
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
