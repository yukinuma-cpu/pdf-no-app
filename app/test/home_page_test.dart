import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart'
    show BackButton, Locale, NavigationBar, Offset, PageView;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/document_opener.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/workspace/workspace.dart';

class _CancelledOpener extends DocumentOpener {
  _CancelledOpener(super.fileAccess);

  final requested = <String>[];

  @override
  Future<String> acquire(String documentKey) async {
    requested.add(documentKey);
    throw PlatformException(code: 'cancelled');
  }
}

class _SharedCopyFileAccess extends FakeFileAccess {
  _SharedCopyFileAccess(this.sharedKey);

  final String sharedKey;

  @override
  Future<OpenedDocument> openForRead(String documentKey) async {
    try {
      return await super.openForRead(documentKey);
    } on PlatformException catch (error) {
      if (documentKey == sharedKey && error.code == 'not_found') {
        throw PlatformException(code: 'shared_copy_missing');
      }
      rethrow;
    }
  }
}

void main() {
  for (final (locale, label) in const [
    (Locale('en', 'US'), 'Open PDFs'),
    (Locale('ja', 'JP'), 'PDFを開く'),
  ]) {
    testWidgets('home uses the OS locale $locale', (tester) async {
      tester.binding.platformDispatcher.localesTestValue = [locale];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      await tester.pumpWidget(
        PdfNoApp(
          services: AppServices(
            history: InMemoryHistoryRepository(),
            fileAccess: FakeFileAccess(),
            settings: InMemorySettingsStore(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      await tester.drag(find.byType(PageView), const Offset(-620, 0));
      await tester.pumpAndSettle();
      expect(find.text(label).hitTestable(), findsNothing);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        1,
      );
      expect(find.byType(BackButton).hitTestable(), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(label).hitTestable(), findsOneWidget);
    });
  }

  testWidgets('a short quick swipe right after launch switches pages', (
    tester,
  ) async {
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: FakeFileAccess(),
          settings: InMemorySettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    NavigationBar bar() =>
        tester.widget<NavigationBar>(find.byType(NavigationBar));
    // Less than half the width, but fast: a fling moves one page.
    await tester.fling(find.byType(PageView), const Offset(-150, 0), 1500);
    await tester.pumpAndSettle();
    expect(bar().selectedIndex, 1);
    await tester.fling(find.byType(PageView), const Offset(150, 0), 1500);
    await tester.pumpAndSettle();
    expect(bar().selectedIndex, 0);
  });
  testWidgets('home menu offers privacy policy without ads', (tester) async {
    const policyUrl = 'https://example.com/privacy';
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final launches = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      launches.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        privacyPolicyUrl: policyUrl,
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: FakeFileAccess(),
          settings: InMemorySettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('その他'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('プライバシーポリシー'));
    await tester.pumpAndSettle();
    expect(launches.single.method, 'launch');
    expect(launches.single.arguments['url'], policyUrl);
    expect(launches.single.arguments['useSafariVC'], isFalse);
  });

  test('workspace records one session and restores the final page', () async {
    final files = FakeFileAccess();
    final uri = Uri.file('/tmp/a.pdf', windows: false);
    final key = uri.toString();
    files.files[uri.toFilePath()] = Uint8List(0);
    final history = InMemoryHistoryRepository();
    final services = AppServices(
      history: history,
      fileAccess: files,
      settings: InMemorySettingsStore(),
    );
    final documents = WorkspaceDocuments(services);
    final ids = counterIdGen();
    final pdf = PickedDocument(documentKey: key, displayName: 'A.pdf');
    final single = await documents.open(
      Workspace.empty(ids),
      pdf,
      ids,
      restore: false,
    );
    final split = single.splitFocused(SplitAxis.horizontal, ids);
    final first = split.allViews.first;
    final second = split.allViews.last.copyWith(page: 4);
    expect(await documents.path(second), uri.toFilePath());
    expect(await history.timeline(limit: 10), hasLength(1));
    await documents.remove(first, last: false)();
    expect(files.openHandles, hasLength(1));
    await documents.remove(second, last: true)();
    expect(files.openHandles, isEmpty);
    final reopened = await documents.open(
      Workspace.empty(ids),
      pdf,
      ids,
      restore: true,
    );
    expect(reopened.allViews.single.documentKey, key);
    expect(reopened.allViews.single.page, 4);
    await documents.remove(reopened.allViews.single, last: true)();
  });

  testWidgets('recent file passes its stable key to the opener', (
    tester,
  ) async {
    final history = InMemoryHistoryRepository();
    final fileAccess = FakeFileAccess();
    final opener = _CancelledOpener(fileAccess);
    final now = DateTime(2026, 12, 9, 12);
    const key = 'content://documents/recent';
    await history.recordOpen(
      docKey: key,
      displayName: '最近.pdf',
      nowMs: now.millisecondsSinceEpoch,
      utcOffsetMin: now.timeZoneOffset.inMinutes,
    );
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: history,
          fileAccess: fileAccess,
          settings: InMemorySettingsStore(),
          opener: opener,
          clock: () => now,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('今日'), findsOneWidget);
    await tester.tap(find.text('最近.pdf'));
    await tester.pumpAndSettle();
    expect(opener.requested, [key]);
    expect(find.text('PDFを開けませんでした。'), findsNothing);
    await tester.tap(find.byTooltip('お気に入りに追加'));
    await tester.pumpAndSettle();
    expect((await history.recentDocuments(limit: 8)).single.favorite, isTrue);
  });

  testWidgets('lost access offers pick again', (tester) async {
    final history = InMemoryHistoryRepository();
    await history.recordOpen(
      docKey: 'content://missing',
      displayName: '権限.pdf',
      nowMs: 0,
      utcOffsetMin: 0,
    );
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: history,
          fileAccess: FakeFileAccess(),
          settings: InMemorySettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('権限.pdf'));
    await tester.pumpAndSettle();
    expect(find.text('選び直す'), findsOneWidget);
  });

  testWidgets('removed shared copy asks the user to share it again', (
    tester,
  ) async {
    final history = InMemoryHistoryRepository();
    final uri = Uri.file('/cache/shared-in/temporary.pdf', windows: false);
    final files = _SharedCopyFileAccess(uri.toString());
    final path = uri.toFilePath();
    files.files[path] = Uint8List(0);
    await history.recordOpen(
      docKey: uri.toString(),
      displayName: '共有.pdf',
      nowMs: 0,
      utcOffsetMin: 0,
    );
    files.files.remove(path);
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: history,
          fileAccess: files,
          settings: InMemorySettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('共有.pdf'));
    await tester.pumpAndSettle();
    expect(
      find.text('共有されたPDFの一時コピーが見つかりません。元のアプリからもう一度共有してください。'),
      findsOneWidget,
    );
  });

  test(
    'concurrent views share a single native handle until last release',
    () async {
      final files = FakeFileAccess();
      final uri = Uri.file('/tmp/a.pdf', windows: false);
      files.files[uri.toFilePath()] = Uint8List(0);
      final opener = DocumentOpener(files);
      final paths = await Future.wait([
        opener.acquire(uri.toString()),
        opener.acquire(uri.toString()),
      ]);
      expect(paths, [uri.toFilePath(), uri.toFilePath()]);
      expect(files.openHandles, hasLength(1));
      await opener.release(uri.toString());
      expect(files.openHandles, hasLength(1));
      await opener.release(uri.toString());
      expect(files.openHandles, isEmpty);
    },
  );
}
