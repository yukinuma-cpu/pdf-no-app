import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/library/library_store.dart';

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
}
