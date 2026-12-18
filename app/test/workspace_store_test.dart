import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/document_opener.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/library_button.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdf_no_app/workspace/workspace.dart';
import 'package:pdf_no_app/workspace/workspace_store.dart';

class _MemoryStore extends JsonWorkspaceStore {
  _MemoryStore() : super(File('unused'));

  final writes = <WorkspaceSnapshot>[];
  WorkspaceSnapshot? saved;

  @override
  Future<WorkspaceSnapshot?> load() async => saved;

  @override
  Future<void> save(WorkspaceSnapshot snapshot) async => writes.add(snapshot);
}

class _DelayedFileAccess extends FakeFileAccess {
  final requests = <String>[];
  int picks = 0;
  Future<OpenedDocument> Function(String)? onOpen;

  @override
  Future<OpenedDocument> openForRead(String key) {
    requests.add(key);
    return onOpen?.call(key) ?? super.openForRead(key);
  }

  Future<OpenedDocument> openLocal(String key) => super.openForRead(key);

  @override
  Future<List<PickedDocument>> pickPdfs({bool multiple = true}) {
    picks++;
    return super.pickPdfs(multiple: multiple);
  }
}

void main() {
  const backupKey = 'content://documents/backup';
  const reviewTitle = '前回の保存が中断されました';

  testWidgets('offers backup review when opening a PDF times out', (
    tester,
  ) async {
    final access = _DelayedFileAccess()
      ..onOpen = (_) async {
        throw TimeoutException('PDF open timed out');
      }
      ..nextSelection = [
        const PickedDocument(documentKey: backupKey, displayName: 'Backup.pdf'),
      ]
      ..pendingWriteBackReviews.add(backupKey);
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: access,
          settings: InMemorySettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('PDFを開く'));
    await tester.pumpAndSettle();
    expect(find.text(reviewTitle), findsOneWidget);
    expect(find.text('バックアップを書き出す'), findsOneWidget);
    await tester.tap(find.text('閉じる'));
    await tester.pumpAndSettle();
    expect(find.text('PDFを開けませんでした。'), findsNothing);
  });

  for (final needsReview in [true, false]) {
    testWidgets('workspace read error offers backup review ($needsReview)', (
      tester,
    ) async {
      final access = _DelayedFileAccess()
        ..onOpen = (_) async => throw PlatformException(code: 'not_found');
      if (needsReview) access.pendingWriteBackReviews.add(backupKey);
      final ids = counterIdGen();
      final store = _MemoryStore()
        ..saved = WorkspaceSnapshot(
          Workspace.empty(ids).openDocument(backupKey, ids),
          {backupKey: 'Backup.pdf'},
        );
      await tester.pumpWidget(
        PdfNoApp(
          locale: const Locale('ja'),
          services: AppServices(
            history: InMemoryHistoryRepository(),
            fileAccess: access,
            settings: InMemorySettingsStore(),
            workspaceStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('続きから（1 タブ）'));
      await tester.pumpAndSettle();
      expect(find.text('PDFを読み込めませんでした。'), findsOneWidget);
      expect(find.text('再試行'), findsOneWidget);
      final review = find.text('バックアップを確認');
      expect(review, findsOneWidget);
      await tester.tap(review);
      await tester.pumpAndSettle();

      if (needsReview) {
        expect(find.text(reviewTitle), findsOneWidget);
        expect(find.text('バックアップを書き出す'), findsOneWidget);
        await tester.tap(find.text('閉じる'));
      } else {
        expect(find.text(reviewTitle), findsNothing);
        expect(find.text('確認が必要なバックアップはありません。'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  test('round trips split, floating state, positions and focus', () async {
    final dir = await Directory.systemTemp.createTemp('workspace-store');
    addTearDown(() => dir.delete(recursive: true));
    final store = JsonWorkspaceStore(File('${dir.path}/workspace.json'));
    final ids = counterIdGen();
    var workspace = Workspace.empty(ids)
        .openDocument('a', ids, page: 3, zoom: 2)
        .splitFocused(SplitAxis.vertical, ids, page: 8)
        .addFloating('b', ids);
    workspace = workspace.updateFloating(
      workspace.focusedGroupId,
      (window) => window.copyWith(minimized: true, x: 20),
    );
    await store.save(
      WorkspaceSnapshot(workspace, {'a': 'A.pdf', 'b': 'B.pdf'}),
    );
    final loaded = (await store.load())!;
    expect(loaded.workspace.toJson(), workspace.toJson());
    expect(loaded.names, {'a': 'A.pdf', 'b': 'B.pdf'});
    await store.save(WorkspaceSnapshot(Workspace.empty(ids), {}));
    expect((await store.load())!.workspace.allViews, isEmpty);
    expect(File('${store.file.path}.tmp').existsSync(), isFalse);
  });

  test('ignores absent, broken and unknown-version snapshots', () async {
    final dir = await Directory.systemTemp.createTemp('workspace-broken');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/workspace.json');
    final store = JsonWorkspaceStore(file);
    expect(await store.load(), isNull);
    for (final json in ['{', '{"v":99}', '{"v":1,"root":[]}', '[]']) {
      await file.writeAsString(json);
      expect(await store.load(), isNull, reason: json);
    }
  });

  test('keeps view positions and retries a temporary read failure', () async {
    final access = _DelayedFileAccess();
    final uri = Uri.file('/tmp/available.pdf', windows: false);
    final key = uri.toString();
    access.files[uri.toFilePath()] = Uint8List(0);
    access.onOpen = (_) async =>
        throw PlatformException(code: 'download_required');
    final history = InMemoryHistoryRepository();
    final documents = WorkspaceDocuments(
      AppServices(
        history: history,
        fileAccess: access,
        settings: InMemorySettingsStore(),
      ),
    );
    final ids = counterIdGen();
    final workspace = Workspace.empty(ids)
        .openDocument(key, ids, page: 3, zoom: 2)
        .splitFocused(SplitAxis.horizontal, ids, page: 5)
        .addFloating(key, ids);
    final restored = documents.restore(
      WorkspaceSnapshot(workspace, {key: 'Available.pdf'}),
    );
    expect(restored, same(workspace));
    expect(access.requests, isEmpty);
    expect(await history.timeline(limit: 10), isEmpty);
    final views = restored.allViews.toList();
    await expectLater(
      documents.path(views.first),
      throwsA(isA<PlatformException>()),
    );
    expect(views.first.page, 3);
    expect(views.first.savedZoom, 2);
    expect(restored.floats, hasLength(1));
    await documents.recordRestored(restored);
    await documents.recordRestored(restored);
    expect(await history.timeline(limit: 10), hasLength(1));

    access.onOpen = null;
    await documents.retry(views.first);
    expect(await documents.path(views.first), uri.toFilePath());
    expect(await documents.path(views[1]), uri.toFilePath());
    expect(access.requests, [key, key]);
    expect(access.openHandles, hasLength(1));
    await documents.remove(views.first, last: false)();
    await documents.remove(views.last, last: false)();
    expect(access.openHandles, hasLength(1));
    await documents.remove(views[1], last: true)();
    expect(access.openHandles, isEmpty);
  });

  testWidgets('a timed-out view releases its late handle after retry', (
    tester,
  ) async {
    final access = _DelayedFileAccess();
    final pending = Completer<OpenedDocument>();
    access.onOpen = (_) => pending.future;
    final uri = Uri.file('/tmp/available.pdf', windows: false);
    final key = uri.toString();
    access.files[uri.toFilePath()] = Uint8List(0);
    final opener = DocumentOpener(
      access,
      readTimeout: const Duration(seconds: 1),
    );
    final documents = WorkspaceDocuments(
      AppServices(
        history: InMemoryHistoryRepository(),
        fileAccess: access,
        settings: InMemorySettingsStore(),
        opener: opener,
      ),
    );
    final ids = counterIdGen();
    final workspace = Workspace.empty(ids).openDocument(key, ids);
    final view = documents
        .restore(WorkspaceSnapshot(workspace, {}))
        .allViews
        .single;
    final timedOut = expectLater(
      documents.path(view),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump(const Duration(seconds: 1));
    await timedOut;

    access.onOpen = null;
    await documents.retry(view);
    expect(await documents.path(view), uri.toFilePath());
    final late = await access.openLocal(key);
    pending.complete(late);
    await tester.pump();
    expect(access.openHandles, hasLength(1));
    expect(access.openHandles.containsKey(late.handleId), isFalse);
    await documents.remove(view, last: true)();
    expect(access.openHandles, isEmpty);
  });

  testWidgets('debounces to the newest snapshot and supports immediate flush', (
    tester,
  ) async {
    final store = _MemoryStore();
    final autosave = WorkspaceAutosave(
      store: store,
      onError: (error) => fail('$error'),
    );
    final first = WorkspaceSnapshot(Workspace.empty(counterIdGen('first')), {});
    final second = WorkspaceSnapshot(
      Workspace.empty(counterIdGen('second')),
      {},
    );
    autosave.schedule(first);
    await tester.pump(const Duration(milliseconds: 750));
    autosave.schedule(second);
    await tester.pump(const Duration(milliseconds: 999));
    expect(store.writes, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(store.writes, [second]);
    autosave.schedule(first);
    await autosave.flush();
    expect(store.writes, [second, first]);
    await tester.pump(const Duration(seconds: 1));
    expect(store.writes, [second, first]);
  });

  testWidgets('home resumes the saved workspace on demand', (tester) async {
    final access = _DelayedFileAccess()
      ..onOpen = (_) => Completer<OpenedDocument>().future;
    final uri = Uri.file('/tmp/available.pdf', windows: false);
    final key = uri.toString();
    access.files[uri.toFilePath()] = Uint8List(0);
    final workspace = Workspace.empty(counterIdGen())
        .addFloating(key, counterIdGen('float'));
    final store = _MemoryStore()
      ..saved = WorkspaceSnapshot(
        workspace.updateFloating(
          workspace.focusedGroupId,
          (window) => window.copyWith(minimized: true),
        ),
        {key: 'Available.pdf'},
      );
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: access,
          settings: InMemorySettingsStore(),
          workspaceStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(access.requests, isEmpty);
    expect(find.text('PDFを開く').hitTestable(), findsOneWidget);
    await tester.tap(find.text('PDFを開く'));
    await tester.pumpAndSettle();
    expect(access.picks, 1);
    final resume = find.text('続きから（1 タブ）');
    expect(resume, findsOneWidget);
    expect(find.byType(WorkspacePage), findsNothing);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(find.byType(WorkspacePage), findsOneWidget);
    expect(access.requests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(access.openHandles, isEmpty);
  });

  for (final scale in const [1.0, 1.5]) {
    testWidgets('home action boxes share one size (text x$scale)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final access = _DelayedFileAccess();
      final uri = Uri.file('/tmp/available.pdf', windows: false);
      final key = uri.toString();
      access.files[uri.toFilePath()] = Uint8List(0);
      var workspace = Workspace.empty(counterIdGen());
      for (var i = 0; i < 36; i++) {
        workspace = workspace.addFloating(key, counterIdGen('float$i'));
      }
      final store = _MemoryStore()
        ..saved = WorkspaceSnapshot(workspace, {key: 'Available.pdf'});
      await tester.pumpWidget(
        PdfNoApp(
          locale: const Locale('ja'),
          services: AppServices(
            history: InMemoryHistoryRepository(),
            fileAccess: access,
            settings: InMemorySettingsStore(),
            workspaceStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final boxes = find.byType(HomeActionBox);
      expect(boxes, findsNWidgets(3));
      final sizes = [for (var i = 0; i < 3; i++) tester.getSize(boxes.at(i))];
      expect(sizes.toSet(), hasLength(1), reason: '$sizes');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}
