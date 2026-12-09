import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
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

void main() {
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

  test(
    'drops inaccessible views and shares history and read handles',
    () async {
      final access = FakeFileAccess();
      final uri = Uri.file('/tmp/available.pdf', windows: false);
      final key = uri.toString();
      access.files[uri.toFilePath()] = Uint8List(0);
      final history = InMemoryHistoryRepository();
      final documents = WorkspaceDocuments(
        AppServices(
          history: history,
          fileAccess: access,
          settings: InMemorySettingsStore(),
        ),
      );
      final ids = counterIdGen();
      const revoked = 'content://revoked';
      const deleted = 'file:///deleted.pdf';
      final workspace = Workspace.empty(ids)
          .openDocument(key, ids, page: 3, zoom: 2)
          .splitFocused(SplitAxis.horizontal, ids, page: 5)
          .addFloating(revoked, ids)
          .openDocument(revoked, ids)
          .addFloating(deleted, ids);
      final result = await documents.restore(
        WorkspaceSnapshot(workspace, {
          key: 'Available.pdf',
          revoked: 'Revoked.pdf',
          deleted: 'Deleted.pdf',
        }),
      );
      expect(result.unavailable, ['Revoked.pdf', 'Deleted.pdf']);
      expect(result.workspace.floats, isEmpty);
      expect(
        result.workspace.groupById(result.workspace.focusedGroupId),
        isNotNull,
      );
      final views = result.workspace.allViews.toList();
      expect(views.map((view) => view.page), [3, 5]);
      expect(await documents.path(views[1]), uri.toFilePath());
      // 起動時の復元だけでは履歴に載せない。ワークスペースを開いた時点で1回だけ記録する。
      expect(await history.timeline(limit: 10), isEmpty);
      await documents.recordRestored(result.workspace);
      await documents.recordRestored(result.workspace);
      expect(await history.timeline(limit: 10), hasLength(1));
      await documents.remove(views[0], last: false)();
      expect(access.openHandles, hasLength(1));
      await documents.remove(views[1], last: true)();
      expect(access.openHandles, isEmpty);
    },
  );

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
    final access = FakeFileAccess();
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
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: access,
          settings: InMemorySettingsStore(),
          workspaceStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final resume = find.text('続きから（1 タブ）');
    expect(resume, findsOneWidget);
    expect(find.byType(WorkspacePage), findsNothing);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(find.byType(WorkspacePage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(access.openHandles, isEmpty);
  });
}
