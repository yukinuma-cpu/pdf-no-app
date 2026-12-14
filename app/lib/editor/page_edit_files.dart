import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../library/library_store.dart';
import '../platform/file_access.dart';
import '../src/rust/api/editor_api.dart';
import 'page_history.dart';
import 'pdf_save_options.dart';

typedef SavedPdfValidator = Future<bool> Function(String path, int pageCount);

class SavedPdfValidationException implements Exception {
  const SavedPdfValidationException();
}

Future<bool> validateSavedPdf(String path, int pageCount) async {
  final document = await PdfDocument.openFile(
    path,
    useProgressiveLoading: false,
  );
  try {
    return document.pages.length == pageCount;
  } finally {
    await document.dispose();
  }
}

Future<void> requireValidSavedPdf(
  String path,
  int pageCount,
  SavedPdfValidator validate,
) async {
  final bool valid;
  try {
    valid = await validate(path, pageCount);
  } catch (_) {
    throw const SavedPdfValidationException();
  }
  if (!valid) {
    throw const SavedPdfValidationException();
  }
}

Future<void> writeBackVerifiedPdf(
  FileAccessApi access,
  String documentKey,
  String path, {
  required String expectedOriginal,
  required int pageCount,
  required SavedPdfValidator validate,
}) async {
  await requireValidSavedPdf(path, pageCount, validate);
  await access.writeBack(documentKey, path, expectedOriginal: expectedOriginal);
}

String pdfName(String name, {required String fallback}) {
  final sanitized = name.trim().replaceAll(RegExp(r'[/\\\x00-\x1f]'), '_');
  final base = sanitized
      .replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '')
      .trim();
  if (base.isEmpty) {
    return fallback;
  }
  return '$base.pdf';
}

/// Creates a durable app-local PDF. Each output has its own directory so that
/// equal display names cannot overwrite an earlier export.
Future<PickedDocument> createPdf(
  String name,
  Future<void> Function(String path) write, {
  required String fallback,
}) async {
  final support = await getApplicationSupportDirectory();
  final outputs = await Directory('${support.path}/pdf-outputs')
      .create(recursive: true);
  final directory = await outputs.createTemp('output-');
  final file = File('${directory.path}/${pdfName(name, fallback: fallback)}');
  try {
    await write(file.path);
    return PickedDocument(
      documentKey: file.uri.toString(),
      displayName: pdfName(name, fallback: fallback),
    );
  } catch (_) {
    await directory.delete(recursive: true);
    rethrow;
  }
}

Future<PickedDocument> savePdfCopy(
  PdfSaveOptions options,
  File source, {
  required String fallback,
}) async {
  if (options.destination == PdfSaveDestination.library) {
    final root = await conversionLibraryRoot();
    final store = LibraryStore(IoLibraryFileSystem(root));
    final relative = await store.importPdf(
      source.path,
      '',
      pdfName(options.name, fallback: fallback),
    );
    return PickedDocument(
      documentKey: File('${root.path}/$relative').uri.toString(),
      displayName: relative,
    );
  }
  return createPdf(options.name, (path) async {
    await source.copy(path);
  }, fallback: fallback);
}

Future<int> writePageEdits(
  String source,
  Iterable<PageEdit> edits,
  Future<void> Function(EditorSession editor) write, {
  String? workspace,
}) async {
  final editor = await EditorSession.openIn(path: source, workspace: workspace);
  var excludedWidgets = 0;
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
        case PageEditKind.duplicate:
          excludedWidgets += await editor.duplicate(pages: edit.indices);
        case PageEditKind.crop:
          final crop = edit.crop!;
          await editor.setCropBox(
            pages: edit.indices,
            left: crop.left,
            top: crop.top,
            right: crop.right,
            bottom: crop.bottom,
          );
        case PageEditKind.resetCrop:
          await editor.resetCropBox(pages: edit.indices);
        case PageEditKind.resize:
          final size = edit.size!;
          await editor.resizePages(
            pages: edit.indices,
            widthPt: size.widthPt,
            heightPt: size.heightPt,
            fit: size.contain ? 'contain' : 'none',
          );
        case PageEditKind.pageNumbers:
          final settings = edit.pageNumbers!;
          await editor.addPageNumbers(
            pages: edit.indices,
            format: settings.format,
            position: settings.position,
            fontSizePt: settings.fontSizePt,
            marginPt: settings.marginPt,
            startNumber: settings.startNumber,
          );
        case PageEditKind.textWatermark:
          final settings = edit.watermark!;
          await editor.addTextWatermark(
            pages: edit.indices,
            text: settings.text,
            fontSizePt: settings.fontSizePt,
            colorR: settings.colorR,
            colorG: settings.colorG,
            colorB: settings.colorB,
            opacity: settings.opacity,
            angleDeg: settings.angleDeg,
            position: settings.position,
          );
      }
    }
    await write(editor);
    return excludedWidgets;
  } finally {
    editor.dispose();
  }
}

Future<void> copyPdfForEditing(
  FileAccessApi access,
  String documentKey,
  File snapshot,
) async {
  final input = await access.openForRead(documentKey);
  try {
    await File(input.path).openRead().pipe(snapshot.openWrite());
  } finally {
    await access.close(input.handleId);
  }
}
