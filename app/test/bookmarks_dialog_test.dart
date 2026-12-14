import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/bookmarks/bookmark_dialog.dart';
import 'package:pdf_no_app/bookmarks/bookmark_repository.dart';
import 'package:pdf_no_app/bookmarks/in_memory_bookmark_repository.dart';
import 'package:pdf_no_app/bookmarks/rust_bookmark_repository.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';

class _FailOnceRepository extends InMemoryBookmarkRepository {
  bool failNextSave = false;

  void _checkSave() {
    if (!failNextSave) return;
    failNextSave = false;
    throw StateError('save failed');
  }

  @override
  Future<int> add({
    required String docKey,
    required int page,
    required String name,
    required int createdMs,
  }) async {
    _checkSave();
    return super.add(
      docKey: docKey,
      page: page,
      name: name,
      createdMs: createdMs,
    );
  }

  @override
  Future<void> rename({required int id, required String name}) async {
    _checkSave();
    await super.rename(id: id, name: name);
  }
}

void main() {
  test('bookmark name limit counts Unicode code points', () {
    for (final character in ['界', '😀']) {
      final maxName = List.filled(256, character).join();
      expect(bookmarkNameError(maxName), isNull);
      expect(bookmarkNameError('$maxName$character'), isNotNull);
    }
  });

  test('both repositories reject invalid input before saving', () async {
    for (final repository in [
      InMemoryBookmarkRepository(),
      const RustBookmarkRepository(),
    ]) {
      for (final key in ['', '  ', '\t\n　']) {
        await expectLater(
          repository.add(docKey: key, page: 1, name: 'A', createdMs: 0),
          throwsArgumentError,
        );
      }
      for (final page in [-1, 0, 0x100000000]) {
        await expectLater(
          repository.add(docKey: 'a', page: page, name: 'A', createdMs: 0),
          throwsRangeError,
        );
      }
      for (final name in [' ', List.filled(257, '😀').join()]) {
        await expectLater(
          repository.add(docKey: 'a', page: 1, name: name, createdMs: 0),
          throwsArgumentError,
        );
        await expectLater(
          repository.rename(id: 1, name: name),
          throwsArgumentError,
        );
      }
    }
  });

  test(
    'memory history only cascades explicit document and all deletion',
    () async {
      final history = InMemoryHistoryRepository();
      final openId = await history.recordOpen(
        docKey: 'a',
        displayName: 'A',
        nowMs: 10,
        utcOffsetMin: 0,
      );
      final bookmarks = history.bookmarks;
      await bookmarks.add(docKey: 'a', page: 1, name: 'A', createdMs: 10);
      await bookmarks.add(docKey: 'b', page: 1, name: 'B', createdMs: 20);
      await history.deleteOpen(openId: openId!);
      expect(await bookmarks.list(docKey: 'a'), hasLength(1));
      await history.deleteDocument(docKey: 'a');
      expect((await bookmarks.list()).single.docKey, 'b');
      await history.clearAll();
      expect(await bookmarks.list(), isEmpty);
    },
  );

  testWidgets('invalid dialog pages are rejected through the future', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(),
      ),
    );
    final context = tester.element(find.byType(Scaffold));
    for (final page in [0, 0x100000000]) {
      await expectLater(
        showAddBookmarkDialog(
          context: context,
          repository: InMemoryBookmarkRepository(),
          docKey: 'report',
          page: page,
        ),
        throwsRangeError,
      );
    }
  });

  for (final rename in [false, true]) {
    testWidgets(
      '${rename ? 'rename' : 'add'} save error clears and permits retry',
      (tester) async {
        final repository = _FailOnceRepository();
        const bookmark = Bookmark(
          id: 1,
          docKey: 'report',
          page: 1,
          name: 'Original',
          createdMs: 0,
        );
        if (rename) {
          await repository.add(
            docKey: bookmark.docKey,
            page: bookmark.page,
            name: bookmark.name,
            createdMs: bookmark.createdMs,
          );
        }
        repository.failNextSave = true;
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale('ja'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    if (rename) {
                      await showRenameBookmarkDialog(
                        context: context,
                        repository: repository,
                        bookmark: bookmark,
                      );
                    } else {
                      await showAddBookmarkDialog(
                        context: context,
                        repository: repository,
                        docKey: bookmark.docKey,
                        page: 0xffffffff,
                      );
                    }
                  },
                  child: const Text('開く'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('開く'));
        await tester.pumpAndSettle();
        final save = find.text('保存');
        final field = find.byType(TextFormField);
        final error = find.text('しおりを保存できませんでした。');
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(error, findsOneWidget);
        await tester.enterText(field, List.filled(257, '😀').join());
        await tester.pumpAndSettle();
        expect(error, findsNothing);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(find.text('名前は256文字以内で入力してください。'), findsOneWidget);

        final maxName = List.filled(256, '😀').join();
        repository.failNextSave = true;
        await tester.enterText(field, maxName);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(error, findsOneWidget);

        // Controller updates bypass onChanged, so submit must clear the error.
        tester.widget<TextFormField>(field).controller!.text = ' ';
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(error, findsNothing);
        expect(find.text('名前を入力してください。'), findsOneWidget);

        await tester.enterText(field, maxName);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        final saved = (await repository.list()).single;
        expect(saved.page, rename ? 1 : 0xffffffff);
        expect(saved.name, maxName);
      },
    );
  }

  testWidgets('add dialog defaults to the page and persists a valid name', (
    tester,
  ) async {
    final repository = InMemoryBookmarkRepository();
    final now = DateTime.utc(2026, 12, 10);
    int? savedId;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                savedId = await showAddBookmarkDialog(
                  context: context,
                  repository: repository,
                  docKey: 'report',
                  page: 7,
                  clock: () => now,
                );
              },
              child: const Text('追加'),
            ),
          ),
        ),
      ),
    );

    Future<void> open() async {
      await tester.tap(find.text('追加'));
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.text('p.7'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(await repository.list(), isEmpty);

    await open();
    await tester.enterText(find.byType(TextFormField), '   ');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('名前を入力してください。'), findsOneWidget);
    expect(await repository.list(), isEmpty);

    await tester.enterText(
      find.byType(TextFormField),
      List.filled(257, '界').join(),
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('名前は256文字以内で入力してください。'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), '  報告書  ');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('しおりを追加'), findsNothing);
    final bookmark = (await repository.list(docKey: 'report')).single;
    expect(bookmark.id, savedId);
    expect(bookmark.page, 7);
    expect(bookmark.name, '報告書');
    expect(bookmark.createdMs, now.millisecondsSinceEpoch);
  });
}
