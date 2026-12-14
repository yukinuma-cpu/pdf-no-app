import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/l10n/app_localizations_ja.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/print/pdf_print_validator.dart';
import 'package:pdf_no_app/print/pdf_printer.dart';

Uint8List _buildClassicPdf({
  String bodyText = 'Hello print',
  String extraTrailer = '',
  String prefix = '',
}) {
  final streamText = 'BT /F1 18 Tf 20 300 Td ($bodyText) Tj ET\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] '
        '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ${streamText.length} >>\nstream\n${streamText}endstream',
  ];
  final body = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(body.length);
    body.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = body.length;
  body.write('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    body.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  body.write(
    'trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R $extraTrailer>>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode('$prefix$body'));
}

Uint8List _buildXrefStreamPdf({String extraDict = ''}) {
  final body = StringBuffer(
    '%PDF-1.5\n1 0 obj\n<< /Type /Catalog >>\nendobj\n',
  );
  final xrefOffset = body.length;
  body.write(
    '2 0 obj\n'
    '<< /Type /XRef /Size 3 /W [1 2 1] /Root 1 0 R $extraDict/Length 0 >>\n'
    'stream\nendstream\nendobj\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(body.toString()));
}

class _StubAdapter implements PdfPrintAdapter {
  _StubAdapter(this.handler);

  final Future<bool> Function(Uint8List bytes, String name) handler;
  int calls = 0;

  @override
  Future<bool> printBytes({
    required Uint8List bytes,
    required String documentName,
  }) {
    calls++;
    return handler(bytes, documentName);
  }
}

void main() {
  group('validatePdfForPrint', () {
    test('accepts standard unencrypted PDFs', () {
      expect(validatePdfForPrint(_buildClassicPdf()), isNull);
      expect(
        validatePdfForPrint(_buildClassicPdf(prefix: 'leading-junk\n')),
        isNull,
      );
      expect(validatePdfForPrint(_buildXrefStreamPdf()), isNull);
    });

    test('does not false-positive on /Encrypt in content or nested info', () {
      final withText = _buildClassicPdf(
        bodyText: 'Explaining /Encrypt in PDFs',
        extraTrailer: '/Info << /Title (About /Encrypt) >> /Encrypt null ',
      );
      expect(validatePdfForPrint(withText), isNull);
    });

    test('rejects empty and unreadable payloads', () {
      expect(validatePdfForPrint(Uint8List(0)), PdfPrintIssue.empty);
      expect(
        validatePdfForPrint(Uint8List.fromList(utf8.encode('plain text'))),
        PdfPrintIssue.unreadable,
      );
      expect(
        validatePdfForPrint(Uint8List.fromList(ascii.encode('%PDF-1.4\n'))),
        PdfPrintIssue.unreadable,
      );
      expect(
        validatePdfForPrint(
          Uint8List.fromList(ascii.encode('%PDF-1.4\ncorrupted\n%%EOF\n')),
        ),
        PdfPrintIssue.unreadable,
      );
    });

    test('detects password-protected PDFs across trailer and xref forms', () {
      expect(
        validatePdfForPrint(_buildClassicPdf(extraTrailer: '/Encrypt 6 0 R ')),
        PdfPrintIssue.passwordProtected,
      );
      expect(
        validatePdfForPrint(
          _buildClassicPdf(
            extraTrailer:
                '/Encrypt << /Filter /Standard /V 2 /R 3 /Length 128 >> ',
          ),
        ),
        PdfPrintIssue.passwordProtected,
      );
      expect(
        validatePdfForPrint(
          _buildClassicPdf(extraTrailer: '/En#63rypt 6 0 R '),
        ),
        PdfPrintIssue.passwordProtected,
      );
      expect(
        validatePdfForPrint(_buildXrefStreamPdf(extraDict: '/Encrypt 3 0 R ')),
        PdfPrintIssue.passwordProtected,
      );
    });

    test('follows /Prev chains and terminates on cyclic /Prev offsets', () {
      final first = StringBuffer('%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\n');
      first.write('endobj\n');
      final prevXref = first.length;
      first.write(
        'xref\n0 2\n0000000000 65535 f \n0000000009 00000 n \n'
        'trailer\n<< /Size 2 /Root 1 0 R /Encrypt 9 0 R >>\n'
        'startxref\n$prevXref\n%%EOF\n',
      );
      final secondXref = first.length;
      first.write(
        'xref\n0 1\n0000000000 65535 f \n'
        'trailer\n<< /Size 2 /Root 1 0 R /Prev $prevXref >>\n'
        'startxref\n$secondXref\n%%EOF\n',
      );
      expect(
        validatePdfForPrint(Uint8List.fromList(ascii.encode(first.toString()))),
        PdfPrintIssue.passwordProtected,
      );

      final cyclic = StringBuffer('%PDF-1.4\n');
      final loopOffset = cyclic.length;
      cyclic.write(
        'xref\n0 1\n0000000000 65535 f \n'
        'trailer\n<< /Size 1 /Root 1 0 R /Prev $loopOffset >>\n'
        'startxref\n$loopOffset\n%%EOF\n',
      );
      expect(
        validatePdfForPrint(
          Uint8List.fromList(ascii.encode(cyclic.toString())),
        ),
        isNull,
      );
    });
  });

  group('readDocumentBytes', () {
    test('reads bytes via FileAccessApi and always closes handle', () async {
      final directory = await Directory.systemTemp.createTemp('print-read-');
      addTearDown(() => directory.delete(recursive: true));
      final pdf = _buildClassicPdf();
      final file = File('${directory.path}/doc.pdf');
      await file.writeAsBytes(pdf);

      final access = FakeFileAccess()..files[file.path] = pdf;
      final loaded = await readDocumentBytes(access, file.uri.toString());
      expect(loaded, pdf);
      expect(access.openHandles, isEmpty);

      // Missing physical file still closes the opened handle.
      final missingPath = '${directory.path}/missing.pdf';
      access.files[missingPath] = pdf;
      await expectLater(
        readDocumentBytes(access, Uri.file(missingPath).toString()),
        throwsA(isA<FileSystemException>()),
      );
      expect(access.openHandles, isEmpty);
    });

    test(
      'reads known-size file into a single buffer above unknown-size cap',
      () async {
        final directory = await Directory.systemTemp.createTemp('print-known-');
        addTearDown(() => directory.delete(recursive: true));
        // 200 KiB exceeds both the 64 KiB read chunk size and maxUnknownSizeBytes.
        final payload = Uint8List.fromList(
          List<int>.generate(200 * 1024, (i) => i & 0xff),
        );
        final file = File('${directory.path}/large.pdf');
        await file.writeAsBytes(payload);

        final access = FakeFileAccess()..files[file.path] = payload;
        final loaded = await readDocumentBytes(
          access,
          file.uri.toString(),
          maxUnknownSizeBytes: 1024,
        );
        expect(loaded, payload);
        expect(loaded.lengthInBytes, payload.lengthInBytes);
        expect(access.openHandles, isEmpty);
      },
    );

    test('reads empty regular file as empty Uint8List', () async {
      final directory = await Directory.systemTemp.createTemp('print-empty-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/empty.pdf');
      await file.writeAsBytes(const []);

      final access = FakeFileAccess()..files[file.path] = Uint8List(0);
      final loaded = await readDocumentBytes(access, file.uri.toString());
      expect(loaded, isEmpty);
      expect(access.openHandles, isEmpty);
    });

    test('enforces maxBytes on unknown-size stream and stops early', () async {
      final exact = await readBoundedStreamBytes(
        Stream<List<int>>.fromIterable([
          const <int>[1, 2, 3],
          const <int>[],
          const <int>[4, 5],
        ]),
        maxBytes: 5,
      );
      expect(exact, Uint8List.fromList(const [1, 2, 3, 4, 5]));

      var yieldedChunks = 0;
      Stream<List<int>> oversizedStream() async* {
        yieldedChunks++;
        yield const <int>[1, 2, 3];
        yieldedChunks++;
        yield const <int>[4, 5, 6];
        yieldedChunks++;
        yield const <int>[7, 8, 9];
      }

      await expectLater(
        readBoundedStreamBytes(oversizedStream(), maxBytes: 5),
        throwsA(
          isA<PdfPrintException>().having(
            (e) => e.reason,
            'reason',
            PdfPrintFailureReason.fileTooLarge,
          ),
        ),
      );
      expect(yieldedChunks, 2);
    });

    test(
      'rejects unknown-size special file exceeding limit and closes handle',
      () async {
        final devZero = File('/dev/zero');
        if (!await devZero.exists()) return;

        final access = FakeFileAccess()..files[devZero.path] = Uint8List(0);
        await expectLater(
          readDocumentBytes(
            access,
            devZero.uri.toString(),
            maxUnknownSizeBytes: 1024,
          ),
          throwsA(
            isA<PdfPrintException>().having(
              (e) => e.reason,
              'reason',
              PdfPrintFailureReason.fileTooLarge,
            ),
          ),
        );
        expect(access.openHandles, isEmpty);
      },
      skip: Platform.isWindows,
    );
  });

  group('PdfPrintService', () {
    test('returns printed and cancelled statuses', () async {
      final valid = _buildClassicPdf();
      final printedService = PdfPrintService(
        adapter: _StubAdapter((_, _) async => true),
      );
      expect(
        await printedService.printBytes(bytes: valid, documentName: 'a.pdf'),
        PdfPrintStatus.printed,
      );

      final cancelledService = PdfPrintService(
        adapter: _StubAdapter((_, _) async => false),
      );
      expect(
        await cancelledService.printBytes(bytes: valid, documentName: 'a.pdf'),
        PdfPrintStatus.cancelled,
      );
    });

    test('blocks invalid PDFs before invoking adapter', () async {
      final adapter = _StubAdapter((_, _) async => true);
      final service = PdfPrintService(adapter: adapter);

      await expectLater(
        service.printBytes(
          bytes: _buildClassicPdf(extraTrailer: '/Encrypt 6 0 R '),
          documentName: 'secret.pdf',
        ),
        throwsA(
          isA<PdfPrintException>().having(
            (e) => e.reason,
            'reason',
            PdfPrintFailureReason.passwordProtected,
          ),
        ),
      );
      expect(adapter.calls, 0);
    });

    test(
      'maps file access and native printing errors to user reasons',
      () async {
        final valid = _buildClassicPdf();

        final denied = PdfPrintService(
          adapter: _StubAdapter((_, _) async => true),
        );
        await expectLater(
          denied.printDocument(
            PrintDocumentSource(
              name: 'a.pdf',
              loadBytes: () async =>
                  throw PlatformException(code: 'permission_lost'),
            ),
          ),
          throwsA(
            isA<PdfPrintException>().having(
              (e) => e.reason,
              'reason',
              PdfPrintFailureReason.fileAccessDenied,
            ),
          ),
        );

        final tooLargeAdapter = _StubAdapter((_, _) async => true);
        final tooLarge = PdfPrintService(adapter: tooLargeAdapter);
        await expectLater(
          tooLarge.printDocument(
            PrintDocumentSource(
              name: 'huge.pdf',
              loadBytes: () async => throw const PdfPrintException(
                PdfPrintFailureReason.fileTooLarge,
              ),
            ),
          ),
          throwsA(
            isA<PdfPrintException>()
                .having(
                  (e) => e.reason,
                  'reason',
                  PdfPrintFailureReason.fileTooLarge,
                )
                .having(
                  (e) => e.userMessage(AppLocalizationsJa()),
                  'userMessage',
                  'PDFのサイズが大きすぎるため印刷できません。',
                ),
          ),
        );
        expect(tooLargeAdapter.calls, 0);

        final unavailable = PdfPrintService(
          adapter: _StubAdapter((_, _) async => throw MissingPluginException()),
        );
        await expectLater(
          unavailable.printBytes(bytes: valid, documentName: 'a.pdf'),
          throwsA(
            isA<PdfPrintException>().having(
              (e) => e.reason,
              'reason',
              PdfPrintFailureReason.unavailable,
            ),
          ),
        );

        final unreadableNative = PdfPrintService(
          adapter: _StubAdapter(
            (_, _) async => throw 'Unable to load the PDF document',
          ),
        );
        await expectLater(
          unreadableNative.printBytes(bytes: valid, documentName: 'a.pdf'),
          throwsA(
            isA<PdfPrintException>().having(
              (e) => e.reason,
              'reason',
              PdfPrintFailureReason.unreadable,
            ),
          ),
        );
      },
    );
  });
}
