import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/home/library_button.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/library/library_page.dart';
import 'package:pdf_no_app/library/library_store.dart';
import 'package:pdf_no_app/platform/file_access.dart';

class _MemoryFileSystem implements LibraryFileSystem {
  bool failCopy = false;
  final entries = <String, FileSystemEntityType>{
    '': FileSystemEntityType.directory,
    '資料': FileSystemEntityType.directory,
    '資料/内側.pdf': FileSystemEntityType.file,
    '移動先': FileSystemEntityType.directory,
    '文書.pdf': FileSystemEntityType.file,
  };

  @override
  Future<void> initialize() async {}

  @override
  Future<FileSystemEntityType> type(String path) async =>
      entries[path] ?? FileSystemEntityType.notFound;

  @override
  Future<List<String>> children(String folder) async {
    final prefix = folder.isEmpty ? '' : '$folder/';
    return [
      for (final path in entries.keys)
        if (path.startsWith(prefix) &&
            path != folder &&
            !path.substring(prefix.length).contains('/'))
          path.substring(prefix.length),
    ];
  }

  @override
  Future<DateTime> modified(String path) async =>
      DateTime(path == 'z.pdf' ? 2027 : 2026);

  @override
  Future<void> createFolder(String path) async {
    entries[path] = FileSystemEntityType.directory;
  }

  @override
  Future<void> delete(String path, {required bool folder}) async {
    entries.remove(path);
  }

  @override
  Future<void> rename(String from, String to, {required bool folder}) async {
    entries[to] = entries.remove(from)!;
    for (final child
        in entries.keys.where((path) => path.startsWith('$from/')).toList()) {
      entries['$to${child.substring(from.length)}'] = entries.remove(child)!;
    }
  }

  @override
  Future<void> copyPdf(String sourcePath, String to) async {
    if (failCopy) throw FileSystemException('copy failed');
    entries[to] = FileSystemEntityType.file;
  }

  @override
  String localPath(String path) => '/library/$path';
}

class _Picker extends FileAccess {
  bool cancelled = false;
  bool returnExtraDocument = false;
  final opened = <String>[];
  final closed = <String>[];

  @override
  Future<List<PickedDocument>> pickPdfs({bool multiple = true}) async {
    if (cancelled) throw PlatformException(code: 'cancelled');
    return [
      const PickedDocument(documentKey: 'picked', displayName: '文書.pdf'),
      if (returnExtraDocument)
        const PickedDocument(documentKey: 'extra', displayName: 'extra.pdf'),
    ];
  }

  @override
  Future<OpenedDocument> openForRead(String key) async {
    opened.add(key);
    return const OpenedDocument(path: '/picker/file.pdf', handleId: 'read');
  }

  @override
  Future<void> close(String handleId) async {
    closed.add(handleId);
  }
}

void main() {
  testWidgets(
    'creates and browses a folder, then returns a PDF to the caller',
    (tester) async {
      PickedDocument? opened;
      final store = LibraryStore(_MemoryFileSystem());
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('開く'),
                onPressed: () async {
                  opened = await Navigator.of(context).push<PickedDocument>(
                    MaterialPageRoute(
                      builder: (_) =>
                          LibraryPage(fileAccess: _Picker(), store: store),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('開く'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('フォルダを作成'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '新しいフォルダ');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('新しいフォルダ'), findsOneWidget);
      await tester.tap(find.text('資料'));
      await tester.pumpAndSettle();
      expect(find.text('内側.pdf'), findsOneWidget);
      await tester.tap(find.text('内側.pdf'));
      await tester.pumpAndSettle();
      expect(Uri.parse(opened!.documentKey).toFilePath(), '/library/資料/内側.pdf');
    },
  );

  testWidgets('copies via picker, then moves and deletes a multi-selection', (
    tester,
  ) async {
    final fs = _MemoryFileSystem();
    final picker = _Picker();
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LibraryPage(fileAccess: picker, store: LibraryStore(fs)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('ライブラリに保存（コピー）'));
    await tester.pumpAndSettle();
    expect(picker.closed, ['read']);
    expect(find.text('文書 (2).pdf'), findsOneWidget);

    await tester.longPress(find.text('資料'));
    await tester.pump();
    await tester.tap(find.text('文書.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('選択した項目を移動'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('移動先')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('ここに移動'));
    await tester.pumpAndSettle();
    expect(fs.entries, contains('移動先/資料/内側.pdf'));
    expect(fs.entries, contains('移動先/文書.pdf'));

    await tester.longPress(find.text('移動先'));
    await tester.pump();
    await tester.tap(find.text('文書 (2).pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('選択した項目を削除'));
    await tester.pumpAndSettle();
    expect(find.text('フォルダ内のすべての項目を含む 5 件を完全に削除します。'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(fs.entries.length, 6);
    await tester.tap(find.byTooltip('選択した項目を削除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('削除'));
    await tester.pumpAndSettle();
    expect(fs.entries.keys, ['']);
  });

  testWidgets('renames, duplicates, moves and deletes via individual menus', (
    tester,
  ) async {
    final fs = _MemoryFileSystem();
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LibraryPage(fileAccess: _Picker(), store: LibraryStore(fs)),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> choose(String name, String action) async {
      await tester.tap(find.byTooltip('$nameの操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    await choose('文書.pdf', '名前を変更');
    await tester.enterText(find.byType(TextField), 'a/b');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('使用できない名前です。'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'a');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(fs.entries, contains('a.pdf'));
    await choose('a.pdf', '複製');
    expect(fs.entries, contains('a (2).pdf'));
    await choose('a (2).pdf', '移動');
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('移動先')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('ここに移動'));
    await tester.pumpAndSettle();
    expect(fs.entries, contains('移動先/a (2).pdf'));
    await choose('a.pdf', '削除');
    await tester.tap(find.text('削除'));
    await tester.pumpAndSettle();
    expect(fs.entries, isNot(contains('a.pdf')));
  });

  testWidgets('sorts by update time and then by name', (tester) async {
    final fs = _MemoryFileSystem();
    fs.entries['a.pdf'] = FileSystemEntityType.file;
    fs.entries['z.pdf'] = FileSystemEntityType.file;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LibraryPage(fileAccess: _Picker(), store: LibraryStore(fs)),
      ),
    );
    await tester.pumpAndSettle();
    double top(String name) => tester.getTopLeft(find.text(name)).dy;

    expect(top('a.pdf'), lessThan(top('z.pdf')));
    for (final option in ['更新日時', '名前']) {
      await tester.tap(find.byTooltip('並べ替え'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option));
      await tester.pumpAndSettle();
      expect(
        top('z.pdf'),
        option == '更新日時' ? lessThan(top('a.pdf')) : greaterThan(top('a.pdf')),
      );
    }
  });

  testWidgets('retries store loading after an initial failure', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LibraryPage(
          fileAccess: _Picker(),
          loadStore: () async {
            if (++attempts == 1) throw StateError('documents unavailable');
            return LibraryStore(_MemoryFileSystem());
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('一覧を再読み込み'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('文書.pdf'), findsOneWidget);
  });

  testWidgets(
    'ignores cancellation and closes the first handle on copy failure',
    (tester) async {
      final fs = _MemoryFileSystem()..failCopy = true;
      final picker = _Picker()..cancelled = true;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: LibraryPage(fileAccess: picker, store: LibraryStore(fs)),
        ),
      );
      await tester.pumpAndSettle();
      final import = find.byTooltip('ライブラリに保存（コピー）');
      await tester.tap(import);
      await tester.pumpAndSettle();
      expect(picker.opened, isEmpty);
      expect(find.byType(SnackBar), findsNothing);

      picker
        ..cancelled = false
        ..returnExtraDocument = true;
      await tester.tap(import);
      await tester.pumpAndSettle();
      expect(picker.opened, ['picked']);
      expect(picker.closed, ['read']);
      expect(find.text('ライブラリの操作を完了できませんでした。'), findsOneWidget);
    },
  );

  testWidgets('system back clears menu selection then opens the parent', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LibraryPage(
          fileAccess: _Picker(),
          store: LibraryStore(_MemoryFileSystem()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('資料'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('内側.pdfの操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選択'));
    await tester.pumpAndSettle();
    expect(find.text('1 件を選択'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('1 件を選択'), findsNothing);
    expect(find.text('内側.pdf'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('文書.pdf'), findsOneWidget);
  });

  testWidgets(
    'home button opens the library and forwards a returned document',
    (tester) async {
      final opened = <PickedDocument>[];
      final picker = _Picker();
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: HomeLibraryButton(
              fileAccess: picker,
              libraryStore: LibraryStore(_MemoryFileSystem()),
              onOpen: (document) async {
                opened.add(document);
              },
            ),
          ),
        ),
      );
      final button = find.text('ライブラリ');
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        tester.widget<LibraryPage>(find.byType(LibraryPage)).fileAccess,
        picker,
      );
      Navigator.of(tester.element(find.byType(LibraryPage))).pop();
      await tester.pumpAndSettle();
      expect(opened, isEmpty);

      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.text('文書.pdf'));
      await tester.pumpAndSettle();
      expect(opened.single.displayName, '文書.pdf');
      expect(
        Uri.parse(opened.single.documentKey).toFilePath(),
        '/library/文書.pdf',
      );
    },
  );
}
