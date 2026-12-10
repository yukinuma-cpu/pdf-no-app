import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/editor/page_edit_dialogs.dart';
import 'package:pdf_no_app/editor/page_history.dart';
import 'package:pdf_no_app/editor/page_organizer.dart';
import 'package:pdf_no_app/editor/page_ranges.dart';

Finder iconButton(String label) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == label,
);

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
      await tester.tap(
        label == '保存' ? find.byTooltip(label) : iconButton(label),
      );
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
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('replays page actions and exports a split', (tester) async {
    final history = PageHistory(3);
    List<PageRange>? exported;
    await tester.pumpWidget(
      MaterialApp(
        home: PageOrganizer(
          title: 'test.pdf',
          history: history,
          thumbnail: (_) => const SizedBox.shrink(),
          onSaveAs: (_) async {},
          onExtract: (_, _) async {},
          onSplit: (ranges, _) async {
            exported = ranges;
          },
          onCrop: (context, _) => askPageCrop(
            context,
            const Size(100, 200),
            const ColoredBox(color: Colors.white),
          ),
        ),
      ),
    );

    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> menu(String label) async {
      await tap(find.byTooltip('ページ操作'));
      await tap(find.text(label));
    }

    await tap(find.byKey(const ValueKey('organizer-page-0')));
    await menu('複製');
    expect(history.pages.map((page) => page.original), [0, 0, 1, 2]);
    await tap(iconButton('元に戻す'));
    expect(history.pages, hasLength(3));
    await tap(iconButton('やり直す'));
    expect(history.pages, hasLength(4));

    await menu('トリミング…');
    await tester.drag(
      find.byKey(const ValueKey((true, true))),
      const Offset(20, 20),
    );
    await tester.pump();
    await tap(find.widgetWithText(FilledButton, '適用'));
    expect(history.edits.last.crop!.left, greaterThan(5));
    expect(history.edits.last.crop!.top, greaterThan(10));
    await tap(iconButton('元に戻す'));
    expect(history.edits.last.kind, PageEditKind.duplicate);

    await menu('ページサイズ…');
    await tap(find.widgetWithText(FilledButton, '適用'));
    expect(history.edits.last.size?.widthPt, closeTo(595.28, 0.01));
    await tap(iconButton('元に戻す'));
    expect(history.edits.last.kind, PageEditKind.duplicate);

    await menu('分割…');
    await tester.enterText(find.byType(TextFormField), '1-2, 3-4');
    await tap(find.widgetWithText(FilledButton, '次へ'));
    await tap(find.widgetWithText(FilledButton, '保存'));
    expect(exported, [(start: 0, end: 2), (start: 2, end: 4)]);
    expect(history.edits.single.kind, PageEditKind.duplicate);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
