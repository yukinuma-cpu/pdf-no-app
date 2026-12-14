import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/document_opener.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/fake_incoming_documents.dart';
import 'package:pdf_no_app/platform/incoming_documents.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdf_no_app/workspace/workspace.dart';
import 'package:pdfrx/pdfrx.dart';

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
  testWidgets('opens all pending shared PDFs after cold start', (tester) async {
    final fileAccess = FakeFileAccess();
    final opener = _CancelledOpener(fileAccess);
    final incoming = FakeIncomingDocuments()
      ..pending = const [
        IncomingDocument(
          documentKey: 'content://provider/one',
          displayName: 'one.pdf',
          mimeType: 'application/pdf',
        ),
        IncomingDocument(
          documentKey: 'content://provider/two',
          displayName: 'two.pdf',
          mimeType: 'application/pdf',
        ),
      ];
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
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

    expect(opener.requested, [
      'content://provider/one',
      'content://provider/two',
    ]);
    expect(incoming.pending, isEmpty);
  });

  testWidgets('passes all shared PDFs received while the app is running', (
    tester,
  ) async {
    final fileAccess = FakeFileAccess();
    final opener = _CancelledOpener(fileAccess);
    final incoming = FakeIncomingDocuments();
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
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

    await incoming.emitBatch(const [
      IncomingDocument(
        documentKey: 'content://provider/two',
        displayName: 'two.pdf',
        mimeType: 'application/pdf',
      ),
      IncomingDocument(
        documentKey: 'content://provider/three',
        displayName: 'three.pdf',
        mimeType: 'application/pdf',
      ),
    ]);
    await tester.pumpAndSettle();

    expect(opener.requested, [
      'content://provider/two',
      'content://provider/three',
    ]);
  });

  testWidgets('adds a shared PDF as a new tab in an active workspace', (
    tester,
  ) async {
    final fileAccess = FakeFileAccess();
    final history = InMemoryHistoryRepository();
    final services = AppServices(
      history: history,
      fileAccess: fileAccess,
      settings: InMemorySettingsStore(),
    );
    final ids = counterIdGen();
    final key = GlobalKey<WorkspacePageState>();
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);
    Workspace? current;
    String seedFile(String name) {
      final documentKey = Uri.file('/shared/$name').toString();
      fileAccess.files[Uri.parse(documentKey).toFilePath()] = Uint8List(0);
      return documentKey;
    }

    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: WorkspacePage(
          key: key,
          initial: Workspace.empty(ids),
          ids: ids,
          documents: WorkspaceDocuments(services),
          onChanged: (workspace) => current = workspace,
          display: display,
          onDisplayChanged: (_) async {},
          openPdf: (_, _) => Completer<PdfDocument>().future,
        ),
      ),
    );

    final first = seedFile('editing.pdf');
    final second = seedFile('shared.pdf');
    expect(
      await key.currentState!.openIncoming(
        PickedDocument(documentKey: first, displayName: 'editing.pdf'),
      ),
      isTrue,
    );
    expect(
      await key.currentState!.openIncoming(
        PickedDocument(documentKey: second, displayName: 'shared.pdf'),
        showNotice: false,
      ),
      isTrue,
    );
    expect(current!.allViews.map((view) => view.documentKey), [first, second]);
    expect(current!.groupById(current!.focusedGroupId)!.tabs, hasLength(2));
  });

  testWidgets('reports mixed incoming errors in one notice', (tester) async {
    final fileAccess = FakeFileAccess();
    final opener = _CancelledOpener(fileAccess);
    final incoming = FakeIncomingDocuments()
      ..pending = const [
        IncomingDocument(
          documentKey: 'content://provider/not-pdf',
          displayName: 'note.txt',
          mimeType: 'text/plain',
        ),
        IncomingDocument(errorCode: 'shared_copy_failed'),
      ];
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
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
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('2 件中 2 件を開けませんでした。\nもう一度共有してください。'), findsOneWidget);
  });

  testWidgets('opens only the first 20 and reports the limit once', (
    tester,
  ) async {
    final fileAccess = FakeFileAccess();
    final opener = _CancelledOpener(fileAccess);
    final incoming = FakeIncomingDocuments()
      ..pending = [
        for (var index = 0; index < 21; index++)
          IncomingDocument(
            documentKey: 'content://provider/$index',
            displayName: '$index.pdf',
            mimeType: 'application/pdf',
          ),
      ];
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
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

    expect(opener.requested, [
      for (var index = 0; index < 20; index++) 'content://provider/$index',
    ]);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.textContaining('最初の20件を開きました。'), findsOneWidget);
    expect(find.textContaining('20 件中 20 件を開けませんでした。'), findsOneWidget);
  });
}
