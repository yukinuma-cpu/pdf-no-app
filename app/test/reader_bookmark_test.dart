import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/bookmarks/bookmark_repository.dart';
import 'package:pdf_no_app/bookmarks/in_memory_bookmark_repository.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/ui/reader_toolbar.dart';

const _docKey = 'content://documents/current.pdf';

class _Reader extends ChangeNotifier implements ReaderActions {
  final jumps = <int>[];

  @override
  int get page => 4;

  @override
  int get pageCount => 10;

  @override
  Future<void> goToPage(int page) async {
    jumps.add(page);
  }

  @override
  bool get hasMatches => false;

  @override
  String matchCount(AppLocalizations l10n) => '0件';

  @override
  void search(String query) {}

  @override
  Future<void> moveMatch({required bool forward}) async {}

  @override
  Future<List<ReaderOutlineEntry>> loadOutline() async => [];

  @override
  Widget thumbnail(int page) => const SizedBox.shrink();
}

class _FailingRepository extends InMemoryBookmarkRepository {
  @override
  Future<int> add({
    required String docKey,
    required int page,
    required String name,
    required int createdMs,
  }) async {
    throw StateError('Save failed');
  }
}

void main() {
  late _Reader reader;
  setUp(() => reader = _Reader());
  tearDown(() => reader.dispose());

  Future<void> showToolbar(
    WidgetTester tester,
    BookmarkRepository repository,
  ) => tester.pumpWidget(
    MaterialApp(
      locale: Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ReaderToolbar(
          reader: reader,
          bookmarks: (repository: repository, docKey: _docKey),
        ),
      ),
    ),
  );

  testWidgets('adds a named bookmark for the current document and page', (
    tester,
  ) async {
    final repository = InMemoryBookmarkRepository();
    await showToolbar(tester, repository);
    await tester.tap(find.byTooltip('しおりを追加'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '要点');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final bookmark = (await repository.list()).single;
    expect(bookmark.docKey, _docKey);
    expect(bookmark.page, 4);
    expect(bookmark.name, '要点');
    expect(find.text('しおりを追加しました'), findsOneWidget);
  });

  testWidgets(
    'the phone menu lists only this document and jumps to a bookmark',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repository = InMemoryBookmarkRepository();
      await repository.add(docKey: _docKey, page: 8, name: '参照先', createdMs: 0);
      await repository.add(
        docKey: 'content://documents/other.pdf',
        page: 3,
        name: '別の文書',
        createdMs: 1,
      );
      await showToolbar(tester, repository);
      await tester.tap(find.byTooltip('リーダーメニュー'));
      await tester.pumpAndSettle();
      expect(find.text('しおりを追加'), findsOneWidget);
      await tester.tap(find.text('しおり一覧'));
      await tester.pumpAndSettle();
      expect(find.text('別の文書'), findsNothing);
      await tester.tap(find.text('参照先'));
      await tester.pumpAndSettle();

      expect(reader.jumps, [8]);
      expect(find.byType(ReaderToolbar), findsOneWidget);
    },
  );

  testWidgets('shows a SnackBar when saving fails', (tester) async {
    await showToolbar(tester, _FailingRepository());
    await tester.tap(find.byTooltip('しおりを追加'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text('しおりを追加できませんでした。'),
      ),
      findsOneWidget,
    );
    expect(find.byType(TextFormField), findsOneWidget);
  });
}
