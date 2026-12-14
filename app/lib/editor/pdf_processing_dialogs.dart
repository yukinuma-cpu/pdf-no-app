import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';

import 'package:material_ui/material_ui.dart';

import 'unsaved_edit_dialog.dart';

import '../src/rust/api/compress_api.dart';
import '../src/rust/api/imposition_api.dart';

enum ImpositionMode { nUp, booklet, margins }

enum PdfOutputAction { saveAs, overwrite }

typedef ImpositionSettings = ({
  ImpositionMode mode,
  int perSheet,
  ImpositionPaper paper,
  ImpositionOrientation orientation,
  ImpositionOrder order,
  bool rightBinding,
  List<double> margins,
  int pages,
});

Future<ImpositionSettings?> askImposition(
  BuildContext context,
  int sourcePages,
) {
  final l10n = AppLocalizations.of(context);
  final form = GlobalKey<FormState>();
  var mode = ImpositionMode.nUp;
  var perSheet = 2;
  var paper = ImpositionPaper.a4;
  var orientation = ImpositionOrientation.auto;
  var order = ImpositionOrder.leftToRight;
  var rightBinding = false;
  final margins = List.filled(4, '0');
  final edges = [l10n.topEdge, l10n.bottomEdge, l10n.leftEdge, l10n.rightEdge];
  return showDialog<ImpositionSettings>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final pages = switch (mode) {
          ImpositionMode.nUp => (sourcePages + perSheet - 1) ~/ perSheet,
          ImpositionMode.booklet => ((sourcePages + 3) ~/ 4) * 2,
          ImpositionMode.margins => sourcePages,
        };
        final tooManyPages = mode != ImpositionMode.margins && pages > 10000;
        return AlertDialog(
          title: Text(l10n.impositionTitle),
          scrollable: true,
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _choice(l10n.impositionMethod, mode, {
                  ImpositionMode.nUp: l10n.nUpMode,
                  ImpositionMode.booklet: l10n.bookletMode,
                  ImpositionMode.margins: l10n.adjustMargins,
                }, (value) => setState(() => mode = value)),
                if (mode == ImpositionMode.nUp)
                  _choice(l10n.pagesPerSheetSide, perSheet, {
                    2: '2',
                    4: '4',
                    6: '6',
                    9: '9',
                    16: '16',
                  }, (value) => setState(() => perSheet = value)),
                if (mode != ImpositionMode.margins)
                  _choice(l10n.paperSize, paper, {
                    ImpositionPaper.a4: 'A4',
                    ImpositionPaper.a3: 'A3',
                    ImpositionPaper.letter: l10n.letterPaper,
                    ImpositionPaper.source: l10n.matchFirstSourcePage,
                  }, (value) => setState(() => paper = value)),
                if (mode == ImpositionMode.nUp) ...[
                  _choice(l10n.paperOrientation, orientation, {
                    ImpositionOrientation.auto: l10n.automatic,
                    ImpositionOrientation.portrait: l10n.portrait,
                    ImpositionOrientation.landscape: l10n.landscape,
                  }, (value) => setState(() => orientation = value)),
                  _choice(l10n.pageOrder, order, {
                    ImpositionOrder.leftToRight: l10n.leftToRightThenDown,
                    ImpositionOrder.rightToLeft: l10n.rightToLeftThenDown,
                    ImpositionOrder.topToBottom: l10n.topToBottomThenRight,
                  }, (value) => setState(() => order = value)),
                ],
                if (mode == ImpositionMode.booklet)
                  _choice(l10n.bindingDirection, rightBinding, {
                    false: l10n.leftToRightBinding,
                    true: l10n.rightToLeftBinding,
                  }, (value) => setState(() => rightBinding = value)),
                if (mode == ImpositionMode.margins) ...[
                  Text(l10n.marginAdjustmentHint),
                  for (var i = 0; i < edges.length; i++)
                    TextFormField(
                      key: ValueKey(edges[i]),
                      initialValue: margins[i],
                      decoration: InputDecoration(
                        labelText: l10n.marginMillimeters(edges[i]),
                      ),
                      keyboardType: const TextInputType.numberWithOptions(
                        signed: true,
                        decimal: true,
                      ),
                      onChanged: (value) => margins[i] = value,
                      validator: (value) {
                        final mm = double.tryParse(value?.trim() ?? '');
                        if (mm == null || !mm.isFinite) {
                          return l10n.enterNumber;
                        }
                        if (mm.abs() * (72 / 25.4) > 10000) {
                          return l10n.adjustmentOutOfRange;
                        }
                        return null;
                      },
                    ),
                ],
                const SizedBox(height: 12),
                Text(l10n.processedPageCount(pages)),
                if (tooManyPages) Text(l10n.impositionPageLimit),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: tooManyPages
                  ? null
                  : () {
                      if (!form.currentState!.validate()) {
                        return;
                      }
                      Navigator.pop(context, (
                        mode: mode,
                        perSheet: perSheet,
                        paper: paper,
                        orientation: orientation,
                        order: order,
                        rightBinding: rightBinding,
                        margins: mode == ImpositionMode.margins
                            ? margins
                                  .map((value) => double.parse(value.trim()))
                                  .toList()
                            : <double>[],
                        pages: pages,
                      ));
                    },
              child: Text(l10n.runAction),
            ),
          ],
        );
      },
    ),
  );
}

Widget _choice<T>(
  String label,
  T selected,
  Map<T, String> labels,
  ValueChanged<T> onChanged,
) => InputDecorator(
  decoration: InputDecoration(labelText: label),
  child: DropdownButtonHideUnderline(
    child: DropdownButton<T>(
      isExpanded: true,
      value: selected,
      items: [
        for (final entry in labels.entries)
          DropdownMenuItem(
            value: entry.key,
            child: Text(entry.value, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (value) {
        if (value != null) {
          onChanged(value);
        }
      },
    ),
  ),
);

typedef CompressionSettings = ({CompressionPreset? preset});

Future<CompressionSettings?> askCompression(
  BuildContext context,
  int originalSize,
) {
  final l10n = AppLocalizations.of(context);
  var lossy = false;
  var preset = CompressionPreset.standard;
  return showDialog<CompressionSettings>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(l10n.compressionTitle),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.originalFileSize(_size(l10n, originalSize))),
            Text(l10n.compressionRequirements),
            const SizedBox(height: 12),
            _choice(l10n.compressionMethod, lossy, {
              false: l10n.losslessCompression,
              true: l10n.lossyCompression,
            }, (value) => setState(() => lossy = value)),
            if (lossy)
              _choice(l10n.imageQuality, preset, {
                CompressionPreset.highQuality: l10n.highQuality,
                CompressionPreset.standard: l10n.standardQuality,
                CompressionPreset.small: l10n.smallQuality,
              }, (value) => setState(() => preset = value)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, (preset: lossy ? preset : null)),
            child: Text(l10n.runAction),
          ),
        ],
      ),
    ),
  );
}

String _size(AppLocalizations l10n, int bytes) {
  final decimal = NumberFormat("0.0", l10n.localeName);
  if (bytes < 1024) return l10n.fileSizeBytes(bytes);
  if (bytes < 1024 * 1024) {
    return l10n.fileSizeKilobytes(decimal.format(bytes / 1024), bytes);
  }
  return l10n.fileSizeMegabytes(decimal.format(bytes / (1024 * 1024)), bytes);
}

Future<PdfOutputAction?> showCompressionResult(
  BuildContext context, {
  required int originalSize,
  required int resultSize,
  required bool writable,
  String? writeBackMessage,
  String? saveMessage,
}) {
  final l10n = AppLocalizations.of(context);
  final smaller = resultSize < originalSize;
  final reduction = smaller
      ? (originalSize - resultSize) / originalSize * 100
      : 0.0;
  return _showResult(
    context,
    title: l10n.compressionResult,
    content: [
      Text(l10n.originalFileSize(_size(l10n, originalSize))),
      Text(l10n.resultFileSize(_size(l10n, resultSize))),
      Text(
        l10n.compressionReduction(
          NumberFormat("0.0", l10n.localeName).format(reduction),
        ),
      ),
      if (!smaller) Text(l10n.compressionNoReduction),
    ],
    canSave: smaller,
    writable: writable,
    writeBackMessage: writeBackMessage,
    saveMessage: saveMessage,
  );
}

Future<PdfOutputAction?> showImpositionResult(
  BuildContext context, {
  required int pages,
  required int excludedAnnotations,
  required bool writable,
  String? writeBackMessage,
  String? saveMessage,
}) {
  final l10n = AppLocalizations.of(context);
  return _showResult(
    context,
    title: l10n.impositionResult,
    content: [
      Text(l10n.processedPageCount(pages)),
      if (excludedAnnotations > 0)
        Text(l10n.excludedAnnotations(excludedAnnotations)),
    ],
    canSave: true,
    writable: writable,
    writeBackMessage: writeBackMessage,
    saveMessage: saveMessage,
  );
}

Future<PdfOutputAction?> _showResult(
  BuildContext context, {
  required String title,
  required List<Widget> content,
  required bool canSave,
  required bool writable,
  String? writeBackMessage,
  String? saveMessage,
}) => showDialog<PdfOutputAction>(
  context: context,
  barrierDismissible: !canSave,
  builder: (context) {
    final l10n = AppLocalizations.of(context);
    Future<void> close() async {
      if (ModalRoute.of(context)?.isCurrent != true) return;
      if ((!canSave || await confirmDiscardPdfResult(context)) &&
          context.mounted) {
        Navigator.pop(context);
      }
    }

    return PopScope(
      canPop: !canSave,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && ModalRoute.of(context)?.isCurrent == true) await close();
      },
      child: AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ...content,
            if (writeBackMessage != null) Text(writeBackMessage),
            if (saveMessage != null) Text(saveMessage),
          ],
        ),
        actions: [
          TextButton(onPressed: close, child: Text(l10n.close)),
          if (canSave && writable && writeBackMessage == null)
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, PdfOutputAction.overwrite),
              child: Text(l10n.overwriteSave),
            ),
          if (canSave)
            FilledButton(
              onPressed: () => Navigator.pop(context, PdfOutputAction.saveAs),
              child: Text(l10n.saveUnderNewName),
            ),
        ],
      ),
    );
  },
);
