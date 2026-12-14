import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/conversion/image_export_dialog.dart';
import 'package:pdf_no_app/conversion/image_pdf_page.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/file_access.dart';

class _ImagePicker implements ImagePickerApi {
  @override
  Future<List<PickedImage>> pickImages() async => [
    for (final name in ['一枚目', '二枚目', '三枚目']) PickedImage(name, Uint8List(1)),
  ];
}

void main() {
  const timeout = Timeout(Duration(seconds: 60));

  testWidgets('選択した画像の順序、削除、回転と余白を作成処理へ渡す', (tester) async {
    List<String>? names;
    List<int>? rotation;
    PickedDocument? output;
    double? margin;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              output = await pickAndCreateImagePdf(
                context,
                _ImagePicker(),
                build: (images, turns, options, cancelled, progress) async {
                  names = images.map((image) => image.displayName).toList();
                  rotation = turns.toList();
                  margin = options.margin;
                  expect(cancelled(), isFalse);
                  return const PickedDocument(
                    documentKey: 'file:///result.pdf',
                    displayName: 'result.pdf',
                  );
                },
              );
            },
            child: const Text('選択'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('選択'));
    await tester.pumpAndSettle();

    tester
        .widget<ReorderableListView>(find.byType(ReorderableListView))
        .onReorderItem!(1, 0);
    await tester.pump();
    await tester.tap(find.byTooltip('右に90°回転').first);
    await tester.tap(find.byTooltip('削除').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), '-1');
    await tester.tap(find.text('作成'));
    await tester.pump();
    expect(find.text('余白は0〜200 ptで指定してください。'), findsOneWidget);
    expect(names, isNull);

    await tester.enterText(find.byType(TextField), '24');
    await tester.tap(find.text('作成'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(names, ['二枚目', '一枚目']);
    expect(rotation, [1, 0]);
    expect(margin, 24);
    expect(output?.displayName, 'result.pdf');
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('画像の処理枚数を表示し、キャンセル時は仕上げずに破棄する', (tester) async {
    final images = await _ImagePicker().pickImages();
    final secondImage = Completer<void>();
    var adds = 0;
    var finishes = 0;
    var disposals = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ImagePdfPage(
          images: images,
          create: (images, turns, options, cancelled, progress) async {
            final bytes = await encodeImagePdf(
              images,
              turns,
              options,
              cancelled,
              progress,
              begin: (_) async => (
                add: (_, _) async {
                  if (++adds == 2) await secondImage.future;
                },
                finish: () async {
                  finishes++;
                  return Uint8List(0);
                },
                dispose: () => disposals++,
              ),
            );
            expect(bytes, isNull);
            return null;
          },
        ),
      ),
    );
    await tester.tap(find.text('作成'));
    await tester.pump();
    expect(find.text('1 / 3 枚'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      1 / 3,
    );
    await tester.tap(find.text('キャンセル'));
    await tester.pump();
    secondImage.complete();
    await tester.pumpAndSettle();
    expect(adds, 2);
    expect(finishes, 0);
    expect(disposals, 1);
    expect(find.text('作成'), findsOneWidget);
  }, timeout: timeout);

  test('最後の画像の処理直後にキャンセルしても仕上げない', () async {
    final images = [(await _ImagePicker().pickImages()).first];
    var cancelled = false;
    var disposed = false;
    final result = await encodeImagePdf(
      images,
      Uint8List(1),
      const ImagePdfOptions('fit', 'auto', 0, 'contain'),
      () => cancelled,
      (completed) {
        expect(completed, 1);
        cancelled = true;
      },
      begin: (_) async => (
        add: (_, _) async {},
        finish: () async => throw StateError('キャンセル後に finish が呼ばれました'),
        dispose: () {
          disposed = true;
        },
      ),
    );
    expect(result, isNull);
    expect(disposed, isTrue);
  });

  testWidgets('キャンセル後に削除できなかった書き出し先を表示する', (tester) async {
    const path = '/library/画像の書き出し-123';
    final renamed = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ImageExportDialog(
            pageCount: 1,
            currentPage: 1,
            export: (_, _, job) async {
              await renamed.future;
              expect(job.cancelled, isTrue);
              await deleteCancelledImageExport(path, () async {
                throw const FileSystemException('access denied', path);
              });
              return null;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('書き出す'));
    await tester.pump();
    await tester.tap(find.text('キャンセル'));
    renamed.complete();
    await tester.pumpAndSettle();
    expect(
      find.textContaining('キャンセル後に書き出し先を削除できませんでした。', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining(path, findRichText: true), findsOneWidget);
  }, timeout: timeout);

  testWidgets('PNGの指定ページを設定したDPIで書き出し、保存先を表示する', (tester) async {
    List<int>? pages;
    int? dpi;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ImageExportDialog(
            pageCount: 3,
            currentPage: 2,
            export: (selection, resolution, job) async {
              pages = selection;
              dpi = resolution;
              job.pageSaved();
              return '/library/images';
            },
          ),
        ),
      ),
    );
    expect(find.text('PNG'), findsOneWidget);
    await tester.tap(find.text('ページ 2'));
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '書き出す'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('ページ 1'));
    await tester.tap(find.text('150'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('300').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('書き出す'));
    await tester.pump();
    expect(pages, [1]);
    expect(dpi, 300);
    expect(
      find.textContaining('/library/images', findRichText: true),
      findsOneWidget,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));
}
