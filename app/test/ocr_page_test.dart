import 'package:pdf_no_app/l10n/app_localizations.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/l10n/app_localizations_ja.dart';
import 'package:pdf_no_app/ocr/ocr_adapter.dart';
import 'package:pdf_no_app/ocr/ocr_page.dart';

void main() {
  const ocr = MethodChannel('pdfnoapp/ocr');
  const model = MethodChannel('pdfnoapp/ocr/model');
  const codec = StandardMethodCodec();

  testWidgets('OCRの戻る操作で未保存の結果を保護する', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ocr, (_) async => {'state': 'ready'});
    addTearDown(() => messenger.setMockMethodCallHandler(ocr, null));
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => OcrPage(
                      pageCount: 2,
                      currentPage: 1,
                      recognizePage: (_, _) async =>
                          OcrResult(blocks: const []),
                    ),
                  ),
                ),
                child: const Text('OCRを開く'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('OCRを開く'));
    await tester.pumpAndSettle();
    expect(find.textContaining('表示中のページから'), findsOneWidget);
    await tester.tap(find.text('表示中のページを認識'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('戻る'));
    await tester.pumpAndSettle();
    expect(find.text('結果を破棄しますか？'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(find.text('文字が見つかりませんでした。'), findsOneWidget);
    await tester.tap(find.byTooltip('戻る'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('破棄'));
    await tester.pumpAndSettle();
    expect(find.text('OCRを開く'), findsOneWidget);
  });

  testWidgets(
    'signed PDF can be recognized and copied with saving unavailable',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(ocr, (_) async => {'state': 'ready'});
      addTearDown(() => messenger.setMockMethodCallHandler(ocr, null));
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: OcrPage(
            pageCount: 1,
            currentPage: 1,
            saveRestriction:
                '${AppLocalizationsJa().signedPdfMessage} 検索可能な PDF として保存できません。',
            recognizePage: (_, _) async => OcrResult(
              imageSize: const Size(100, 100),
              blocks: [
                OcrBlock(
                  text: '日本語',
                  confidence: 1,
                  direction: OcrWritingDirection.horizontal,
                  corners: const [
                    Offset(10, 10),
                    Offset(90, 10),
                    Offset(90, 30),
                    Offset(10, 30),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(AppLocalizationsJa().signedPdfMessage),
        findsOneWidget,
      );
      await tester.tap(find.text('表示中のページを認識'));
      await tester.pumpAndSettle();
      expect(find.text('全文をコピー'), findsOneWidget);
      expect(find.text('検索可能な PDF として保存'), findsNothing);
    },
  );

  testWidgets('searchable export reports progress and supports cancellation', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ocr, (_) async => {'state': 'ready'});
    addTearDown(() => messenger.setMockMethodCallHandler(ocr, null));
    final pending = Completer<void>();
    var saves = 0;

    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OcrPage(
          pageCount: 1,
          currentPage: 1,
          recognizePage: (_, _) async => OcrResult(
            imageSize: const Size(100, 100),
            blocks: [
              OcrBlock(
                text: '日本語',
                confidence: 1,
                direction: OcrWritingDirection.horizontal,
                corners: const [
                  Offset(10, 10),
                  Offset(90, 10),
                  Offset(90, 30),
                  Offset(10, 30),
                ],
              ),
            ],
          ),
          saveSearchable: (_, results, job, progress) async {
            expect(results[1]?.text, '日本語');
            progress(1, 1);
            if (++saves == 1) await pending.future;
            job.checkCancelled();
            return '既存のテキストがある 1 ページをスキップしました。';
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('表示中のページを認識'));
    await tester.pumpAndSettle();
    final save = find.text('検索可能な PDF として保存');
    await tester.tap(save);
    await tester.pump();
    expect(find.text('1 / 1 ページを確認中'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('保存をキャンセルしました。'), findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('既存のテキストがある 1 ページをスキップしました。'), findsOneWidget);
  });

  testWidgets('OCR waits for Download, then copies the page and full text', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var ready = false;
    var downloads = 0;
    final recognized = <int>[];
    final clipboard = <String>[];
    messenger.setMockMethodCallHandler(ocr, (call) async {
      switch (call.method) {
        case 'availability':
          return {'state': ready ? 'ready' : 'notDownloaded'};
        case 'recognize':
          final png = call.arguments as Uint8List;
          final page = png.single;
          recognized.add(page);
          return {
            'blocks': [
              {
                'text': '文$page',
                'corners': [],
                'confidence': 1.0,
                'direction': 'unknown',
              },
            ],
          };
      }
      fail('Unexpected method ${call.method}');
    });
    messenger.setMockMethodCallHandler(model, (call) async {
      if (call.method == 'listen') downloads++;
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(ocr, null);
      messenger.setMockMethodCallHandler(model, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OcrPage(
          pageCount: 2,
          currentPage: 2,
          recognizePage: (page, adapter) =>
              adapter.recognize(Uint8List.fromList([page])),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(downloads, 0);
    expect(recognized, isEmpty);
    expect(find.text('表示中のページを認識'), findsNothing);

    await tester.tap(find.text('OCR モデルをダウンロード'));
    await tester.pump();
    expect(downloads, 1);
    ready = true;
    await messenger.handlePlatformMessage(
      model.name,
      codec.encodeSuccessEnvelope({'state': 'ready'}),
      (_) {},
    );
    await messenger.handlePlatformMessage(model.name, null, (_) {});
    await tester.pumpAndSettle();
    await tester.tap(find.text('表示中のページを認識'));
    await tester.pumpAndSettle();
    expect(recognized, [2]);
    expect(find.text('文2'), findsOneWidget);
    await tester.tap(find.text('ページをコピー'));
    await tester.pumpAndSettle();
    expect(clipboard, ['文2']);

    await tester.tap(find.text('全ページを認識'));
    await tester.pumpAndSettle();
    expect(recognized, [2, 1]);
    await tester.tap(find.text('全文をコピー'));
    await tester.pumpAndSettle();
    expect(clipboard, ['文2', '文1\n\n文2']);
  });

  testWidgets('unavailable Play services has an explanation without download', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ocr, (_) async {
      return {'state': 'unavailable', 'reason': 'noPlayServices'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(ocr, null));

    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OcrPage(
          pageCount: 1,
          currentPage: 1,
          recognizePage: (_, _) async =>
              fail('Cannot recognize on this device'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Google Play 開発者サービス'), findsOneWidget);
    expect(find.text('OCR モデルをダウンロード'), findsNothing);
  });

  testWidgets('searchable save passes recognized geometry and blocks repeats', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ocr, (_) async => {'state': 'ready'});
    addTearDown(() => messenger.setMockMethodCallHandler(ocr, null));
    final result = OcrResult(
      imageSize: const Size(100, 200),
      blocks: [
        OcrBlock(
          text: '日本語',
          corners: const [
            Offset(10, 10),
            Offset(50, 10),
            Offset(50, 20),
            Offset(10, 20),
          ],
          direction: OcrWritingDirection.horizontal,
          confidence: 1.0,
        ),
      ],
    );
    final firstSave = Completer<String?>();
    final received = <Map<int, OcrResult>>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OcrPage(
          pageCount: 2,
          currentPage: 2,
          recognizePage: (_, _) async => result,
          saveSearchable: (_, results, _, _) async {
            received.add(results);
            if (received.length == 1) return firstSave.future;
            return null;
          },
        ),
      ),
    );
    final label = find.text('検索可能な PDF として保存');
    await tester.pumpAndSettle();
    expect(label, findsNothing);
    await tester.tap(find.text('表示中のページを認識'));
    await tester.pumpAndSettle();
    await tester.tap(label);
    await tester.pump();
    expect(received, [
      {2: result},
    ]);
    expect(
      tester
          .widget<OutlinedButton>(
            find.ancestor(of: label, matching: find.byType(OutlinedButton)),
          )
          .onPressed,
      isNull,
    );
    firstSave.completeError(StateError('fake write error'));
    await tester.pumpAndSettle();
    expect(find.text('検索可能な PDF を保存できませんでした。'), findsOneWidget);
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(received, [
      {2: result},
      {2: result},
    ]);
    expect(find.text('日本語'), findsOneWidget);
  });
}
