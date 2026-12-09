import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/bookmarks/bookmark_repository.dart';
import 'package:pdf_no_app/bookmarks/bookmarks_page.dart';
import 'package:pdf_no_app/bookmarks/in_memory_bookmark_repository.dart';

void main() {
  testWidgets('all bookmarks are ordered and open the selected page', (
    tester,
  ) async {
    final repository = InMemoryBookmarkRepository();
    await repository.add(docKey: 'a', page: 1, name: '先のしおり', createdMs: 100);
    await repository.add(docKey: 'b', page: 9, name: '後のしおり', createdMs: 100);
    Bookmark? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: BookmarksPage(
          repository: repository,
          onOpen: (bookmark) async => opened = bookmark,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('後のしおり')).dy,
      lessThan(tester.getTopLeft(find.text('先のしおり')).dy),
    );
    await tester.tap(find.text('後のしおり'));
    await tester.pumpAndSettle();
    expect(opened?.docKey, 'b');
    expect(opened?.page, 9);
  });

  testWidgets('document list supports rename and confirmed deletion', (
    tester,
  ) async {
    final repository = InMemoryBookmarkRepository();
    await repository.add(docKey: 'a', page: 3, name: 'しおり A', createdMs: 1);
    await repository.add(docKey: 'b', page: 8, name: 'しおり B', createdMs: 2);
    await tester.pumpWidget(
      MaterialApp(
        home: BookmarksPage(
          repository: repository,
          docKey: 'a',
          onOpen: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('しおり A'), findsOneWidget);
    expect(find.text('しおり B'), findsNothing);

    Future<void> selectAction(String label) async {
      await tester.tap(find.byTooltip('しおりの操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await selectAction('名前を変更');
    expect(find.text('しおり A'), findsWidgets);
    await tester.enterText(find.byType(TextFormField), '改名後');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('改名後'), findsOneWidget);
    expect((await repository.list(docKey: 'a')).single.page, 3);

    await selectAction('削除');
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(find.text('改名後'), findsOneWidget);

    await selectAction('削除');
    await tester.tap(find.text('削除'));
    await tester.pumpAndSettle();
    expect(find.text('しおりがありません'), findsOneWidget);
    expect((await repository.list()).single.docKey, 'b');
  });
}
