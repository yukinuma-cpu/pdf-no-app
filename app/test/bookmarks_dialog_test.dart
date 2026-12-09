import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/bookmarks/bookmark_dialog.dart';
import 'package:pdf_no_app/bookmarks/in_memory_bookmark_repository.dart';

void main() {
  testWidgets('add dialog defaults to the page and persists a valid name', (
    tester,
  ) async {
    final repository = InMemoryBookmarkRepository();
    final now = DateTime.utc(2026, 12, 10);
    int? savedId;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                savedId = await showAddBookmarkDialog(
                  context: context,
                  repository: repository,
                  docKey: 'report',
                  page: 7,
                  clock: () => now,
                );
              },
              child: const Text('追加'),
            ),
          ),
        ),
      ),
    );

    Future<void> open() async {
      await tester.tap(find.text('追加'));
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.text('p.7'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(await repository.list(), isEmpty);

    await open();
    await tester.enterText(find.byType(TextFormField), '   ');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('名前を入力してください。'), findsOneWidget);
    expect(await repository.list(), isEmpty);

    await tester.enterText(
      find.byType(TextFormField),
      List.filled(257, '界').join(),
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('名前は256文字以内で入力してください。'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), '  報告書  ');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('しおりを追加'), findsNothing);
    final bookmark = (await repository.list(docKey: 'report')).single;
    expect(bookmark.id, savedId);
    expect(bookmark.page, 7);
    expect(bookmark.name, '報告書');
    expect(bookmark.createdMs, now.millisecondsSinceEpoch);
  });
}
