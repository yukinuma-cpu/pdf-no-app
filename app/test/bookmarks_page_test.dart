import 'package:pdf_no_app/l10n/app_localizations.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/bookmarks/bookmark_repository.dart';
import 'package:pdf_no_app/bookmarks/bookmarks_page.dart';
import 'package:pdf_no_app/bookmarks/in_memory_bookmark_repository.dart';

class _ControlledRepository extends InMemoryBookmarkRepository {
  Future<List<Bookmark>>? nextList;
  bool failDelete = false;

  @override
  Future<List<Bookmark>> list({String? docKey}) async {
    final result = nextList;
    nextList = null;
    if (result != null) return result;
    return super.list(docKey: docKey);
  }

  @override
  Future<void> delete({required int id}) async {
    if (failDelete) throw StateError('delete failed');
    await super.delete(id: id);
  }
}

void main() {
  testWidgets('load failure can be retried and subtitles hide raw keys', (
    tester,
  ) async {
    const rawKey = 'ios-bookmark:example';
    final firstLoad = Completer<List<Bookmark>>();
    final retry = Completer<List<Bookmark>>();
    final repository = _ControlledRepository()..nextList = firstLoad.future;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BookmarksPage(repository: repository, onOpen: (_) async {}),
      ),
    );
    firstLoad.completeError(StateError('list failed'));
    await tester.pumpAndSettle();
    repository.nextList = retry.future;
    await tester.tap(find.text('しおりを再読み込み'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    retry.complete(const [
      Bookmark(id: 1, docKey: rawKey, page: 3, name: 'A', createdMs: 0),
      Bookmark(
        id: 2,
        docKey: 'content://example',
        page: 4,
        name: 'B',
        createdMs: 0,
        displayName: '資料.pdf',
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('名前のないファイル · p.3'), findsOneWidget);
    expect(find.text('資料.pdf · p.4'), findsOneWidget);
    expect(find.textContaining(rawKey), findsNothing);
    expect(find.textContaining('content://'), findsNothing);
  });

  testWidgets('refresh keeps rows and document changes discard stale rows', (
    tester,
  ) async {
    final repository = _ControlledRepository();
    await repository.add(docKey: 'a', page: 1, name: 'Original', createdMs: 0);
    await repository.add(docKey: 'b', page: 1, name: 'Other', createdMs: 0);
    Future<void> show(String key) => tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BookmarksPage(
          repository: repository,
          docKey: key,
          onOpen: (_) async {},
        ),
      ),
    );
    await show('a');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('しおりの操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('名前を変更'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Renamed');
    final refresh = Completer<List<Bookmark>>();
    repository.nextList = refresh.future;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('Original'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    refresh.complete(await repository.list(docKey: 'a'));
    await tester.pumpAndSettle();
    expect(find.text('Renamed'), findsOneWidget);

    final switchLoad = Completer<List<Bookmark>>();
    repository.nextList = switchLoad.future;
    await show('b');
    expect(find.text('Renamed'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    switchLoad.complete(await repository.list(docKey: 'b'));
    await tester.pumpAndSettle();
    expect(find.text('Other'), findsOneWidget);
  });

  testWidgets(
    'open and delete failures show SnackBars and release busy state',
    (tester) async {
      final repository = _ControlledRepository()..failDelete = true;
      await repository.add(docKey: 'a', page: 1, name: 'A', createdMs: 0);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BookmarksPage(
            repository: repository,
            onOpen: (_) async => throw StateError('open failed'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('A'));
      await tester.pumpAndSettle();
      expect(find.text('しおりのページを開けませんでした。'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      Future<void> confirmDelete() async {
        await tester.tap(find.byTooltip('しおりの操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('削除'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('削除'));
        await tester.pumpAndSettle();
      }

      await confirmDelete();
      expect(find.text('しおりを更新できませんでした。'), findsOneWidget);
      expect(find.text('A'), findsOneWidget);
      repository.failDelete = false;
      await confirmDelete();
      expect(find.text('しおりがありません'), findsOneWidget);
    },
  );

  testWidgets('all bookmarks are ordered and open the selected page', (
    tester,
  ) async {
    final repository = InMemoryBookmarkRepository();
    await repository.add(docKey: 'a', page: 1, name: '先のしおり', createdMs: 100);
    await repository.add(docKey: 'b', page: 9, name: '後のしおり', createdMs: 100);
    Bookmark? opened;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BookmarksPage(
          repository: repository,
          onOpen: (bookmark) async => opened = bookmark,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('後のしおり')).dy,
      lessThan(tester.getTopLeft(find.text('先のしおり')).dy),
    );
    await tester.tap(find.text('後のしおり'));
    await tester.pumpAndSettle();
    expect(opened?.docKey, 'b');
    expect(opened?.page, 9);
  });

  testWidgets('document list supports rename and confirmed deletion', (
    tester,
  ) async {
    final repository = InMemoryBookmarkRepository();
    await repository.add(docKey: 'a', page: 3, name: 'しおり A', createdMs: 1);
    await repository.add(docKey: 'b', page: 8, name: 'しおり B', createdMs: 2);
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BookmarksPage(
          repository: repository,
          docKey: 'a',
          onOpen: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('しおり A'), findsOneWidget);
    expect(find.text('しおり B'), findsNothing);

    Future<void> selectAction(String label) async {
      await tester.tap(find.byTooltip('しおりの操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await selectAction('名前を変更');
    expect(find.text('しおり A'), findsWidgets);
    await tester.enterText(find.byType(TextFormField), '改名後');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('改名後'), findsOneWidget);
    expect((await repository.list(docKey: 'a')).single.page, 3);

    await selectAction('削除');
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(find.text('改名後'), findsOneWidget);

    await selectAction('削除');
    await tester.tap(find.text('削除'));
    await tester.pumpAndSettle();
    expect(find.text('しおりがありません'), findsOneWidget);
    expect((await repository.list()).single.docKey, 'b');
  });
}
