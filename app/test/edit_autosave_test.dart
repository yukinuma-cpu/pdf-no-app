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

  testWidgets('new activity moves a queued save to the new idle deadline', (
    tester,
  ) async {
    final firstSave = Completer<void>();
    var saves = 0;
    final tracker = EditAutosave(
      save: () async {
        if (++saves == 1) await firstSave.future;
      },
      clear: () async {},
      onError: () => fail('unexpected error'),
    );
    addTearDown(() async {
      if (!firstSave.isCompleted) firstSave.complete();
      await tracker.close(clear: false);
    });
    tracker.changed();
    await tester.pump(const Duration(seconds: 5));
    expect(saves, 1);
    tracker.changed();
    await tester.pump(const Duration(seconds: 5));
    tracker.changed();
    firstSave.complete();
    await tester.pump(const Duration(seconds: 4));
    expect(saves, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(saves, 2);
  });

  for (final bytes in [1024, 8 * 1024 * 1024]) {
    testWidgets('continuous activity respects the deadline for $bytes bytes', (
      tester,
    ) async {
      final delay = EditAutosave.delayForSize(bytes);
      final deadline = EditAutosave.minGapForSize(bytes);
      final firstSave = Completer<void>();
      var saves = 0;
      final tracker = EditAutosave(
        delay: delay,
        minGap: deadline,
        save: () async {
          if (++saves == 1) await firstSave.future;
        },
        clear: () async {},
        onError: () => fail('unexpected error'),
      );
      addTearDown(() async {
        if (!firstSave.isCompleted) firstSave.complete();
        await tracker.close(clear: false);
      });

      Future<void> keepUsingEditor() async {
        for (
          var elapsed = Duration.zero;
          elapsed < deadline - const Duration(seconds: 1);
          elapsed += const Duration(seconds: 1)
        ) {
          await tester.pump(const Duration(seconds: 1));
          tracker.activity();
        }
        await tester.pump(const Duration(seconds: 1));
      }

      tracker.changed();
      await keepUsingEditor();
      expect(saves, 1);
      tracker.changed();
      await keepUsingEditor();
      expect(saves, 1);
      tracker.activity();
      firstSave.complete();
      await tester.pump();
      expect(saves, 2);
      await tester.pump(deadline);
      expect(saves, 2);
      await tracker.close(clear: false);
    });
  }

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
      final autosave = await store.track(
        source: source,
        kind: EditKind.forms,
        documentKey: 'original',
        title: 'test.pdf',
        save: (path) async => File(path).writeAsString('edited'),
        onError: () => fail('unexpected error'),
        onLimit: (reason) => fail('unexpected limit: $reason'),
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
      final limits = <AutosaveLimit>[];
      final autosave = await store.track(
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
        onLimit: limits.add,
      );
      addTearDown(() => autosave.close(clear: false));
      autosave.changed();
      await autosave.flush();
      expect(errors, 1);
      final draft = (await store.drafts()).single;
      expect(draft.path, pending.single.candidatePath);

      await autosave.flush();
      expect((await store.drafts()).single.path, draft.path);
      final blocked = await store.track(
        source: source,
        kind: EditKind.annotations,
        documentKey: 'another document',
        title: 'another.pdf',
        save: (_) async => fail('the quota must reject a second draft'),
        onError: () => errors++,
        onLimit: limits.add,
      );
      addTearDown(() => blocked.close(clear: false));
      blocked.changed();
      await blocked.flush();
      expect(errors, 1);
      expect(limits, [AutosaveLimit.size, AutosaveLimit.count]);

      await blocked.close(clear: false);
      await store.discard(draft);
      expect(pending, isEmpty);
      expect(await source.readAsString(), 'one');
    },
  );

  test(
    'preserves edits at both limits and resumes when a slot is freed',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'edit-autosave-limit-',
      );
      addTearDown(() => support.delete(recursive: true));
      final source = await File('${support.path}/original.pdf')
          .writeAsString('original');
      final large = File('${support.path}/large.pdf');
      final handle = await large.open(mode: FileMode.write);
      await handle.truncate(32 * 1024 * 1024 + 1);
      await handle.close();
      final store = EditDraftStore(
        support,
        recover: ({workspace}) async => [],
        hash: ({required path}) => File(path).readAsString(),
      );
      final edits = [
        'edit 0',
        'edit 1',
        'edit 2',
        'edit 3',
        'edit 4',
        'large edit',
      ];
      final limits = List.generate(edits.length, (_) => <AutosaveLimit>[]);
      final resumed = Completer<void>();
      final trackers = <EditAutosave>[];
      for (var i = 0; i < edits.length; i++) {
        final tracker = await store.track(
          source: i == 5 ? large : source,
          kind: EditKind.forms,
          documentKey: '$i',
          title: '$i.pdf',
          save: (path) async {
            expect(i, isNot(5));
            await File(path).writeAsString(edits[i]);
            if (i == 4) resumed.complete();
          },
          onError: () => fail('unexpected error'),
          onLimit: limits[i].add,
        );
        trackers.add(tracker);
        addTearDown(() => tracker.close(clear: false));
        tracker.changed();
        await tracker.flush();
      }
      final before = await store.drafts();
      expect(
        before.map((draft) => draft.documentKey),
        unorderedEquals(['0', '1', '2', '3']),
      );
      for (final index in [4, 5]) {
        edits[index] += ' updated';
        trackers[index].changed();
        await trackers[index].flush();
      }
      expect(limits[4], [AutosaveLimit.count]);
      expect(limits[5], [AutosaveLimit.size]);
      expect(edits[5], 'large edit updated');
      expect(await store.drafts(), unorderedEquals(before));
      await trackers.first.close(clear: true);
      await resumed.future.timeout(const Duration(seconds: 5));
      final after = await store.drafts();
      expect(
        after.where((draft) => draft.documentKey != '4'),
        unorderedEquals(before.where((draft) => draft.documentKey != '0')),
      );
      final saved = after.singleWhere((draft) => draft.documentKey == '4');
      expect(await File(saved.path).readAsString(), 'edit 4 updated');
      expect(await source.readAsString(), 'original');
    },
  );

  test(
    'lists oversized existing snapshots without deleting any version',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'edit-autosave-legacy-',
      );
      addTearDown(() => support.delete(recursive: true));
      final slot = await Directory('${support.path}/edit-drafts/draft-legacy')
          .create(recursive: true);
      await File('${slot.path}/source.json').writeAsString(
        '{"kind":"pages","key":"original","title":"test.pdf","sha256":"hash"}',
      );
      final older = await File('${slot.path}/snapshot-1.pdf')
          .writeAsString('old');
      final latest = await File('${slot.path}/snapshot-2.pdf')
          .writeAsString('above limit');
      final store = EditDraftStore(
        support,
        maxBytesPerDraft: 4,
        recover: ({workspace}) async => [],
      );
      expect((await store.drafts()).single.path, latest.path);
      expect(await latest.readAsString(), 'above limit');
      expect(await older.readAsString(), 'old');
    },
  );

  for (final (bytes, seconds) in [
    (8 * 1024 * 1024 - 1, 5),
    (8 * 1024 * 1024, 15),
    (32 * 1024 * 1024, 15),
  ]) {
    testWidgets('waits $seconds seconds of inactivity for $bytes bytes', (
      tester,
    ) async {
      var saves = 0;
      final tracker = EditAutosave(
        delay: EditAutosave.delayForSize(bytes),
        save: () async => saves++,
        clear: () async {},
        onError: () => fail('unexpected error'),
      );
      addTearDown(() => tracker.close(clear: false));
      tracker.changed();
      await tester.pump(Duration(seconds: seconds - 1));
      expect(saves, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(saves, 1);
    });
  }
}
