import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/editor/page_history.dart';
import 'package:pdf_no_app/editor/page_organizer.dart';

void main() {
  testWidgets('selects, rotates, deletes, undoes, inserts and extracts', (
    tester,
  ) async {
    final history = PageHistory(3);
    List<int>? extracted;
    String? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: PageOrganizer(
          title: 'test.pdf',
          history: history,
          thumbnail: (_) => const SizedBox.shrink(),
          onSaveAs: (name) async => saved = name,
          onExtract: (pages, name) async => extracted = pages,
        ),
      ),
    );

    Future<void> frame() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> button(String label) async {
      await tester.tap(find.byTooltip(label));
      await frame();
    }

    await tester.tap(find.byKey(const ValueKey('organizer-page-0')));
    await tester.tap(find.byKey(const ValueKey('organizer-page-1')));
    await tester.pump();
    expect(find.text('3 ページ · 2 選択'), findsOneWidget);

    await button('右に回転');
    expect(history.pages.map((page) => page.turns), [1, 1, 0]);
    await button('削除');
    expect(find.text('2 ページを削除しますか？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '削除'));
    await frame();
    expect(find.text('1 ページ · 0 選択'), findsOneWidget);
    await button('元に戻す');
    expect(history.pages, hasLength(3));
    await button('やり直す');
    expect(history.pages, hasLength(1));
    await button('白紙を挿入');
    expect(find.text('2 ページ\n白紙'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('organizer-page-3')));
    await tester.pump();
    await button('選択ページを抽出');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await frame();
    expect(extracted, [1]);

    await button('保存');
    expect(find.text('上書き保存'), findsNothing);
    await tester.tap(find.text('別名保存'));
    await frame();
    await tester.enterText(find.byType(TextFormField), 'copy.pdf');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await frame();
    expect(saved, 'copy.pdf');
  });
}
