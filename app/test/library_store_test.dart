import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/library/library_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/workspace/workspace.dart';
import 'package:pdf_no_app/workspace/workspace_store.dart';

class _LocalFileAccess extends FakeFileAccess {
  @override
  Future<OpenedDocument> openForRead(String documentKey) async {
    final path = Uri.parse(documentKey).toFilePath();
    files.remove(path);
    if (await File(path).exists()) files[path] = await File(path).readAsBytes();
    return super.openForRead(documentKey);
  }
}

class _FaultyFileSystem extends IoLibraryFileSystem {
  _FaultyFileSystem(super.root);

  final renames = <(String, String)>[];
  final failRenameFrom = <String>{};
  String? failDeletePath;

  @override
  Future<void> rename(String from, String to, {required bool folder}) async {
    renames.add((from, to));
    if (failRenameFrom.contains(from)) throw FileSystemException('rename');
    await super.rename(from, to, folder: folder);
  }

  @override
  Future<void> delete(String path, {required bool folder}) async {
    if (path == failDeletePath) throw FileSystemException('delete');
    await super.delete(path, folder: folder);
  }
}

void main() {
  late Directory sandbox;
  late Directory root;
  late LibraryStore store;
  late File source;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('pdf-library-test-');
    root = Directory('${sandbox.path}/ライブラリ');
    store = LibraryStore(IoLibraryFileSystem(root));
    source = await File('${sandbox.path}/external.pdf')
        .writeAsString('%PDF-test');
  });

  tearDown(() => sandbox.delete(recursive: true));

  test('reference update failure rolls back a library rename', () async {
    await store.importPdf(source.path, '', 'original.pdf');
    final original = await store.pdfPath('original.pdf');
    await expectLater(
      store.rename(
        'original.pdf',
        'renamed',
        onRelocated: (_) async => throw StateError('reference update failed'),
      ),
      throwsStateError,
    );
    expect(await File(original).readAsString(), '%PDF-test');
    expect(
      (await store.list('', LibrarySort.name)).map((entry) => entry.name),
      ['original.pdf'],
    );
  });

  test('renamed and moved PDFs reopen from history and workspace', () async {
    final history = InMemoryHistoryRepository();
    final files = _LocalFileAccess();
    final services = AppServices(
      history: history,
      fileAccess: files,
      settings: InMemorySettingsStore(),
    );
    final documents = WorkspaceDocuments(services);
    final ids = counterIdGen();
    await store.createFolder('', 'folder');
    await store.createFolder('', 'target');
    await store.importPdf(source.path, 'folder', 'old.pdf');
    final oldKey = Uri.file(await store.pdfPath('folder/old.pdf')).toString();
    var workspace = await documents.open(
      Workspace.empty(ids),
      PickedDocument(documentKey: oldKey, displayName: 'old.pdf'),
      ids,
      restore: false,
    );
    final first = workspace.allViews.single;
    workspace = workspace.updateView(
      first.id,
      (view) => view.copyWith(page: 4),
    );
    final open = (await history.timeline(limit: 10)).single;
    final snapshots = JsonWorkspaceStore(
      File('${sandbox.path}/workspace.json'),
    );
    Future<void> relocate(Map<String, PickedDocument> changes) async {
      workspace = await documents.relocate(workspace, changes);
      await snapshots.save(
        WorkspaceSnapshot(workspace, {
          for (final key in workspace.openDocumentKeys)
            key: documents.title(key),
        }),
      );
    }

    await store.rename('folder/old.pdf', 'new', onRelocated: relocate);
    await store.move(['folder'], 'target', onRelocated: relocate);
    final path = await store.pdfPath('target/folder/new.pdf');
    final key = Uri.file(path).toString();
    final moved = workspace.allViews.single;
    expect(moved.id, first.id);
    expect(moved.page, 4);
    expect(moved.documentKey, key);
    expect(await documents.path(moved), Uri.parse(key).toFilePath());
    expect(files.openHandles, hasLength(1));
    await documents.remove(moved, last: true)();
    expect(files.openHandles, isEmpty);

    final entry = (await history.timeline(limit: 10)).single;
    expect(entry.openId, open.openId);
    expect(entry.docKey, key);
    expect(entry.displayName, 'new.pdf');
    expect(entry.lastKnownPathHint, Uri.parse(key).toFilePath());
    final reopened = await documents.open(
      Workspace.empty(ids),
      PickedDocument(documentKey: entry.docKey, displayName: entry.displayName),
      ids,
      restore: true,
    );
    final reopenedView = reopened.allViews.single;
    expect(reopenedView.page, 4);
    await documents.remove(reopenedView, last: true)();

    final restored = await documents.restore((await snapshots.load())!);
    expect(restored.unavailable, isEmpty);
    final restoredView = restored.workspace.allViews.single;
    expect(restoredView.documentKey, key);
    expect(restoredView.page, 4);
    expect(documents.title(key), 'new.pdf');
    await documents.remove(restoredView, last: true)();
  });

  test(
    'rejects traversal and absolute paths without changing outside files',
    () async {
      await store.createFolder('', '内側');
      for (final path in [
        '../external.pdf',
        '内側/../../external.pdf',
        source.path,
        '/内側',
        '内側//x.pdf',
      ]) {
        await expectLater(
          store.pdfPath(path),
          throwsA(isA<LibraryException>()),
        );
      }
      await expectLater(
        store.importPdf(source.path, '..', 'copy.pdf'),
        throwsA(isA<LibraryException>()),
      );
      expect(await source.readAsString(), '%PDF-test');
    },
  );

  test(
    'rejects links at the root, inside the library, and inside a deletion',
    () async {
      await Link(root.path).create(sandbox.path);
      await expectLater(
        store.list('', LibrarySort.name),
        throwsA(isA<LibraryException>()),
      );
      await Link(root.path).delete();

      await store.createFolder('', 'folder');
      await Link('${root.path}/folder/outside').create(sandbox.path);
      await Link('${root.path}/link.pdf').create(source.path);
      expect(
        (await store.list('', LibrarySort.name)).map((entry) => entry.name),
        ['folder'],
      );
      await expectLater(
        store.list('folder/outside', LibrarySort.name),
        throwsA(isA<LibraryException>()),
      );
      await expectLater(
        store.pdfPath('link.pdf'),
        throwsA(isA<LibraryException>()),
      );
      await expectLater(
        store.countForDeletion(['folder']),
        throwsA(isA<LibraryException>()),
      );
      expect(await source.exists(), isTrue);
    },
    skip: Platform.isWindows,
  );

  test('validates names, UTF-8 length and duplicates', () async {
    for (final name in [
      '',
      '.',
      '..',
      'a/b',
      r'a\b',
      'a:b',
      'a\x00b',
      ' space',
      'a.',
      'あ' * 86,
    ]) {
      await expectLater(
        store.createFolder('', name),
        throwsA(isA<LibraryException>()),
      );
    }
    await store.createFolder('', 'あ' * 85);
    await store.createFolder('', 'Folder');
    await expectLater(
      store.createFolder('', 'folder'),
      throwsA(isA<LibraryException>()),
    );
    await store.importPdf(source.path, '', 'Report.pdf');
    await expectLater(store.rename('Report.pdf', 'folder'), completes);
    await expectLater(
      store.importPdf(source.path, '', '../bad.pdf'),
      throwsA(isA<LibraryException>()),
    );
  });

  test(
    'moves and renames folders and PDFs and counts recursive deletion',
    () async {
      await store.createFolder('', 'a');
      await store.createFolder('a', 'b');
      await store.createFolder('', 'target');
      final pdf = await store.importPdf(source.path, '', 'original.pdf');
      await store.rename(pdf, 'changed.PDF');
      await store.move(['changed.pdf'], 'a/b');
      await expectLater(
        store.move(['a'], 'a/b'),
        throwsA(isA<LibraryException>()),
      );
      await store.rename('a', 'renamed');
      await store.move(['renamed'], 'target');
      final selected = ['target/renamed'];
      expect(await store.countForDeletion(selected), 3);
      await expectLater(
        store.delete(selected, confirmedCount: 2),
        throwsA(isA<LibraryException>()),
      );
      expect(
        await File(await store.pdfPath('target/renamed/b/changed.pdf'))
            .readAsString(),
        '%PDF-test',
      );
      await store.delete(selected, confirmedCount: 3);
      expect(await store.list('target', LibrarySort.name), isEmpty);
      expect(await source.exists(), isTrue);
    },
  );

  test(
    'copies with sequence numbers without overwriting concurrent imports',
    () async {
      final names = await Future.wait([
        store.importPdf(source.path, '', 'report.pdf'),
        store.importPdf(source.path, '', 'Report.PDF'),
      ]);
      expect(names, ['report.pdf', 'Report (2).pdf']);
      final copy = await store.duplicate('report.pdf');
      expect(copy, 'report (3).pdf');
      expect(await File(await store.pdfPath(copy)).readAsString(), '%PDF-test');

      final long = '${'あ' * 83}.pdf';
      expect(await store.importPdf(source.path, '', long), long);
      expect(await store.duplicate(long), '${'あ' * 82} (2).pdf');
    },
  );

  test('sorts within folders and PDFs by name or newest first', () async {
    await store.createFolder('', 'folder');
    await store.importPdf(source.path, '', 'a.pdf');
    await store.importPdf(source.path, '', 'z.pdf');
    await File('${root.path}/a.pdf').setLastModified(DateTime(2020));
    await File('${root.path}/z.pdf').setLastModified(DateTime(2021));
    expect((await store.list('', LibrarySort.name)).map((e) => e.name), [
      'folder',
      'a.pdf',
      'z.pdf',
    ]);
    expect((await store.list('', LibrarySort.modified)).map((e) => e.name), [
      'folder',
      'z.pdf',
      'a.pdf',
    ]);
  });

  test('allows a case-only rename', () async {
    await store.importPdf(source.path, '', 'Report.pdf');
    await store.rename('Report.pdf', 'report');
    expect((await store.list('', LibrarySort.name)).single.name, 'report.pdf');
  });

  test(
    'rejects overlapping selections and destination name collisions',
    () async {
      await store.createFolder('', 'parent');
      await store.createFolder('parent', 'child');
      await store.createFolder('', 'target');
      await store.importPdf(source.path, '', 'Report.pdf');
      await store.importPdf(source.path, 'target', 'report.pdf');
      for (final selection in [
        ['parent', 'parent/child'],
        ['parent', 'Report.pdf'],
      ]) {
        await expectLater(
          store.move(selection, 'target'),
          throwsA(isA<LibraryException>()),
        );
        expect(
          (await store.list('parent', LibrarySort.name)).single.name,
          'child',
        );
        expect(
          (await store.list('target', LibrarySort.name)).single.name,
          'report.pdf',
        );
      }
    },
  );

  test(
    'rolls back in reverse order and continues after a rollback failure',
    () async {
      final fs = _FaultyFileSystem(root);
      store = LibraryStore(fs);
      await store.createFolder('', 'target');
      for (final name in ['a', 'b', 'c']) {
        await store.createFolder('', name);
      }
      fs.failRenameFrom.addAll(['c', 'target/b']);
      await expectLater(
        store.move(['a', 'b', 'c'], 'target'),
        throwsA(
          isA<LibraryException>().having(
            (error) => error.message,
            'message',
            contains('移動先に残っている可能性'),
          ),
        ),
      );
      expect(fs.renames, [
        ('a', 'target/a'),
        ('b', 'target/b'),
        ('c', 'target/c'),
        ('target/b', 'b'),
        ('target/a', 'a'),
      ]);
      expect(await fs.type('a'), FileSystemEntityType.directory);
      expect(await fs.type('target/b'), FileSystemEntityType.directory);
      expect(await fs.type('c'), FileSystemEntityType.directory);
    },
  );

  test('counts and deletes hidden and non-PDF children and reports partial failure', () async {
    final fs = _FaultyFileSystem(root);
    store = LibraryStore(fs);
    await store.createFolder('', 'folder');
    await File('${root.path}/folder/.hidden').create();
    await File('${root.path}/folder/notes.txt').create();
    expect(await store.list('folder', LibrarySort.name), isEmpty);
    expect(await store.countForDeletion(['folder']), 3);
    await store.delete(['folder'], confirmedCount: 3);
    expect(await fs.type('folder'), FileSystemEntityType.notFound);

    await store.createFolder('', 'first');
    await store.createFolder('', 'second');
    fs.failDeletePath = 'second';
    await expectLater(
      store.delete(['first', 'second'], confirmedCount: 2),
      throwsA(
        isA<LibraryException>().having(
          (error) => error.message,
          'message',
          contains('一部の項目が削除'),
        ),
      ),
    );
    expect(await fs.type('first'), FileSystemEntityType.notFound);
    expect(await fs.type('second'), FileSystemEntityType.directory);
  });

  test('a failed import leaves no destination or staging directory', () async {
    await expectLater(
      store.importPdf('${sandbox.path}/missing.pdf', '', 'report.pdf'),
      throwsA(isA<FileSystemException>()),
    );
    expect(await root.list().toList(), isEmpty);
  });

  test(
    'keeps combining marks with their base when truncating duplicate names',
    () async {
      final stem = '${'a' * 244}か\u3099';
      await store.importPdf(source.path, '', '$stem.pdf');
      expect(await store.duplicate('$stem.pdf'), '${'a' * 244} (2).pdf');
      final singleCluster = 'a${'\u0301' * 124}';
      await store.importPdf(source.path, '', '$singleCluster.pdf');
      final copy = await store.duplicate('$singleCluster.pdf');
      expect(copy, 'PDF (2).pdf');
      expect(await store.pdfPath(copy), '${root.path}/$copy');
    },
  );
}
