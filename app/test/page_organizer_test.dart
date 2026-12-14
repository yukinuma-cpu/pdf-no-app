import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/editor/edit_autosave.dart';
import 'package:pdf_no_app/editor/page_edit_dialogs.dart';
import 'package:pdf_no_app/editor/page_edit_flow.dart';
import 'package:pdf_no_app/editor/page_history.dart';
import 'package:pdf_no_app/editor/page_organizer.dart';
import 'package:pdf_no_app/editor/page_ranges.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/src/rust/api/editor_api.dart';

Finder iconButton(String label) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == label,
);

void main() {
  for (final split in [false, true]) {
    testWidgets('warns before naming an ${split ? 'split' : 'extract'}', (
      tester,
    ) async {
      final inspected = <List<int>>[];
      var saved = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PageOrganizer(
            title: 'test.pdf',
            history: PageHistory(3),
            thumbnail: (_) => const SizedBox.shrink(),
            onSaveAs: (_) async {},
            onExtract: (_, _) async => saved++,
            onSplit: (_, _) async => saved++,
            inspectExport: (pages) async {
              inspected.add(pages);
              return [
                OmittedPageAnnotation(subtype: 'Widget', count: 1),
                OmittedPageAnnotation(subtype: 'Ink', count: 2),
              ];
            },
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> start() async {
        if (split) {
          await tap(find.byTooltip('ページ操作'));
          await tap(find.text('分割…'));
          await tester.enterText(find.byType(TextFormField), '2, 2-3');
          await tap(find.widgetWithText(FilledButton, '次へ'));
        } else {
          await tap(iconButton('選択ページを抽出'));
        }
        expect(find.textContaining('フォーム欄（入力値を含む） 1 件'), findsOneWidget);
        expect(find.textContaining('手書き注釈（手書き署名を含む） 2 件'), findsOneWidget);
        expect(find.text('ファイル名'), findsNothing);
      }

      if (!split) {
        await tap(find.byKey(const ValueKey('organizer-page-1')));
      }
      await start();
      await tap(find.text('キャンセル'));
      expect(find.text('ファイル名'), findsNothing);
      expect(saved, 0);
      await start();
      await tap(find.widgetWithText(FilledButton, '続行'));
      expect(find.text('ファイル名'), findsOneWidget);
      await tap(find.widgetWithText(FilledButton, '保存'));
      expect(saved, 1);
      final expected = split ? [1, 2] : [1];
      expect(inspected, [expected, expected]);
    });
  }

  for (final exit in ['Android', 'iOS', 'AppBar', 'save', 'clean', 'removed']) {
    testWidgets('organizer exit: $exit', (tester) async {
      final dir = Directory.systemTemp.createTempSync('organizer-exit-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final draft = File('${dir.path}/snapshot.pdf');
      final tracker = EditAutosave(
        save: () async => draft.writeAsStringSync('working copy'),
        clear: () async => draft.deleteSync(),
        onError: () => fail('Autosave failed'),
      );
      final history = PageHistory(2)..onEdited = tracker.changed;
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          navigatorKey: navigator,
          theme: ThemeData(
            platform: exit == 'iOS'
                ? TargetPlatform.iOS
                : TargetPlatform.android,
          ),
          home: const Scaffold(),
        ),
      );
      final route = MaterialPageRoute<Object>(
        builder: (context) => PageOrganizer(
          title: 'test.pdf',
          history: history,
          thumbnail: (_) => const SizedBox.shrink(),
          onSaveAs: (_) async {
            Navigator.pop(context, (history: history, copy: null));
          },
          onExtract: (_, _) async {},
        ),
      );
      final result = navigator.currentState!.push(route);
      final closed = result.then((outcome) async {
        await route.completed;
        await tracker.close(
          clear: shouldClearEditDraft<OrganizerResult>(outcome),
        );
      });
      await tester.pumpAndSettle();
      if (exit != 'clean') {
        await tester.tap(iconButton('白紙を挿入'));
        await tester.pumpAndSettle();
        await tracker.flush();
        expect(draft.existsSync(), isTrue);
      }

      final confirmation = find.text('変更を破棄しますか？');
      Future<void> back() async {
        switch (exit) {
          case 'Android':
            await tester.binding.handlePopRoute();
          case 'iOS':
            await tester.dragFrom(const Offset(4, 160), const Offset(160, 0));
          default:
            await tester.tap(find.byType(BackButton));
        }
        await tester.pumpAndSettle();
      }

      if (exit == 'removed') {
        navigator.currentState!.removeRoute(route);
        await tester.pumpAndSettle();
      } else if (exit == 'clean') {
        await back();
      } else {
        await back();
        expect(confirmation, findsOneWidget);
        await tester.tap(find.text('キャンセル'));
        await tester.pumpAndSettle();
        expect(confirmation, findsNothing);
        expect(find.byType(PageOrganizer), findsOneWidget);
        expect(draft.existsSync(), isTrue);
        await back();
        expect(confirmation, findsOneWidget);
        final dialog = find.byType(AlertDialog);
        if (exit == 'save') {
          await tester.tap(
            find.descendant(of: dialog, matching: find.text('保存')),
          );
          await tester.pumpAndSettle();
          expect(find.text('ファイル名'), findsOneWidget);
          await tester.tap(find.widgetWithText(FilledButton, '保存'));
        } else {
          await tester.tap(find.text('破棄'));
        }
        await tester.pumpAndSettle();
      }

      expect(find.byType(PageOrganizer), findsNothing);
      expect(confirmation, findsNothing);
      await closed;
      expect(draft.existsSync(), exit == 'removed');
      final outcome = await result;
      if (exit == 'save') {
        expect(outcome, isA<OrganizerResult>());
      } else if (exit == 'clean' || exit == 'removed') {
        expect(outcome, isNull);
      } else {
        expect(outcome, EditExit.discarded);
      }
    });
  }

  testWidgets('selects, rotates, deletes, undoes, inserts and extracts', (
    tester,
  ) async {
    final history = PageHistory(3);
    List<int>? extracted;
    String? saved;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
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
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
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
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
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
