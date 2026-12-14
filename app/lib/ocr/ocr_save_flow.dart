import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../annotations/annotation_geometry.dart';
import '../editor/page_edit_files.dart';
import '../editor/page_organizer.dart';
import '../editor/pdf_action_messages.dart';
import '../l10n/app_localizations.dart';
import '../platform/file_access.dart';
import '../src/rust/api/annotation_api.dart';
import '../src/rust/api/editor_api.dart';
import '../src/rust/api/ocr_api.dart';
import 'ocr_adapter.dart';
import 'ocr_page.dart';

Future<PickedDocument?> showPdfOcr(
  BuildContext context, {
  required FileAccessApi access,
  required String documentKey,
  required String title,
  required int currentPage,
}) async {
  final l10n = AppLocalizations.of(context);
  final temporary = await getTemporaryDirectory();
  final directory = await temporary.createTemp('pdf-ocr-');
  try {
    final source = File('${directory.path}/source.pdf');
    await copyPdfForEditing(access, documentKey, source);
    String? saveRestriction;
    try {
      final editor = await EditorSession.open(path: source.path);
      editor.dispose();
    } catch (error) {
      debugPrint('OCR 保存の可否の確認: $error');
      final reason = pdfEditRestriction(l10n, error);
      saveRestriction = reason == null
          ? l10n.searchablePdfSaveUnavailable
          : l10n.searchablePdfSaveRestricted(reason);
    }
    final document = await PdfDocument.openFile(
      source.path,
      useProgressiveLoading: false,
    );
    try {
      if (!context.mounted) return null;
      Future<OcrResult>? pendingRecognition;
      final route = MaterialPageRoute<PickedDocument>(
        builder: (routeContext) => OcrPage(
          currentPage: currentPage.clamp(1, document.pages.length),
          pageCount: document.pages.length,
          recognizePage: (page, adapter) => pendingRecognition =
              recognizePdfPage(document.pages[page - 1], adapter),
          saveRestriction: saveRestriction,
          saveSearchable: saveRestriction != null
              ? null
              : (context, results, job, progress) async {
                  final base = title.replaceFirst(
                    RegExp(r'\.pdf$', caseSensitive: false),
                    '',
                  );
                  final name = await askPdfName(context, l10n.ocrPdfName(base));
                  if (name == null || !context.mounted) return null;
                  final (output, skipped) = await _save(
                    source.path,
                    document,
                    name,
                    l10n.defaultPdfFileName,
                    results,
                    job,
                    progress,
                  );
                  final summary = skipped == 0
                      ? ''
                      : l10n.skippedOcrPages(skipped);
                  if (output == null) return l10n.noOcrTextToAdd(summary);
                  if (routeContext.mounted) {
                    if (summary.isNotEmpty) {
                      ScaffoldMessenger.of(routeContext)
                          .showSnackBar(SnackBar(content: Text(summary)));
                    }
                    Navigator.pop(routeContext, output);
                  }
                  return null;
                },
        ),
      );
      final output = await Navigator.of(context).push(route);
      await route.completed;
      // A back action can close the screen while native OCR is still running.
      // Keep the snapshot alive until the last render/recognition completes.
      await pendingRecognition?.then<void>((_) {}, onError: (Object _) {});
      return output;
    } finally {
      await document.dispose();
    }
  } finally {
    try {
      await directory.delete(recursive: true);
    } on FileSystemException catch (error) {
      debugPrint('OCR の一時ファイルの削除: $error');
    }
  }
}

Future<(PickedDocument?, int)> _save(
  String source,
  PdfDocument document,
  String name,
  String fallback,
  Map<int, OcrResult> results,
  OcrJob job,
  void Function(int page, int total) progress,
) async {
  var skipped = 0;
  final pages = <OcrPageDto>[];
  final geometrySession = await AnnotationSession.open(path: source);
  try {
    final numbers = results.keys.toList()..sort();
    for (final (position, number) in numbers.indexed) {
      job.checkCancelled();
      progress(position + 1, numbers.length);
      final index = number - 1;
      // Count existing text even on pages where OCR produced no usable lines.
      final page = await document.pages[index].ensureLoaded();
      final existing = await page.loadText();
      job.checkCancelled();
      if (existing != null && existing.fullText.trim().isNotEmpty) {
        skipped++;
        continue;
      }
      final result = results[number]!;
      final size = result.imageSize;
      final blocks = result.searchableBlocks.toList();
      if (size == null || blocks.isEmpty) continue;
      final dto = await geometrySession.pageGeometry(page: index);
      final geometry = PageGeometry(
        cropBox: dto.cropBox,
        rotation: dto.rotation,
      );
      final lines = <OcrLineDto>[];
      for (final block in blocks) {
        final corners = block.pdfCorners(geometry, size);
        final xs = corners.map((point) => point.dx);
        final ys = corners.map((point) => point.dy);
        final left = xs.reduce(math.min);
        final right = xs.reduce(math.max);
        final bottom = ys.reduce(math.min);
        final top = ys.reduce(math.max);
        if (left >= right || bottom >= top) continue;
        final text = block.text.replaceAll(
          RegExp(r'[\x00-\x1f\x7f-\x9f]'),
          ' ',
        );
        if (text.trim().isEmpty) continue;
        lines.add(
          OcrLineDto(
            text: text,
            left: left,
            bottom: bottom,
            right: right,
            top: top,
          ),
        );
      }
      if (lines.isNotEmpty) pages.add(OcrPageDto(page: index, lines: lines));
    }
  } finally {
    geometrySession.dispose();
  }
  job.checkCancelled();
  if (pages.isEmpty) return (null, skipped);
  try {
    final copy = await createPdf(name, (output) async {
      job.checkCancelled();
      final updated = await saveSearchablePdf(
        source: source,
        output: output,
        pages: pages,
      );
      job.checkCancelled();
      skipped += pages.length - updated;
      if (updated == 0) throw const _NoSearchablePages();
      await requireValidSavedPdf(
        output,
        document.pages.length,
        validateSavedPdf,
      );
      job.checkCancelled();
    }, fallback: fallback);
    return (copy, skipped);
  } on _NoSearchablePages {
    return (null, skipped);
  }
}

class _NoSearchablePages implements Exception {
  const _NoSearchablePages();
}
