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

const impositionTitle = 'ページ集約・冊子・余白調整';
const compressionTitle = 'ファイルサイズを小さくする';

Future<ImpositionSettings?> askImposition(
  BuildContext context,
  int sourcePages,
) {
  final form = GlobalKey<FormState>();
  var mode = ImpositionMode.nUp;
  var perSheet = 2;
  var paper = ImpositionPaper.a4;
  var orientation = ImpositionOrientation.auto;
  var order = ImpositionOrder.leftToRight;
  var rightBinding = false;
  final margins = List.filled(4, '0');
  const edges = ['上', '下', '左', '右'];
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
          title: const Text(impositionTitle),
          scrollable: true,
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _choice('加工方法', mode, const {
                  ImpositionMode.nUp: 'ページ集約（N アップ）',
                  ImpositionMode.booklet: '冊子（中綴じ）',
                  ImpositionMode.margins: '余白調整',
                }, (value) => setState(() => mode = value)),
                if (mode == ImpositionMode.nUp)
                  _choice('用紙の片面に配置するページ数', perSheet, const {
                    2: '2',
                    4: '4',
                    6: '6',
                    9: '9',
                    16: '16',
                  }, (value) => setState(() => perSheet = value)),
                if (mode != ImpositionMode.margins)
                  _choice('用紙サイズ', paper, const {
                    ImpositionPaper.a4: 'A4',
                    ImpositionPaper.a3: 'A3',
                    ImpositionPaper.letter: 'レター',
                    ImpositionPaper.source: '元の先頭ページに合わせる',
                  }, (value) => setState(() => paper = value)),
                if (mode == ImpositionMode.nUp) ...[
                  _choice('用紙の向き', orientation, const {
                    ImpositionOrientation.auto: '自動',
                    ImpositionOrientation.portrait: '縦',
                    ImpositionOrientation.landscape: '横',
                  }, (value) => setState(() => orientation = value)),
                  _choice('ページ順', order, const {
                    ImpositionOrder.leftToRight: '左→右、上→下',
                    ImpositionOrder.rightToLeft: '右→左、上→下',
                    ImpositionOrder.topToBottom: '上→下、左→右',
                  }, (value) => setState(() => order = value)),
                ],
                if (mode == ImpositionMode.booklet)
                  _choice('綴じ方向', rightBinding, const {
                    false: '左綴じ',
                    true: '右綴じ',
                  }, (value) => setState(() => rightBinding = value)),
                if (mode == ImpositionMode.margins) ...[
                  const Text('正の値で広げ、負の値で狭めます。'),
                  for (var i = 0; i < edges.length; i++)
                    TextFormField(
                      key: ValueKey(edges[i]),
                      initialValue: margins[i],
                      decoration: InputDecoration(labelText: '${edges[i]}（mm）'),
                      keyboardType: const TextInputType.numberWithOptions(
                        signed: true,
                        decimal: true,
                      ),
                      onChanged: (value) => margins[i] = value,
                      validator: (value) {
                        final mm = double.tryParse(value?.trim() ?? '');
                        if (mm == null || !mm.isFinite) {
                          return '数値を入力してください。';
                        }
                        if (mm.abs() * (72 / 25.4) > 10000) {
                          return '調整できる範囲を超えています。';
                        }
                        return null;
                      },
                    ),
                ],
                const SizedBox(height: 12),
                Text('処理後のページ数 $pages ページ'),
                if (tooManyPages) const Text('処理後は10,000ページまでです。'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('キャンセル'),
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
              child: const Text('実行'),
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
  var lossy = false;
  var preset = CompressionPreset.standard;
  return showDialog<CompressionSettings>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text(compressionTitle),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('元のサイズ ${_size(originalSize)}'),
            const Text(
              '圧縮にはPDF全体を読み込むためのメモリと、作業用の空き容量が必要です。大きなPDFは分割してからお試しください。',
            ),
            const SizedBox(height: 12),
            _choice('処理方法', lossy, const {
              false: '画質そのまま（可逆）',
              true: '画像を圧縮（非可逆）',
            }, (value) => setState(() => lossy = value)),
            if (lossy)
              _choice('画質', preset, const {
                CompressionPreset.highQuality: '高',
                CompressionPreset.standard: '標準',
                CompressionPreset.small: '小さめ',
              }, (value) => setState(() => preset = value)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, (preset: lossy ? preset : null)),
            child: const Text('実行'),
          ),
        ],
      ),
    ),
  );
}

String _size(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB（$bytes B）';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB（$bytes B）';
}

Future<PdfOutputAction?> showCompressionResult(
  BuildContext context, {
  required int originalSize,
  required int resultSize,
  required bool writable,
  String? writeBackMessage,
  String? saveMessage,
}) {
  final smaller = resultSize < originalSize;
  final reduction = smaller
      ? (originalSize - resultSize) / originalSize * 100
      : 0.0;
  return _showResult(
    context,
    title: 'ファイルサイズの結果',
    content: [
      Text('元のサイズ ${_size(originalSize)}'),
      Text('結果のサイズ ${_size(resultSize)}'),
      Text('削減率 ${reduction.toStringAsFixed(1)}%'),
      if (!smaller) const Text('サイズが小さくならなかったため、元のファイルをそのまま残し、保存しません。'),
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
}) => _showResult(
  context,
  title: 'ページ加工の結果',
  content: [
    Text('処理後のページ数 $pages ページ'),
    if (excludedAnnotations > 0)
      Text('引き継げなかった注釈が $excludedAnnotations 件あります。'),
  ],
  canSave: true,
  writable: writable,
  writeBackMessage: writeBackMessage,
  saveMessage: saveMessage,
);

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
          TextButton(onPressed: close, child: const Text('閉じる')),
          if (canSave && writable && writeBackMessage == null)
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, PdfOutputAction.overwrite),
              child: const Text('上書き保存'),
            ),
          if (canSave)
            FilledButton(
              onPressed: () => Navigator.pop(context, PdfOutputAction.saveAs),
              child: const Text('別名で保存'),
            ),
        ],
      ),
    );
  },
);
