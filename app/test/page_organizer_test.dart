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
          onSaveAs: (options) async => saved = options.name,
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

  test('validates page number and watermark dialog inputs', () {
    final numberSettings = parsePageNumberInput(
      format: '- {n} -',
      position: 'top_right',
      fontSizeText: '14',
      marginText: '20',
      startNumberText: '3',
    );
    expect(numberSettings.format, '- {n} -');
    expect(numberSettings.position, 'top_right');
    expect(numberSettings.fontSizePt, 14.0);
    expect(numberSettings.marginPt, 20.0);
    expect(numberSettings.startNumber, 3);

    expect(
      () => parsePageNumberInput(
        format: 'invalid',
        position: 'bottom_center',
        fontSizeText: '12',
        marginText: '24',
        startNumberText: '1',
      ),
      throwsFormatException,
    );
    expect(
      () => parsePageNumberInput(
        format: '{n}',
        position: 'center',
        fontSizeText: '12',
        marginText: '24',
        startNumberText: '1',
      ),
      throwsFormatException,
    );
    expect(
      () => parsePageNumberInput(
        format: '{n}',
        position: 'bottom_center',
        fontSizeText: '0',
        marginText: '24',
        startNumberText: '1',
      ),
      throwsFormatException,
    );
    expect(
      () => parsePageNumberInput(
        format: '{n}',
        position: 'bottom_center',
        fontSizeText: '12',
        marginText: '-5',
        startNumberText: '1',
      ),
      throwsFormatException,
    );
    expect(
      () => parsePageNumberInput(
        format: '{n}',
        position: 'bottom_center',
        fontSizeText: '12',
        marginText: '24',
        startNumberText: '0',
      ),
      throwsFormatException,
    );

    final watermarkSettings = parseWatermarkInput(
      text: '社外秘',
      fontSizeText: '42',
      colorR: 0.5,
      colorG: 0.5,
      colorB: 0.5,
      opacityPercentText: '30',
      angleText: '-45',
      position: 'tiled',
    );
    expect(watermarkSettings.text, '社外秘');
    expect(watermarkSettings.fontSizePt, 42.0);
    expect(watermarkSettings.opacity, closeTo(0.3, 1e-9));
    expect(watermarkSettings.angleDeg, -45.0);
    expect(watermarkSettings.position, 'tiled');

    expect(
      () => parseWatermarkInput(
        text: '   ',
        fontSizeText: '48',
        colorR: 0.5,
        colorG: 0.5,
        colorB: 0.5,
        opacityPercentText: '25',
        angleText: '45',
        position: 'center',
      ),
      throwsFormatException,
    );
    expect(
      () => parseWatermarkInput(
        text: 'DRAFT',
        fontSizeText: '48',
        colorR: 0.5,
        colorG: 0.5,
        colorB: 0.5,
        opacityPercentText: '150',
        angleText: '45',
        position: 'center',
      ),
      throwsFormatException,
    );
    expect(
      () => parseWatermarkInput(
        text: 'DRAFT',
        fontSizeText: '48',
        colorR: 0.5,
        colorG: 0.5,
        colorB: 0.5,
        opacityPercentText: '25',
        angleText: '500',
        position: 'center',
      ),
      throwsFormatException,
    );
    expect(
      () => parseWatermarkInput(
        text: 'DRAFT',
        fontSizeText: '48',
        colorR: 0.5,
        colorG: 0.5,
        colorB: 0.5,
        opacityPercentText: '25',
        angleText: '45',
        position: 'unknown',
      ),
      throwsFormatException,
    );
  });

  testWidgets(
    'adds page numbers and watermark via menu with validation and undo',
    (tester) async {
      final history = PageHistory(3);
      await tester.pumpWidget(
        MaterialApp(
          home: PageOrganizer(
            title: 'test.pdf',
            history: history,
            thumbnail: (_) => const SizedBox.shrink(),
            onSaveAs: (_) async {},
            onExtract: (_, _) async {},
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

      // With no selection, page numbers apply to all pages after validation passes.
      await menu('ページ番号…');
      await tester.enterText(
        find.byKey(const ValueKey('page-number-start')),
        '0',
      );
      await tap(find.widgetWithText(FilledButton, '適用'));
      expect(find.text('開始番号は 1 以上の整数を入力してください。'), findsOneWidget);
      expect(history.edits, isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('page-number-start')),
        '2',
      );
      await tap(find.widgetWithText(FilledButton, '適用'));
      expect(history.edits, hasLength(1));
      expect(history.edits.last.kind, PageEditKind.pageNumbers);
      expect(history.edits.last.indices, [0, 1, 2]);
      expect(history.edits.last.pageNumbers?.startNumber, 2);

      // Select page 1 and apply watermark; empty text must be rejected first.
      await tap(find.byKey(const ValueKey('organizer-page-1')));
      await menu('透かし…');
      await tap(find.widgetWithText(FilledButton, '適用'));
      expect(find.text('透かしの文字を入力してください。'), findsOneWidget);
      expect(history.edits, hasLength(1));

      await tester.enterText(
        find.byKey(const ValueKey('watermark-text')),
        '社外秘',
      );
      await tester.enterText(
        find.byKey(const ValueKey('watermark-opacity')),
        '150',
      );
      await tap(find.widgetWithText(FilledButton, '適用'));
      expect(find.text('不透明度は 0〜100 の数値で入力してください。'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('watermark-opacity')),
        '30',
      );
      await tap(find.widgetWithText(FilledButton, '適用'));
      expect(history.edits, hasLength(2));
      expect(history.edits.last.kind, PageEditKind.textWatermark);
      expect(history.edits.last.indices, [1]);
      expect(history.edits.last.watermark?.text, '社外秘');
      expect(history.edits.last.watermark?.opacity, closeTo(0.3, 1e-9));

      // Undo / Redo via toolbar buttons.
      await tap(iconButton('元に戻す'));
      expect(history.edits, hasLength(1));
      expect(history.edits.single.kind, PageEditKind.pageNumbers);
      await tap(iconButton('やり直す'));
      expect(history.edits, hasLength(2));
      expect(history.edits.last.kind, PageEditKind.textWatermark);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
