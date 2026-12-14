import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/ui/pdf_password.dart';
import 'package:pdfrx/pdfrx.dart';

class _Document extends Fake implements PdfDocument {}

const _dialogTitle = 'PDFのパスワードを入力';

Future<PdfDocument> _openProtected(
  String path,
  PdfPasswordProvider provider,
) async {
  while (await provider() != 'test1234') {}
  return _Document();
}

Future<void> _mount(
  WidgetTester tester,
  ViewerPassword password, {
  OpenViewerPdf openPdf = _openProtected,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              try {
                await password.open(
                  'fixture.pdf',
                  openPdf: openPdf,
                  prompt: (incorrect) =>
                      showPdfPasswordDialog(context, incorrect: incorrect),
                );
                if (context.mounted) {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: Text('PDFを表示')),
                    ),
                  );
                }
              } on ViewerPasswordCancelled {
                // The workspace closes the cancelled tab and returns home.
              }
            },
            child: const Text('PDFを選ぶ'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('PDFを選ぶ'));
  await _advance(tester);
}

Future<void> _advance(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  testWidgets('masks input, retries a wrong password and opens the PDF', (
    tester,
  ) async {
    await _mount(tester, ViewerPassword());
    expect(find.text(_dialogTitle), findsOneWidget);
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'パスワードを表示',
      ),
    );
    await tester.pump();
    expect(tester.widget<TextField>(field).obscureText, isFalse);

    final submit = find.widgetWithText(FilledButton, '開く');
    await tester.enterText(field, 'incorrect');
    await tester.tap(submit);
    await _advance(tester);
    expect(find.text('パスワードが違います'), findsOneWidget);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(field, 'test1234');
    await tester.tap(submit);
    await _advance(tester);
    expect(find.text('PDFを表示'), findsOneWidget);
    expect(find.text(_dialogTitle), findsNothing);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('cancels the open without showing the PDF', (tester) async {
    await _mount(tester, ViewerPassword());
    await tester.tap(find.text('キャンセル'));
    await _advance(tester);
    expect(find.text(_dialogTitle), findsNothing);
    expect(find.text('PDFを表示'), findsNothing);
    expect(find.text('PDFを選ぶ'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('reuses the accepted password until the document closes', (
    tester,
  ) async {
    final password = ViewerPassword();
    await _mount(tester, password);
    await tester.enterText(find.byType(TextField), 'test1234');
    await tester.tap(find.widgetWithText(FilledButton, '開く'));
    await _advance(tester);
    expect(find.text('PDFを表示'), findsOneWidget);
    Navigator.of(tester.element(find.text('PDFを表示'))).pop();
    await _advance(tester);
    await tester.tap(find.text('PDFを選ぶ'));
    await _advance(tester);
    expect(find.text('PDFを表示'), findsOneWidget);
    expect(find.text(_dialogTitle), findsNothing);

    password.close();
    await tester.pumpWidget(const SizedBox.shrink());
    await _mount(tester, ViewerPassword());
    expect(find.text(_dialogTitle), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('opens without a dialog when the engine accepts empty input', (
    tester,
  ) async {
    await _mount(
      tester,
      ViewerPassword(),
      openPdf: (_, _) async => _Document(),
    );
    expect(find.text('PDFを表示'), findsOneWidget);
    expect(find.text(_dialogTitle), findsNothing);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
