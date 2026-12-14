import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/editor/pdf_password_protection.dart';
import 'package:pdf_no_app/editor/page_edit_flow.dart';
import 'package:pdf_no_app/editor/pdf_save_options.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';

void main() {
  testWidgets('分割の2件目をキャンセルすると保存済み件数と残りを表示する', (tester) async {
    final attempted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => exportSplitPdfs(
                context,
                ['1.pdf', '2.pdf', '3.pdf'],
                (path) async {
                  attempted.add(path);
                  if (path == '2.pdf') {
                    throw PlatformException(code: 'cancelled');
                  }
                },
              ),
              child: const Text('分割'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('分割'));
    await tester.pumpAndSettle();
    expect(attempted, ['1.pdf', '2.pdf']);
    expect(find.text('3 件中 1 件を書き出しました。残り 2 件です。'), findsOneWidget);
  });

  testWidgets('別名保存でライブラリを選べる', (tester) async {
    PdfSaveOptions? output;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                output = await askPdfSaveOptions(
                  context,
                  'copy.pdf',
                  offerLibrary: true,
                );
              },
              child: const Text('別名で保存'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('別名で保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存先 アプリ内'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存先 ライブラリ').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(output?.destination, PdfSaveDestination.library);
  });

  testWidgets('save without protection explains AES-256 availability', (
    tester,
  ) async {
    PdfSaveOptions? output;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                output = await askPdfSaveOptions(
                  context,
                  'copy.pdf',
                  canProtect: false,
                );
              },
              child: const Text('別名保存'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('別名保存'));
    await tester.pumpAndSettle();
    expect(find.text('この操作では AES-256 でパスワード保護できません。'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(output, (
      name: 'copy.pdf',
      protection: null,
      destination: PdfSaveDestination.app,
    ));
  });

  testWidgets('protection validates both entries and returns selected rights', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    PdfSaveOptions? output;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                output = await askPdfSaveOptions(context, 'copy.pdf');
              },
              child: const Text('別名保存'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('別名保存'));
    await tester.pumpAndSettle();
    expect(find.text('AES-256 でパスワード保護できます。'), findsOneWidget);
    await tester.tap(find.text('パスワードで保護'));
    await tester.pumpAndSettle();
    final first = find.byKey(const ValueKey('protect-password'));
    final confirmation = find.byKey(const ValueKey('protect-confirmation'));
    final save = find.widgetWithText(FilledButton, '保存');

    await tester.enterText(first, '12345');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.textContaining('6文字以上'), findsOneWidget);

    final tooLong = List.filled(43, '日').join();
    await tester.enterText(first, tooLong);
    await tester.enterText(confirmation, tooLong);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.textContaining('127バイト以下'), findsOneWidget);

    await tester.enterText(first, 'longer-PDF-password');
    await tester.enterText(confirmation, 'different');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('パスワードが一致しません。'), findsOneWidget);
    expect(find.text('強度の目安 高'), findsOneWidget);
    expect(find.text('パスワードを忘れると開けません（復元手段はありません）'), findsOneWidget);

    await tester.tap(find.byTooltip('パスワードを表示'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: first, matching: find.byType(EditableText)),
          )
          .obscureText,
      isFalse,
    );
    await tester.enterText(confirmation, 'longer-PDF-password');
    for (final label in ['印刷を許可', 'コピーを許可', '編集を許可']) {
      final tile = find.widgetWithText(CheckboxListTile, label);
      expect(tester.widget<CheckboxListTile>(tile).value, isTrue);
    }
    await tester.tap(find.text('コピーを許可'));
    await tester.tap(find.text('編集を許可'));
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(output?.name, 'copy.pdf');
    expect(output?.protection, (
      password: 'longer-PDF-password',
      print: true,
      copy: false,
      modify: false,
    ));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test(
    'protection passes flat permissions and writes the returned bytes',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'pdf-protection-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = await File('${directory.path}/sample.pdf')
          .writeAsBytes([1, 2]);
      var calls = 0;
      await protectSavedPdf(
        file.path,
        (password: 'example-password', print: false, copy: true, modify: false),
        encrypt:
            ({
              required List<int> input,
              required String userPassword,
              String? ownerPassword,
              required bool print,
              required bool copy,
              required bool modify,
              required bool annotate,
              required bool fillForms,
              required bool extractAccessibility,
              required bool assemble,
              required bool printHigh,
            }) async {
              calls++;
              expect(input, [1, 2]);
              expect(userPassword, 'example-password');
              expect(ownerPassword, isNull);
              expect(
                [
                  print,
                  copy,
                  modify,
                  annotate,
                  fillForms,
                  extractAccessibility,
                  assemble,
                  printHigh,
                ],
                [false, true, false, false, false, true, false, false],
              );
              return Uint8List.fromList([3, 4]);
            },
      );
      expect(calls, 1);
      expect(await file.readAsBytes(), [3, 4]);
    },
  );
}
