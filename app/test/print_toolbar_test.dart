import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/print/pdf_printer.dart';
import 'package:pdf_no_app/ui/reader_toolbar.dart';

const _printingChannel = MethodChannel('net.nfet.printing');
const _codec = StandardMethodCodec();

Uint8List _samplePdf({String extraTrailer = ''}) {
  const streamText = 'BT /F1 18 Tf 20 300 Td (Printable) Tj ET\n';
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

Future<dynamic> _simulateNativeCallback(
  WidgetTester tester,
  String method,
  Map<String, Object?> arguments,
) async {
  final encoded = _codec.encodeMethodCall(MethodCall(method, arguments));
  final completer = Completer<ByteData?>();
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _printingChannel.name,
    encoded,
    completer.complete,
  );
  final response = await completer.future;
  if (response == null) return null;
  return _codec.decodeEnvelope(response);
}

void main() {
  late _FakeReader reader;

  setUp(() {
    reader = _FakeReader();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_printingChannel, null);
  });

  Future<void> pumpToolbar(
    WidgetTester tester, {
    PrintDocumentSource? printDocument,
  }) => tester.pumpWidget(
    MaterialApp(
      locale: Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ReaderToolbar(reader: reader, printDocument: printDocument),
      ),
    ),
  );

  Future<void> tapPrintMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('リーダーメニュー'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('印刷'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'prints active document bytes through mocked printing method channel',
    (tester) async {
      final pdfBytes = _samplePdf();
      final printCalls = <MethodCall>[];
      Uint8List? layoutBytes;

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _printingChannel,
        (call) async {
          printCalls.add(call);
          if (call.method == 'printPdf') {
            final args = (call.arguments as Map).cast<Object?, Object?>();
            final jobId = args['job'] as int;
            scheduleMicrotask(() {
              unawaited(() async {
                final result = await _simulateNativeCallback(
                  tester,
                  'onLayout',
                  {
                    'job': jobId,
                    'width': args['width'],
                    'height': args['height'],
                    'marginLeft': args['marginLeft'],
                    'marginTop': args['marginTop'],
                    'marginRight': args['marginRight'],
                    'marginBottom': args['marginBottom'],
                  },
                );
                layoutBytes = result as Uint8List?;
                await _simulateNativeCallback(tester, 'onCompleted', {
                  'job': jobId,
                  'completed': true,
                  'error': null,
                });
              }());
            });
            return 1;
          }
          return null;
        },
      );

      await pumpToolbar(
        tester,
        printDocument: PrintDocumentSource(
          name: 'report.pdf',
          loadBytes: () async => pdfBytes,
        ),
      );

      await tapPrintMenu(tester);

      expect(printCalls, hasLength(1));
      expect(printCalls.single.method, 'printPdf');
      final sentArgs = (printCalls.single.arguments as Map)
          .cast<Object?, Object?>();
      expect(sentArgs['name'], 'report.pdf');
      expect(sentArgs['dynamic'], isFalse);
      expect(layoutBytes, pdfBytes);
      expect(find.byType(SnackBar), findsNothing);
    },
  );

  testWidgets(
    'does not show an error SnackBar when print dialog is cancelled',
    (tester) async {
      final pdfBytes = _samplePdf();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _printingChannel,
        (call) async {
          if (call.method == 'printPdf') {
            final args = (call.arguments as Map).cast<Object?, Object?>();
            final jobId = args['job'] as int;
            scheduleMicrotask(() {
              unawaited(
                _simulateNativeCallback(tester, 'onCompleted', {
                  'job': jobId,
                  'completed': false,
                  'error': null,
                }),
              );
            });
            return 1;
          }
          return null;
        },
      );

      await pumpToolbar(
        tester,
        printDocument: PrintDocumentSource(
          name: 'report.pdf',
          loadBytes: () async => pdfBytes,
        ),
      );

      await tapPrintMenu(tester);
      expect(find.byType(SnackBar), findsNothing);
    },
  );

  testWidgets(
    'shows SnackBar reason for password-protected PDF without calling channel',
    (tester) async {
      var channelCalled = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _printingChannel,
        (call) async {
          channelCalled = true;
          return null;
        },
      );

      await pumpToolbar(
        tester,
        printDocument: PrintDocumentSource(
          name: 'locked.pdf',
          loadBytes: () async => _samplePdf(extraTrailer: '/Encrypt 6 0 R '),
        ),
      );

      await tapPrintMenu(tester);

      expect(channelCalled, isFalse);
      expect(find.text('パスワードで保護された PDF は編集できません（閲覧のみ対応）'), findsOneWidget);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  testWidgets(
    'shows SnackBar reason for unreadable PDF without calling channel',
    (tester) async {
      var channelCalled = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _printingChannel,
        (call) async {
          channelCalled = true;
          return null;
        },
      );

      await pumpToolbar(
        tester,
        printDocument: PrintDocumentSource(
          name: 'broken.pdf',
          loadBytes: () async => Uint8List.fromList(utf8.encode('not a pdf')),
        ),
      );

      await tapPrintMenu(tester);

      expect(channelCalled, isFalse);
      expect(find.text('PDFを読み込めないため印刷できません。'), findsOneWidget);
    },
  );

  testWidgets('shows SnackBar reason for empty PDF data', (tester) async {
    var channelCalled = false;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _printingChannel,
      (call) async {
        channelCalled = true;
        return null;
      },
    );

    await pumpToolbar(
      tester,
      printDocument: PrintDocumentSource(
        name: 'empty.pdf',
        loadBytes: () async => Uint8List(0),
      ),
    );

    await tapPrintMenu(tester);

    expect(channelCalled, isFalse);
    expect(find.text('PDFデータが空のため印刷できません。'), findsOneWidget);
  });

  testWidgets(
    'shows SnackBar reason when native print engine reports failure',
    (tester) async {
      final pdfBytes = _samplePdf();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _printingChannel,
        (call) async {
          if (call.method == 'printPdf') {
            final args = (call.arguments as Map).cast<Object?, Object?>();
            final jobId = args['job'] as int;
            scheduleMicrotask(() {
              unawaited(
                _simulateNativeCallback(tester, 'onCompleted', {
                  'job': jobId,
                  'completed': false,
                  'error': 'Unable to load the PDF document',
                }),
              );
            });
            return 1;
          }
          return null;
        },
      );

      await pumpToolbar(
        tester,
        printDocument: PrintDocumentSource(
          name: 'broken_stream.pdf',
          loadBytes: () async => pdfBytes,
        ),
      );

      await tapPrintMenu(tester);
      expect(find.text('PDFを読み込めないため印刷できません。'), findsOneWidget);
    },
  );

  testWidgets('shows SnackBar reason when document access fails', (
    tester,
  ) async {
    await pumpToolbar(
      tester,
      printDocument: PrintDocumentSource(
        name: 'revoked.pdf',
        loadBytes: () async => throw PlatformException(code: 'permission_lost'),
      ),
    );

    await tapPrintMenu(tester);
    expect(
      find.text('ファイルへのアクセス権限がないため印刷できません。PDFを選び直してください。'),
      findsOneWidget,
    );
  });

  testWidgets(
    'shows SnackBar reason when unknown-size document exceeds read limit',
    (tester) async {
      var channelCalled = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _printingChannel,
        (call) async {
          channelCalled = true;
          return null;
        },
      );

      await pumpToolbar(
        tester,
        printDocument: PrintDocumentSource(
          name: 'oversized_stream.pdf',
          loadBytes: () async =>
              throw const PdfPrintException(PdfPrintFailureReason.fileTooLarge),
        ),
      );

      await tapPrintMenu(tester);
      expect(channelCalled, isFalse);
      expect(find.text('PDFのサイズが大きすぎるため印刷できません。'), findsOneWidget);
    },
  );

  testWidgets('disables menu while a print request is in progress', (
    tester,
  ) async {
    final bytesCompleter = Completer<Uint8List>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _printingChannel,
      (call) async {
        if (call.method == 'printPdf') {
          final args = (call.arguments as Map).cast<Object?, Object?>();
          final jobId = args['job'] as int;
          scheduleMicrotask(() {
            unawaited(
              _simulateNativeCallback(tester, 'onCompleted', {
                'job': jobId,
                'completed': true,
                'error': null,
              }),
            );
          });
          return 1;
        }
        return null;
      },
    );

    await pumpToolbar(
      tester,
      printDocument: PrintDocumentSource(
        name: 'slow.pdf',
        loadBytes: () => bytesCompleter.future,
      ),
    );

    await tester.tap(find.byTooltip('リーダーメニュー'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('印刷'));
    await tester.pumpAndSettle();

    // While printing is pending, tapping the menu button does not open the menu.
    await tester.tap(find.byTooltip('リーダーメニュー'));
    await tester.pumpAndSettle();
    expect(find.text('印刷'), findsNothing);

    bytesCompleter.complete(_samplePdf());
    await tester.pumpAndSettle();

    // Once completed, the menu can be opened again.
    await tester.tap(find.byTooltip('リーダーメニュー'));
    await tester.pumpAndSettle();
    expect(find.text('印刷'), findsOneWidget);
  });

  testWidgets('hides menu when no printDocument is provided', (tester) async {
    await pumpToolbar(tester);
    expect(find.byTooltip('リーダーメニュー'), findsNothing);
  });
}
