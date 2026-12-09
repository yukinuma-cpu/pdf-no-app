import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../platform/file_access.dart';
import '../src/rust/api/editor_api.dart';
import 'page_edit_files.dart';
import 'page_history.dart';
import 'page_organizer.dart';

typedef OrganizerResult = ({PageHistory history, PickedDocument? copy});

Future<OrganizerResult?> organizePdf(
  BuildContext context, {
  required String title,
  required String documentKey,
  required FileAccessApi access,
}) async {
  final temporary = await getTemporaryDirectory();
  final directory = await temporary.createTemp('page-organizer-');
  PdfDocument? document;
  try {
    final writable = await access.canWrite(documentKey);
    if (writable) await access.recoverWriteBack(documentKey);
    final source = File('${directory.path}/original.pdf');
    final input = await access.openForRead(documentKey);
    try {
      await File(input.path).openRead().pipe(source.openWrite());
    } finally {
      await access.close(input.handleId);
    }

    final editor = await EditorSession.open(path: source.path);
    final int count;
    try {
      count = await editor.pageCount();
    } finally {
      editor.dispose();
    }

    await pdfrxFlutterInitialize();
    final preview = document = await PdfDocument.openFile(
      source.path,
      useProgressiveLoading: false,
    );
    if (count == 0 || preview.pages.length != count) {
      throw StateError('The editor and preview disagree on the page count.');
    }
    if (!context.mounted) return null;
    final history = PageHistory(count);
    final route = MaterialPageRoute<OrganizerResult>(
      builder: (context) => PageOrganizer(
        title: title,
        history: history,
        thumbnail: (page) {
          final number = page.original;
          if (number != null) {
            return RotatedBox(
              quarterTurns: page.turns,
              child: PdfPageView(
                document: preview,
                pageNumber: number + 1,
                maximumDpi: 36,
              ),
            );
          }
          final size = preview.pages[page.sizeSource!];
          return RotatedBox(
            quarterTurns: page.turns,
            child: Center(
              child: AspectRatio(
                aspectRatio: size.width / size.height,
                child: const ColoredBox(color: Colors.white),
              ),
            ),
          );
        },
        onOverwrite: !writable
            ? null
            : () async {
                final path = '${directory.path}/edited.pdf';
                await writePageEdits(
                  source.path,
                  history.edits,
                  (editor) => editor.save(path: path),
                );
                await access.writeBack(
                  documentKey,
                  path,
                  expectedOriginal: source.path,
                );
                if (context.mounted) {
                  Navigator.pop(context, (history: history, copy: null));
                }
              },
        onSaveAs: (name) async {
          final copy = await createPdf(
            name,
            (path) => writePageEdits(
              source.path,
              history.edits,
              (editor) => editor.save(path: path),
            ),
          );
          if (context.mounted) {
            Navigator.pop(context, (history: history, copy: copy));
          }
        },
        onExtract: (pages, name) async {
          final output = await directory.createTemp('extract-');
          try {
            final path = '${output.path}/${pdfName(name)}';
            await writePageEdits(
              source.path,
              history.edits,
              (editor) => editor.extract(pages: pages, path: path),
            );
            await access.exportPdf(path);
          } finally {
            await output.delete(recursive: true);
          }
        },
      ),
    );
    final result = await Navigator.of(context).push(route);
    await route.completed;
    return result;
  } finally {
    try {
      await document?.dispose();
    } catch (error) {
      debugPrint('サムネイルの解放: $error');
    }
    try {
      await directory.delete(recursive: true);
    } catch (error) {
      debugPrint('ページ整理の一時ファイルの削除: $error');
    }
  }
}

Future<PickedDocument?> pickAndMergePdfs(
  BuildContext context,
  FileAccessApi access,
) async {
  final picked = await access.pickPdfs();
  if (picked.isEmpty || !context.mounted) return null;
  if (picked.length < 2) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('結合するPDFを2件以上選択してください。')));
    return null;
  }
  final order = picked.toList();
  final accepted = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('PDFの結合順'),
        content: SizedBox(
          width: 420,
          height: 280,
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            itemCount: order.length,
            onReorderItem: (from, to) =>
                setState(() => order.insert(to, order.removeAt(from))),
            itemBuilder: (context, index) {
              final item = order[index];
              return ListTile(
                key: ObjectKey(item),
                leading: Text('${index + 1}'),
                title: Text(item.displayName),
                trailing: ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Icon(Icons.drag_handle, semanticLabel: '結合順を変更'),
                  ),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('次へ'),
          ),
        ],
      ),
    ),
  );
  if (accepted != true || !context.mounted) return null;
  final name = await askPdfName(context, '結合.pdf');
  if (name == null || !context.mounted) return null;
  final inputs = <OpenedDocument>[];
  try {
    for (final item in order) {
      inputs.add(await access.openForRead(item.documentKey));
    }
    return await createPdf(
      name,
      (output) => mergePdfs(
        paths: inputs.map((input) => input.path).toList(),
        output: output,
      ),
    );
  } finally {
    await Future.wait(inputs.map((input) => access.close(input.handleId)));
  }
}
