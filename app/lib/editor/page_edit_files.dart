import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../platform/file_access.dart';
import '../src/rust/api/editor_api.dart';
import 'page_history.dart';

String pdfName(String name) {
  final sanitized = name.trim().replaceAll(RegExp(r'[/\\\x00-\x1f]'), '_');
  final base = sanitized
      .replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '')
      .trim();
  if (base.isEmpty) return '文書.pdf';
  return '$base.pdf';
}

/// Creates a durable app-local PDF. Each output has its own directory so that
/// equal display names cannot overwrite an earlier export.
Future<PickedDocument> createPdf(
  String name,
  Future<void> Function(String path) write,
) async {
  final support = await getApplicationSupportDirectory();
  final outputs = await Directory('${support.path}/pdf-outputs')
      .create(recursive: true);
  final directory = await outputs.createTemp('output-');
  final file = File('${directory.path}/${pdfName(name)}');
  try {
    await write(file.path);
    return PickedDocument(
      documentKey: file.uri.toString(),
      displayName: pdfName(name),
    );
  } catch (_) {
    await directory.delete(recursive: true);
    rethrow;
  }
}

Future<void> writePageEdits(
  String source,
  Iterable<PageEdit> edits,
  Future<void> Function(EditorSession editor) write,
) async {
  final editor = await EditorSession.open(path: source);
  try {
    for (final edit in edits) {
      switch (edit.kind) {
        case PageEditKind.rotate:
          await editor.rotate(pages: edit.indices, degrees: 90 * edit.turns);
        case PageEditKind.delete:
          await editor.delete(pages: edit.indices);
        case PageEditKind.reorder:
          await editor.reorder(order: edit.indices);
        case PageEditKind.insertBlank:
          await editor.insertBlank(index: edit.indices.single);
      }
    }
    await write(editor);
  } finally {
    editor.dispose();
  }
}
