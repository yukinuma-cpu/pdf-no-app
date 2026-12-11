import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/document_opener.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/fake_incoming_documents.dart';
import 'package:pdf_no_app/platform/incoming_documents.dart';
import 'package:pdf_no_app/ui/app.dart';

class _CancelledOpener extends DocumentOpener {
  _CancelledOpener(super.fileAccess);

  final requested = <String>[];

  @override
  Future<String> acquire(String documentKey) async {
    requested.add(documentKey);
    throw PlatformException(code: 'cancelled');
  }
}

void main() {
  testWidgets('opens the pending shared PDF after startup', (tester) async {
    final fileAccess = FakeFileAccess();
    final opener = _CancelledOpener(fileAccess);
    final incoming = FakeIncomingDocuments()
      ..pending = const [
        IncomingDocument(
          documentKey: 'content://provider/one',
          displayName: 'one.pdf',
          mimeType: 'application/pdf',
        ),
      ];
    await tester.pumpWidget(
      PdfNoApp(
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: fileAccess,
          settings: InMemorySettingsStore(),
          opener: opener,
          incomingDocuments: incoming,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(opener.requested, ['content://provider/one']);
    expect(incoming.pending, isEmpty);
  });

  testWidgets('opens a PDF received while the app is running', (tester) async {
    final fileAccess = FakeFileAccess();
    final opener = _CancelledOpener(fileAccess);
    final incoming = FakeIncomingDocuments();
    await tester.pumpWidget(
      PdfNoApp(
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: fileAccess,
          settings: InMemorySettingsStore(),
          opener: opener,
          incomingDocuments: incoming,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await incoming.emit(
      const IncomingDocument(
        documentKey: 'content://provider/two',
        displayName: 'two.pdf',
        mimeType: 'application/pdf',
      ),
    );
    await tester.pumpAndSettle();

    expect(opener.requested, ['content://provider/two']);
  });

  testWidgets('rejects non-PDF incoming documents', (tester) async {
    final fileAccess = FakeFileAccess();
    final opener = _CancelledOpener(fileAccess);
    final incoming = FakeIncomingDocuments()
      ..pending = const [
        IncomingDocument(
          documentKey: 'content://provider/text',
          displayName: 'note.txt',
          mimeType: 'text/plain',
        ),
      ];
    await tester.pumpWidget(
      PdfNoApp(
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: fileAccess,
          settings: InMemorySettingsStore(),
          opener: opener,
          incomingDocuments: incoming,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(opener.requested, isEmpty);
    expect(find.text('PDF以外のファイルは開けません。'), findsOneWidget);
  });
}
