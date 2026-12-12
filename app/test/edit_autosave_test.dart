import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/editor/edit_autosave.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/src/rust/api/editor_api.dart';

class _ReadAccess implements FileAccessApi {
  _ReadAccess(this.file);

  final File file;
  int closed = 0;

  @override
  Future<OpenedDocument> openForRead(String documentKey) async =>
      OpenedDocument(path: file.path, handleId: 'original');

  @override
  Future<void> close(String handleId) async => closed++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('debounces edits and flushes background generations in order', (
    tester,
  ) async {
    final saves = <Completer<void>>[];
    final autosave = EditAutosave(
      delay: const Duration(seconds: 2),
      save: () {
        saves.add(Completer<void>());
        return saves.last.future;
      },
      clear: () async {},
      onError: () => fail('unexpected error'),
    );
    addTearDown(() async {
      for (final save in saves) {
        if (!save.isCompleted) save.complete();
      }
      await autosave.close(clear: false);
    });
    autosave.changed();
    await tester.pump(const Duration(seconds: 1));
    autosave.changed();
    await tester.pump(const Duration(seconds: 1));
    expect(saves, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(saves, hasLength(1));

    autosave.changed();
    autosave.didChangeAppLifecycleState(AppLifecycleState.hidden);
    await tester.pump();
    expect(saves, hasLength(1));

    saves.first.complete();
    await tester.pump();
    expect(saves, hasLength(2));
    saves.last.complete();
    await tester.pump();
    autosave.didChangeAppLifecycleState(AppLifecycleState.paused);
    await tester.pump();
    expect(saves, hasLength(2));
  });

  test(
    'takes a checkpoint, detects original updates and discards only the draft',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'edit-autosave-test-',
      );
      addTearDown(() => support.delete(recursive: true));
      final source = await File('${support.path}/original.pdf')
          .writeAsString('original');
      final access = _ReadAccess(source);
      final store = EditDraftStore(
        support,
        recover: ({workspace}) async => [],
        hash: ({required path}) => File(path).readAsString(),
      );
      final autosave = store.track(
        source: source,
        kind: EditKind.forms,
        documentKey: 'original',
        title: 'test.pdf',
        save: (path) async => File(path).writeAsString('edited'),
        onError: () => fail('unexpected error'),
      );
      addTearDown(() => autosave.close(clear: false));
      autosave.changed();
      await autosave.flush();
      await autosave.close(clear: false);

      final draft = (await store.drafts()).single;
      expect(await File(draft.path).readAsString(), 'edited');
      expect(
        await store.originalStatus(draft, access),
        OriginalStatus.unchanged,
      );
      await source.writeAsString('external update');
      expect(await store.originalStatus(draft, access), OriginalStatus.changed);
      expect(access.closed, 2);
      await store.discard(draft);
      expect(await store.drafts(), isEmpty);
      expect(await source.readAsString(), 'external update');
    },
  );

  test(
    'recovers an interrupted generation and retains it after oversized saves',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'edit-autosave-quota-',
      );
      addTearDown(() => support.delete(recursive: true));
      final source = await File('${support.path}/original.pdf')
          .writeAsString('one');
      final pending = <PendingPdfEdit>[];
      final store = EditDraftStore(
        support,
        maxDrafts: 1,
        maxBytesPerDraft: 8,
        recover: ({workspace}) async => List.of(pending),
        discardCandidate: ({workspace, required candidatePath}) async {
          pending.removeWhere((entry) => entry.candidatePath == candidatePath);
          await File(candidatePath).delete();
        },
        hash: ({required path}) => File(path).readAsString(),
      );
      var attempts = 0;
      var errors = 0;
      final autosave = store.track(
        source: source,
        kind: EditKind.pages,
        documentKey: 'original',
        title: 'test.pdf',
        save: (path) async {
          if (attempts++ == 0) {
            final candidate = await File('${support.path}/candidate.pdf')
                .writeAsString('edited');
            pending.add(
              PendingPdfEdit(targetPath: path, candidatePath: candidate.path),
            );
            throw StateError('interrupted');
          }
          await File(path).writeAsString('this exceeds the draft size');
        },
        onError: () => errors++,
      );
      addTearDown(() => autosave.close(clear: false));
      autosave.changed();
      await autosave.flush();
      expect(errors, 1);
      final draft = (await store.drafts()).single;
      expect(draft.path, pending.single.candidatePath);

      await autosave.flush();
      expect((await store.drafts()).single.path, draft.path);
      final blocked = store.track(
        source: source,
        kind: EditKind.annotations,
        documentKey: 'another document',
        title: 'another.pdf',
        save: (_) async => fail('the quota must reject a second draft'),
        onError: () => errors++,
      );
      addTearDown(() => blocked.close(clear: false));
      blocked.changed();
      await blocked.flush();
      expect(errors, 2);

      await store.discard(draft);
      expect(pending, isEmpty);
      expect(await source.readAsString(), 'one');
    },
  );
}
