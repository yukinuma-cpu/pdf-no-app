import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../platform/file_access.dart';
import '../src/rust/api/compress_api.dart';
import '../src/rust/api/editor_api.dart';
import '../src/rust/api/imposition_api.dart';
import 'page_edit_files.dart';
import 'page_edit_flow.dart';
import 'page_organizer.dart';
import 'pdf_password_protection.dart';
import 'pdf_processing_dialogs.dart';
import 'pdf_save_options.dart';

typedef PdfProcessingResult = ({PickedDocument? copy});

Future<PdfProcessingResult?> processPdf(
  BuildContext context, {
  required String title,
  required String documentKey,
  required FileAccessApi access,
  required bool compress,
}) async {
  final writable = await checkPdfWriteAccess(context, access, documentKey);
  if (writable == null || !context.mounted) {
    return null;
  }

  final temporary = await getTemporaryDirectory();
  final directory = await temporary.createTemp('pdf-processing-');
  try {
    final source = File('${directory.path}/original.pdf');
    final output = File('${directory.path}/processed.pdf');
    await copyPdfForEditing(access, documentKey, source);
    final signed = await pdfHasDigitalSignature(path: source.path);
    if (!context.mounted) {
      return null;
    }
    if (signed) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('電子署名付きの PDF です'),
          content: const Text('電子署名付きの PDF は加工できません。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('閉じる'),
            ),
          ],
        ),
      );
      return null;
    }
    final pages = await validatePdf(path: source.path);
    if (!context.mounted) {
      return null;
    }

    final PdfOutputAction? action;
    final int outputPages;
    if (compress) {
      final originalSize = await source.length();
      if (!context.mounted) {
        return null;
      }
      final settings = await askCompression(context, originalSize);
      if (settings == null || !context.mounted) {
        return null;
      }
      final report = await _runProcessing(
        context,
        () => compressPdfFile(
          source: source.path,
          output: output.path,
          preset: settings.preset,
        ),
      );
      if (report == null || !context.mounted) {
        return null;
      }
      action = await showCompressionResult(
        context,
        originalSize: report.inputSize,
        resultSize: report.keptOriginal ? report.inputSize : report.outputSize,
        writable: writable,
      );
      outputPages = pages;
    } else {
      final settings = await askImposition(context, pages);
      if (settings == null || !context.mounted) {
        return null;
      }
      final report = await _runProcessing(
        context,
        () => _impose(settings, source.path, output.path),
      );
      if (report == null || !context.mounted) {
        return null;
      }
      if (report.pages != settings.pages) {
        throw const SavedPdfValidationException();
      }
      action = await showImpositionResult(
        context,
        pages: report.pages,
        excludedAnnotations: report.excludedAnnotations,
        writable: writable,
      );
      outputPages = report.pages;
    }

    if (action == null || !context.mounted) {
      return null;
    }
    switch (action) {
      case PdfOutputAction.overwrite:
        final confirmed = await confirmPageAction(
          context,
          '元のファイルを上書きしますか？',
          '上書き保存',
        );
        if (!confirmed || !context.mounted) {
          return null;
        }
        await writeBackVerifiedPdf(
          access,
          documentKey,
          output.path,
          expectedOriginal: source.path,
          pageCount: outputPages,
          validate: validateSavedPdf,
        );
        return (copy: null);
      case PdfOutputAction.saveAs:
        final base = title.replaceFirst(
          RegExp(r'\.pdf$', caseSensitive: false),
          '',
        );
        final suggested = '$base（${compress ? '圧縮' : '加工'}）.pdf';
        final PdfSaveOptions? options;
        if (compress) {
          final name = await askPdfName(context, suggested);
          options = name == null ? null : (name: name, protection: null);
        } else {
          options = await askPdfSaveOptions(context, suggested);
        }
        if (options == null || !context.mounted) {
          return null;
        }
        await requireValidSavedPdf(output.path, outputPages, validateSavedPdf);
        final protection = options.protection;
        if (protection != null) {
          await protectSavedPdf(output.path, protection);
        }
        final copy = await createPdf(options.name, (path) async {
          await output.copy(path);
        });
        return (copy: copy);
    }
  } finally {
    try {
      await directory.delete(recursive: true);
    } catch (error) {
      debugPrint('PDF加工の一時ファイルの削除: $error');
    }
  }
}

Future<ImpositionReport> _impose(
  ImpositionSettings settings,
  String source,
  String output,
) => switch (settings.mode) {
  ImpositionMode.nUp => imposeNUp(
    source: source,
    output: output,
    perSheet: settings.perSheet,
    paper: settings.paper,
    orientation: settings.orientation,
    order: settings.order,
  ),
  ImpositionMode.booklet => imposeBooklet(
    source: source,
    output: output,
    paper: settings.paper,
    rightBinding: settings.rightBinding,
  ),
  ImpositionMode.margins => adjustPdfMargins(
    source: source,
    output: output,
    topMm: settings.margins[0],
    bottomMm: settings.margins[1],
    leftMm: settings.margins[2],
    rightMm: settings.margins[3],
  ),
};

Future<T?> _runProcessing<T>(
  BuildContext context,
  Future<T> Function() run,
) async {
  final cancelled = ValueNotifier(false);
  final finished = ValueNotifier(false);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: ValueListenableBuilder<bool>(
        valueListenable: cancelled,
        builder: (context, cancelling, _) => AlertDialog(
          title: Text(cancelling ? 'キャンセル処理中…' : 'PDFを処理中…'),
          content: const LinearProgressIndicator(),
          actions: [
            ValueListenableBuilder<bool>(
              valueListenable: finished,
              builder: (context, done, _) => TextButton(
                onPressed: cancelling || done
                    ? null
                    : () => cancelled.value = true,
                child: const Text('キャンセル'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  final navigator = Navigator.of(context, rootNavigator: true);
  final dismissed = navigator.push(route);
  try {
    try {
      final result = await run();
      return route.isActive && !cancelled.value ? result : null;
    } catch (_) {
      if (!route.isActive || cancelled.value) {
        return null;
      }
      rethrow;
    }
  } finally {
    finished.value = true;
    if (navigator.mounted && route.isActive) {
      if (route.isCurrent) {
        navigator.pop();
      } else {
        navigator.removeRoute(route);
      }
    }
    await dismissed;
    await route.completed;
    finished.dispose();
    cancelled.dispose();
  }
}
