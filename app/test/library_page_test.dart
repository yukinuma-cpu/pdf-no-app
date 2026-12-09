import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/library/library_page.dart';
import 'package:pdf_no_app/library/library_store.dart';
import 'package:pdf_no_app/platform/file_access.dart';

class _MemoryFileSystem implements LibraryFileSystem {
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
  Future<DateTime> modified(String path) async => DateTime(2026);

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
    entries[to] = FileSystemEntityType.file;
  }

  @override
  String localPath(String path) => '/library/$path';
}

class _Picker extends FileAccess {
  final closed = <String>[];

  @override
  Future<List<PickedDocument>> pickPdfs({bool multiple = true}) async => [
    const PickedDocument(documentKey: 'picked', displayName: '文書.pdf'),
  ];

  @override
  Future<OpenedDocument> openForRead(String key) async =>
      const OpenedDocument(path: '/picker/file.pdf', handleId: 'read');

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
    expect(find.text('フォルダの中身を含む 5 件を完全に削除します。'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(fs.entries.length, 6);
    await tester.tap(find.byTooltip('選択した項目を削除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('削除'));
    await tester.pumpAndSettle();
    expect(fs.entries.keys, ['']);
  });
}
