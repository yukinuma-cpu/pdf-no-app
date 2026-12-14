import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/conversion/blank_pdf_dialog.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/file_access.dart';

const _entry = Key('open-blank-pdf');
const _pages = Key('blank-pdf-pages');
const _width = Key('blank-pdf-width');
const _height = Key('blank-pdf-height');
const _document = PickedDocument(
  documentKey: 'file:///library/blank.pdf',
  displayName: '白紙.pdf',
);

Future<void> _openDialog(WidgetTester tester, BlankPdfBuilder create) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.3)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            key: _entry,
            onPressed: () async {
              final result = await chooseAndCreateBlankPdf(
                context,
                create: create,
              );
              if (result != null && context.mounted) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(result.displayName)));
              }
            },
            child: const Text('開く'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(_entry));
  await tester.pumpAndSettle();
}

Future<void> _select(WidgetTester tester, String current, String next) async {
  await tester.tap(find.text(current));
  await tester.pumpAndSettle();
  await tester.tap(find.text(next).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('不正なページ数とカスタム寸法では作成しない', (tester) async {
    var calls = 0;
    await _openDialog(tester, (_, _) async {
      calls++;
      return _document;
    });

    final submit = find.widgetWithText(FilledButton, '作成');
    for (final invalid in ['', '0', '1001', '1.5']) {
      await tester.enterText(find.byKey(_pages), invalid);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(find.text('1〜1000の整数を入力してください。'), findsOneWidget);
    }
    await tester.enterText(find.byKey(_pages), '1');
    await _select(tester, 'A4', 'カスタム');
    await tester.enterText(find.byKey(_width), 'NaN');
    await tester.enterText(find.byKey(_height), '-1');
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text('1〜5080 mmで入力してください。'), findsNWidgets(2));
    expect(calls, 0);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(calls, 0);
  });

  testWidgets('320×480・文字1.3倍でカスタム横向きの作成を呼び出す', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final calls = <(Size, int)>[];
    await _openDialog(tester, (size, pages) async {
      calls.add((size, pages));
      return _document;
    });
    await _select(tester, 'A4', 'カスタム');
    await _select(tester, '縦', '横');

    for (final (key, value) in [
      (_width, '100'),
      (_height, '150'),
      (_pages, '3'),
    ]) {
      final field = find.byKey(key);
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
    await tester.tap(find.widgetWithText(FilledButton, '作成'));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    final (size, pages) = calls.single;
    expect(size.width, closeTo(150 * 72 / 25.4, 0.0001));
    expect(size.height, closeTo(100 * 72 / 25.4, 0.0001));
    expect(pages, 3);
    expect(find.text('白紙.pdf'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
