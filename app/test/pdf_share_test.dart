import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/l10n/app_localizations_ja.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/print/pdf_printer.dart';
import 'package:pdf_no_app/share/pdf_sharer.dart';
import 'package:pdf_no_app/ui/reader_toolbar.dart';

Uint8List _samplePdf({String extraTrailer = ''}) {
  const streamText = 'BT /F1 18 Tf 20 300 Td (Shareable) Tj ET\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] '
        '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ${streamText.length} >>\nstream\n${streamText}endstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length);
    pdf.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R $extraTrailer>>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}

class _FakeReader extends ChangeNotifier implements ReaderActions {
  @override
  int page = 1;

  @override
  int pageCount = 3;

  @override
  Future<void> goToPage(int page) async {}

  @override
  bool get hasMatches => false;

  @override
  String matchCount(AppLocalizations l10n) => '0件';

  @override
  void search(String query) {}

  @override
  Future<void> moveMatch({required bool forward}) async {}

  @override
  Future<List<ReaderOutlineEntry>> loadOutline() async => const [];

  @override
  Widget thumbnail(int page) => Text('$page');
}

class _RecordedShare {
  const _RecordedShare({
    required this.bytes,
    required this.filename,
    required this.bounds,
  });

  final Uint8List bytes;
  final String filename;
  final Rect? bounds;
}

class _FakePdfSharer implements PdfSharer {
  _FakePdfSharer({this.onShare});

  final Future<bool> Function(Uint8List bytes, String filename, Rect? bounds)?
  onShare;
  final calls = <_RecordedShare>[];

  @override
  Future<bool> sharePdf({
    required Uint8List bytes,
    required String filename,
    Rect? bounds,
  }) async {
    calls.add(_RecordedShare(bytes: bytes, filename: filename, bounds: bounds));
    if (onShare != null) {
      return onShare!(bytes, filename, bounds);
    }
    return true;
  }
}

void main() {
  group('normalizeShareFilename', () {
    test('ensures .pdf extension for display names', () {
      expect(normalizeShareFilename('report.pdf'), 'report.pdf');
      expect(normalizeShareFilename('企画書'), '企画書.pdf');
      expect(normalizeShareFilename('REPORT.PDF'), 'REPORT.pdf');
      expect(normalizeShareFilename('  資料 2026  '), '資料 2026.pdf');
      expect(normalizeShareFilename('file .pdf'), 'file.pdf');
    });

    test('strips path separators and control characters', () {
      expect(
        normalizeShareFilename('dir/sub\\file\n\r\t\x00\x1f\x7f\x85name'),
        'dirsubfilename.pdf',
      );
      expect(normalizeShareFilename('2026/04 報告書.pdf'), '202604 報告書.pdf');
    });

    test('falls back to document.pdf when nothing valid remains', () {
      expect(normalizeShareFilename(''), 'document.pdf');
      expect(normalizeShareFilename('   \n\t/\\  '), 'document.pdf');
      expect(normalizeShareFilename('.pdf'), 'document.pdf');
      expect(normalizeShareFilename('..'), 'document.pdf');
      expect(normalizeShareFilename('../.pdf'), 'document.pdf');
    });
  });

  group('PdfShareService', () {
    test(
      'reads bytes via FileAccessApi, normalizes name, and closes handle',
      () async {
        final directory = await Directory.systemTemp.createTemp('share-read-');
        addTearDown(() => directory.delete(recursive: true));
        final pdf = _samplePdf();
        final file = File('${directory.path}/doc.pdf');
        await file.writeAsBytes(pdf);

        final access = FakeFileAccess()..files[file.path] = pdf;
        final sharer = _FakePdfSharer();
        final service = PdfShareService(sharer: sharer);

        final status = await service.shareDocument(
          ShareDocumentSource.fromFileAccess(
            fileAccess: access,
            documentKey: file.uri.toString(),
            name: '提案書/第1版',
          ),
        );

        expect(status, PdfShareStatus.shared);
        expect(access.openHandles, isEmpty);
        expect(sharer.calls, hasLength(1));
        expect(sharer.calls.single.bytes, pdf);
        expect(sharer.calls.single.filename, '提案書第1版.pdf');
      },
    );

    test('rejects empty and unreadable PDFs before calling sharer', () async {
      final sharer = _FakePdfSharer();
      final service = PdfShareService(sharer: sharer);

      await expectLater(
        service.shareBytes(bytes: Uint8List(0), filename: 'empty.pdf'),
        throwsA(
          isA<PdfShareException>().having(
            (e) => e.reason,
            'reason',
            PdfShareFailureReason.empty,
          ),
        ),
      );
      await expectLater(
        service.shareBytes(
          bytes: Uint8List.fromList(utf8.encode('not a pdf')),
          filename: 'broken.pdf',
        ),
        throwsA(
          isA<PdfShareException>().having(
            (e) => e.reason,
            'reason',
            PdfShareFailureReason.unreadable,
          ),
        ),
      );
      expect(sharer.calls, isEmpty);
    });

    test(
      'maps file access and platform share errors to user messages',
      () async {
        final valid = _samplePdf();

        final readService = PdfShareService(sharer: _FakePdfSharer());
        await expectLater(
          readService.shareDocument(
            ShareDocumentSource(
              name: 'revoked.pdf',
              loadBytes: () async =>
                  throw PlatformException(code: 'permission_lost'),
            ),
          ),
          throwsA(
            isA<PdfShareException>().having(
              (e) => e.reason,
              'reason',
              PdfShareFailureReason.fileAccessDenied,
            ),
          ),
        );
        await expectLater(
          readService.shareDocument(
            ShareDocumentSource(
              name: 'missing.pdf',
              loadBytes: () async => throw const FileSystemException(
                'missing',
                '',
                OSError('', 2),
              ),
            ),
          ),
          throwsA(
            isA<PdfShareException>().having(
              (e) => e.reason,
              'reason',
              PdfShareFailureReason.fileNotFound,
            ),
          ),
        );
        await expectLater(
          readService.shareDocument(
            ShareDocumentSource(
              name: 'huge.pdf',
              loadBytes: () async => throw const PdfPrintException(
                PdfPrintFailureReason.fileTooLarge,
              ),
            ),
          ),
          throwsA(
            isA<PdfShareException>()
                .having(
                  (e) => e.reason,
                  'reason',
                  PdfShareFailureReason.fileTooLarge,
                )
                .having(
                  (e) => e.userMessage(AppLocalizationsJa()),
                  'userMessage',
                  'PDFのサイズが大きすぎるため共有できません。ページを分割してからお試しください。',
                ),
          ),
        );

        final unavailable = PdfShareService(
          sharer: _FakePdfSharer(
            onShare: (_, _, _) async => throw MissingPluginException(),
          ),
        );
        await expectLater(
          unavailable.shareBytes(bytes: valid, filename: 'a.pdf'),
          throwsA(
            isA<PdfShareException>().having(
              (e) => e.reason,
              'reason',
              PdfShareFailureReason.unavailable,
            ),
          ),
        );

        final failed = PdfShareService(
          sharer: _FakePdfSharer(
            onShare: (_, _, _) async =>
                throw PlatformException(code: 'share_failed'),
          ),
        );
        await expectLater(
          failed.shareBytes(bytes: valid, filename: 'a.pdf'),
          throwsA(
            isA<PdfShareException>().having(
              (e) => e.reason,
              'reason',
              PdfShareFailureReason.failed,
            ),
          ),
        );
      },
    );
  });

  group('ReaderToolbar share menu', () {
    late _FakeReader reader;

    setUp(() {
      reader = _FakeReader();
    });

    Future<void> pumpToolbar(
      WidgetTester tester, {
      ShareDocumentSource? shareDocument,
      PdfSharer? sharer,
    }) => tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ReaderToolbar(
            reader: reader,
            shareDocument: shareDocument,
            shareService: PdfShareService(
              sharer: sharer ?? const PrintingPdfSharer(),
            ),
          ),
        ),
      ),
    );

    Future<void> openMenu(WidgetTester tester) async {
      await tester.tap(find.byTooltip('リーダーメニュー'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'shares active document bytes and normalized filename via fake sharer',
      (tester) async {
        final pdfBytes = _samplePdf();
        final sharer = _FakePdfSharer();

        await pumpToolbar(
          tester,
          shareDocument: ShareDocumentSource(
            name: '2026/04 報告書',
            loadBytes: () async => pdfBytes,
          ),
          sharer: sharer,
        );

        await openMenu(tester);
        expect(find.byIcon(Icons.ios_share), findsOneWidget);
        expect(find.text('共有'), findsOneWidget);

        await tester.tap(find.text('共有'));
        await tester.pumpAndSettle();

        expect(sharer.calls, hasLength(1));
        expect(sharer.calls.single.bytes, pdfBytes);
        expect(sharer.calls.single.filename, '202604 報告書.pdf');
        expect(sharer.calls.single.bounds, isNotNull);
        expect(find.byType(SnackBar), findsNothing);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );

    testWidgets(
      'does not show an error SnackBar when share sheet is cancelled',
      (tester) async {
        final sharer = _FakePdfSharer(onShare: (_, _, _) async => false);

        await pumpToolbar(
          tester,
          shareDocument: ShareDocumentSource(
            name: 'report.pdf',
            loadBytes: () async => _samplePdf(),
          ),
          sharer: sharer,
        );

        await openMenu(tester);
        await tester.tap(find.text('共有'));
        await tester.pumpAndSettle();

        expect(sharer.calls, hasLength(1));
        expect(find.byType(SnackBar), findsNothing);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );

    testWidgets(
      'confirms before sharing password-protected PDF and respects cancel',
      (tester) async {
        final encryptedBytes = _samplePdf(extraTrailer: '/Encrypt 6 0 R ');
        final sharer = _FakePdfSharer();
        var loadCalls = 0;

        await pumpToolbar(
          tester,
          shareDocument: ShareDocumentSource(
            name: '秘密の資料',
            isPasswordProtected: true,
            loadBytes: () async {
              loadCalls++;
              return encryptedBytes;
            },
          ),
          sharer: sharer,
        );

        // Cancel confirmation dialog: should not load or share.
        await openMenu(tester);
        await tester.tap(find.text('共有'));
        await tester.pumpAndSettle();

        expect(find.text('パスワード付きPDFを共有しますか？'), findsOneWidget);
        expect(find.textContaining('暗号化された状態'), findsOneWidget);
        expect(find.textContaining('パスワードが必要'), findsOneWidget);

        await tester.tap(find.text('キャンセル'));
        await tester.pumpAndSettle();

        expect(loadCalls, 0);
        expect(sharer.calls, isEmpty);

        // Confirm dialog: should share encrypted bytes as-is.
        await openMenu(tester);
        await tester.tap(find.text('共有'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('共有する'));
        await tester.pumpAndSettle();

        expect(loadCalls, 1);
        expect(sharer.calls, hasLength(1));
        expect(sharer.calls.single.bytes, encryptedBytes);
        expect(sharer.calls.single.filename, '秘密の資料.pdf');
        expect(find.byType(SnackBar), findsNothing);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );

    testWidgets(
      'confirms when encrypted PDF is detected from bytes even if flag is false',
      (tester) async {
        final encryptedBytes = _samplePdf(extraTrailer: '/Encrypt 6 0 R ');
        final sharer = _FakePdfSharer();

        await pumpToolbar(
          tester,
          shareDocument: ShareDocumentSource(
            name: 'locked.pdf',
            loadBytes: () async => encryptedBytes,
          ),
          sharer: sharer,
        );

        await openMenu(tester);
        await tester.tap(find.text('共有'));
        await tester.pumpAndSettle();

        expect(find.text('パスワード付きPDFを共有しますか？'), findsOneWidget);
        expect(sharer.calls, isEmpty);

        await tester.tap(find.text('共有する'));
        await tester.pumpAndSettle();

        expect(sharer.calls, hasLength(1));
        expect(sharer.calls.single.bytes, encryptedBytes);
        expect(sharer.calls.single.filename, 'locked.pdf');
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );

    testWidgets(
      'shows SnackBar when loading PDF fails without calling sharer',
      (tester) async {
        final sharer = _FakePdfSharer();

        await pumpToolbar(
          tester,
          shareDocument: ShareDocumentSource(
            name: 'revoked.pdf',
            loadBytes: () async =>
                throw PlatformException(code: 'permission_lost'),
          ),
          sharer: sharer,
        );

        await openMenu(tester);
        await tester.tap(find.text('共有'));
        await tester.pumpAndSettle();

        expect(sharer.calls, isEmpty);
        expect(find.text('PDFにアクセスできません。ファイルを選び直してください。'), findsOneWidget);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );

    testWidgets('クラウド取得待ちはダウンロードを案内する', (tester) async {
      final sharer = _FakePdfSharer();
      await pumpToolbar(
        tester,
        shareDocument: ShareDocumentSource(
          name: 'cloud.pdf',
          loadBytes: () async =>
              throw PlatformException(code: 'download_required'),
        ),
        sharer: sharer,
      );
      await openMenu(tester);
      await tester.tap(find.text('共有'));
      await tester.pumpAndSettle();
      expect(sharer.calls, isEmpty);
      expect(find.textContaining('クラウドからPDFをダウンロード'), findsOneWidget);
    });

    testWidgets('shows SnackBar when sharer fails', (tester) async {
      final sharer = _FakePdfSharer(
        onShare: (_, _, _) async =>
            throw PlatformException(code: 'share_failed'),
      );

      await pumpToolbar(
        tester,
        shareDocument: ShareDocumentSource(
          name: 'report.pdf',
          loadBytes: () async => _samplePdf(),
        ),
        sharer: sharer,
      );

      await openMenu(tester);
      await tester.tap(find.text('共有'));
      await tester.pumpAndSettle();

      expect(sharer.calls, hasLength(1));
      expect(find.text('PDFを共有できませんでした。'), findsOneWidget);
    }, timeout: const Timeout(Duration(seconds: 60)));

    testWidgets(
      'disables menu while sharing is in progress to prevent double-tap',
      (tester) async {
        final shareCompleter = Completer<bool>();
        final sharer = _FakePdfSharer(
          onShare: (_, _, _) => shareCompleter.future,
        );

        await pumpToolbar(
          tester,
          shareDocument: ShareDocumentSource(
            name: 'slow.pdf',
            loadBytes: () async => _samplePdf(),
          ),
          sharer: sharer,
        );

        await openMenu(tester);
        await tester.tap(find.text('共有'));
        await tester.pumpAndSettle();

        expect(sharer.calls, hasLength(1));

        // While sharing is pending, tapping the menu button does not open it.
        await tester.tap(find.byTooltip('リーダーメニュー'));
        await tester.pumpAndSettle();
        expect(find.text('共有'), findsNothing);
        expect(sharer.calls, hasLength(1));

        shareCompleter.complete(true);
        await tester.pumpAndSettle();

        // Once completed, the menu can be opened again.
        await openMenu(tester);
        expect(find.text('共有'), findsOneWidget);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  });
}
