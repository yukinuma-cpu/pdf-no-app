import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'page_history.dart';
import 'page_ranges.dart';

enum _SplitMode { ranges, count, selection }

Future<List<PageRange>?> askSplitRanges(
  BuildContext context,
  int count,
  List<int> selected,
) {
  var mode = _SplitMode.ranges;
  var ranges = '';
  var size = '1';
  String? error;
  return showDialog<List<PageRange>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('PDFを分割'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButton<_SplitMode>(
              value: mode,
              items: const [
                DropdownMenuItem(
                  value: _SplitMode.ranges,
                  child: Text('ページ範囲'),
                ),
                DropdownMenuItem(
                  value: _SplitMode.count,
                  child: Text('N ページごと'),
                ),
                DropdownMenuItem(
                  value: _SplitMode.selection,
                  child: Text('選択ページごと'),
                ),
              ],
              onChanged: (value) {
                setState(() {
                  mode = value!;
                  error = null;
                });
              },
            ),
            if (mode == _SplitMode.ranges)
              TextFormField(
                key: const ValueKey(_SplitMode.ranges),
                initialValue: ranges,
                decoration: const InputDecoration(
                  labelText: 'ページ範囲',
                  hintText: '1-3, 4-10',
                ),
                onChanged: (value) => ranges = value,
              ),
            if (mode == _SplitMode.count)
              TextFormField(
                key: const ValueKey(_SplitMode.count),
                initialValue: size,
                decoration: const InputDecoration(labelText: '1ファイルのページ数'),
                keyboardType: TextInputType.number,
                onChanged: (value) => size = value,
              ),
            if (error != null) Text(error!),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: mode == _SplitMode.selection && selected.isEmpty
                ? null
                : () {
                    try {
                      final result = switch (mode) {
                        _SplitMode.ranges => parsePageRanges(ranges, count),
                        _SplitMode.count => splitEvery(
                          count,
                          int.tryParse(size.trim()) ?? 0,
                        ),
                        _SplitMode.selection => splitSelected(selected),
                      };
                      Navigator.pop(context, result);
                    } on FormatException catch (exception) {
                      setState(() {
                        error = exception.message;
                      });
                    }
                  },
            child: const Text('次へ'),
          ),
        ],
      ),
    ),
  );
}

const _paperSizes = <String, Size>{
  'A4': Size(210, 297),
  'A5': Size(148, 210),
  'B5': Size(182, 257),
  'レター': Size(215.9, 279.4),
};

Future<PageSizeChange?> askPageSize(BuildContext context) {
  var paper = 'A4';
  var landscape = false;
  var contain = true;
  var widthText = '210';
  var heightText = '297';
  String? error;
  return showDialog<PageSizeChange>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('ページサイズ'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButton<String>(
              value: paper,
              items: [
                for (final name in [..._paperSizes.keys, 'カスタム'])
                  DropdownMenuItem(value: name, child: Text(name)),
              ],
              onChanged: (value) {
                setState(() {
                  paper = value!;
                  error = null;
                });
              },
            ),
            if (paper == 'カスタム') ...[
              TextFormField(
                initialValue: widthText,
                decoration: const InputDecoration(labelText: '幅 (mm)'),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (value) => widthText = value,
              ),
              TextFormField(
                initialValue: heightText,
                decoration: const InputDecoration(labelText: '高さ (mm)'),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (value) => heightText = value,
              ),
            ],
            SwitchListTile(
              title: Text(landscape ? '横向き' : '縦向き'),
              value: landscape,
              onChanged: (value) {
                setState(() {
                  landscape = value;
                });
              },
            ),
            SwitchListTile(
              title: Text(contain ? '内容を合わせる' : 'そのまま'),
              value: contain,
              onChanged: (value) {
                setState(() {
                  contain = value;
                });
              },
            ),
            if (error != null) Text(error!),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () {
              const pointsPerMm = 72 / 25.4;
              final preset = _paperSizes[paper];
              final width =
                  (preset?.width ?? double.tryParse(widthText) ?? 0) *
                  pointsPerMm;
              final height =
                  (preset?.height ?? double.tryParse(heightText) ?? 0) *
                  pointsPerMm;
              if (!width.isFinite ||
                  !height.isFinite ||
                  width <= 0 ||
                  height <= 0) {
                setState(() {
                  error = '幅と高さに正の数値を入力してください。';
                });
                return;
              }
              final swap = landscape ? width < height : width > height;
              Navigator.pop(context, (
                widthPt: swap ? height : width,
                heightPt: swap ? width : height,
                contain: contain,
              ));
            },
            child: const Text('適用'),
          ),
        ],
      ),
    ),
  );
}

typedef CropChoice = ({Rect? rect});

Future<CropChoice?> askPageCrop(
  BuildContext context,
  Size size,
  Widget preview,
) async {
  var crop = const Rect.fromLTRB(0.05, 0.05, 0.95, 0.95);
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<CropChoice>(
    context: context,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('トリミング'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        scrollable: true,
        content: SizedBox(
          width: math.min(460.0, MediaQuery.sizeOf(context).width - 80),
          height: MediaQuery.sizeOf(context).height * 0.48,
          child: Center(
            child: AspectRatio(
              aspectRatio: size.aspectRatio,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final height = constraints.maxHeight;
                  final frame = Rect.fromLTRB(
                    crop.left * width,
                    crop.top * height,
                    crop.right * width,
                    crop.bottom * height,
                  );
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(child: preview),
                      Positioned.fromRect(
                        rect: frame,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: Theme.of(context).colorScheme.primary,
                                width: 2,
                              ),
                            ),
                          ),
                        ),
                      ),
                      for (final left in [true, false])
                        for (final top in [true, false])
                          Positioned(
                            left: (left ? frame.left : frame.right) - 18,
                            top: (top ? frame.top : frame.bottom) - 18,
                            width: 36,
                            height: 36,
                            child: GestureDetector(
                              key: ValueKey((left, top)),
                              behavior: HitTestBehavior.opaque,
                              onPanUpdate: (event) {
                                final dx = event.delta.dx / width;
                                final dy = event.delta.dy / height;
                                setState(() {
                                  crop = Rect.fromLTRB(
                                    left
                                        ? (crop.left + dx).clamp(
                                            0.0,
                                            crop.right - 0.02,
                                          )
                                        : crop.left,
                                    top
                                        ? (crop.top + dy).clamp(
                                            0.0,
                                            crop.bottom - 0.02,
                                          )
                                        : crop.top,
                                    left
                                        ? crop.right
                                        : (crop.right + dx).clamp(
                                            crop.left + 0.02,
                                            1.0,
                                          ),
                                    top
                                        ? crop.bottom
                                        : (crop.bottom + dy).clamp(
                                            crop.top + 0.02,
                                            1.0,
                                          ),
                                  );
                                });
                              },
                              child: Center(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const SizedBox.square(dimension: 14),
                                ),
                              ),
                            ),
                          ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, (rect: null)),
            child: const Text('リセット'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, (
              rect: Rect.fromLTRB(
                crop.left * size.width,
                crop.top * size.height,
                crop.right * size.width,
                crop.bottom * size.height,
              ),
            )),
            child: const Text('適用'),
          ),
        ],
      ),
    ),
  );
  final choice = await navigator.push(route);
  await route.completed;
  return choice;
}

const _pageNumberFormats = <String, String>{
  '{n}': '1, 2, 3 ({n})',
  '{n} / {total}': '1 / 10 ({n} / {total})',
  '- {n} -': '- 1 - (- {n} -)',
};

const _pageNumberPositions = <String, String>{
  'top_left': '左上',
  'top_center': '上中央',
  'top_right': '右上',
  'bottom_left': '左下',
  'bottom_center': '下中央',
  'bottom_right': '右下',
};

PageNumberSettings parsePageNumberInput({
  required String format,
  required String position,
  required String fontSizeText,
  required String marginText,
  required String startNumberText,
}) {
  if (!_pageNumberFormats.containsKey(format)) {
    throw const FormatException('書式を選択してください。');
  }
  if (!_pageNumberPositions.containsKey(position)) {
    throw const FormatException('位置を選択してください。');
  }
  final fontSize = double.tryParse(fontSizeText.trim());
  if (fontSize == null ||
      !fontSize.isFinite ||
      fontSize <= 0 ||
      fontSize > 1000) {
    throw const FormatException('文字サイズは 0 より大きく 1000 以下の数値で入力してください。');
  }
  final margin = double.tryParse(marginText.trim());
  if (margin == null || !margin.isFinite || margin < 0 || margin > 10000) {
    throw const FormatException('余白は 0 以上 10000 以下の数値で入力してください。');
  }
  final startNumber = int.tryParse(startNumberText.trim());
  if (startNumber == null || startNumber < 1) {
    throw const FormatException('開始番号は 1 以上の整数を入力してください。');
  }
  return (
    format: format,
    position: position,
    fontSizePt: fontSize,
    marginPt: margin,
    startNumber: startNumber,
  );
}

Future<PageNumberSettings?> askPageNumbers(BuildContext context) {
  var format = '{n}';
  var position = 'bottom_center';
  var fontSizeText = '12';
  var marginText = '24';
  var startNumberText = '1';
  String? error;
  return showDialog<PageNumberSettings>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('ページ番号'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              isExpanded: true,
              key: const ValueKey('page-number-format'),
              initialValue: format,
              decoration: const InputDecoration(labelText: '書式'),
              items: [
                for (final entry in _pageNumberFormats.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(entry.value, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) {
                setState(() {
                  format = value ?? format;
                  error = null;
                });
              },
            ),
            DropdownButtonFormField<String>(
              isExpanded: true,
              key: const ValueKey('page-number-position'),
              initialValue: position,
              decoration: const InputDecoration(labelText: '位置'),
              items: [
                for (final entry in _pageNumberPositions.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(entry.value, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) {
                setState(() {
                  position = value ?? position;
                  error = null;
                });
              },
            ),
            TextFormField(
              key: const ValueKey('page-number-font-size'),
              initialValue: fontSizeText,
              decoration: const InputDecoration(labelText: '文字サイズ (pt)'),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (value) => fontSizeText = value,
            ),
            TextFormField(
              key: const ValueKey('page-number-margin'),
              initialValue: marginText,
              decoration: const InputDecoration(labelText: '余白 (pt)'),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (value) => marginText = value,
            ),
            TextFormField(
              key: const ValueKey('page-number-start'),
              initialValue: startNumberText,
              decoration: const InputDecoration(labelText: '開始番号'),
              keyboardType: TextInputType.number,
              onChanged: (value) => startNumberText = value,
            ),
            if (error != null) Text(error!),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () {
              try {
                final settings = parsePageNumberInput(
                  format: format,
                  position: position,
                  fontSizeText: fontSizeText,
                  marginText: marginText,
                  startNumberText: startNumberText,
                );
                Navigator.pop(context, settings);
              } on FormatException catch (exception) {
                setState(() {
                  error = exception.message;
                });
              }
            },
            child: const Text('適用'),
          ),
        ],
      ),
    ),
  );
}

enum _WatermarkColor {
  gray('グレー', 0.5, 0.5, 0.5),
  black('黒', 0.0, 0.0, 0.0),
  red('赤', 0.85, 0.15, 0.15),
  blue('青', 0.15, 0.35, 0.85),
  green('緑', 0.15, 0.55, 0.25);

  const _WatermarkColor(this.label, this.r, this.g, this.b);

  final String label;
  final double r;
  final double g;
  final double b;
}

const _watermarkPositions = <String, String>{'center': '中央', 'tiled': 'タイル'};

WatermarkSettings parseWatermarkInput({
  required String text,
  required String fontSizeText,
  required double colorR,
  required double colorG,
  required double colorB,
  required String opacityPercentText,
  required String angleText,
  required String position,
}) {
  if (text.trim().isEmpty) {
    throw const FormatException('透かしの文字を入力してください。');
  }
  final fontSize = double.tryParse(fontSizeText.trim());
  if (fontSize == null ||
      !fontSize.isFinite ||
      fontSize <= 0 ||
      fontSize > 1000) {
    throw const FormatException('文字サイズは 0 より大きく 1000 以下の数値で入力してください。');
  }
  for (final channel in [colorR, colorG, colorB]) {
    if (!channel.isFinite || channel < 0 || channel > 1) {
      throw const FormatException('色の値が不正です。');
    }
  }
  final opacityPercent = double.tryParse(opacityPercentText.trim());
  if (opacityPercent == null ||
      !opacityPercent.isFinite ||
      opacityPercent < 0 ||
      opacityPercent > 100) {
    throw const FormatException('不透明度は 0〜100 の数値で入力してください。');
  }
  final angle = double.tryParse(angleText.trim());
  if (angle == null || !angle.isFinite || angle < -360 || angle > 360) {
    throw const FormatException('角度は -360〜360 の数値で入力してください。');
  }
  if (!_watermarkPositions.containsKey(position)) {
    throw const FormatException('配置を選択してください。');
  }
  return (
    text: text,
    fontSizePt: fontSize,
    colorR: colorR,
    colorG: colorG,
    colorB: colorB,
    opacity: opacityPercent / 100.0,
    angleDeg: angle,
    position: position,
  );
}

Future<WatermarkSettings?> askTextWatermark(BuildContext context) {
  var text = '';
  var fontSizeText = '48';
  var color = _WatermarkColor.gray;
  var opacityPercentText = '25';
  var angleText = '45';
  var position = 'center';
  String? error;
  return showDialog<WatermarkSettings>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('透かし'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              key: const ValueKey('watermark-text'),
              initialValue: text,
              decoration: const InputDecoration(
                labelText: '透かし文字',
                hintText: '社外秘 / CONFIDENTIAL',
              ),
              onChanged: (value) => text = value,
            ),
            TextFormField(
              key: const ValueKey('watermark-font-size'),
              initialValue: fontSizeText,
              decoration: const InputDecoration(labelText: '文字サイズ (pt)'),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (value) => fontSizeText = value,
            ),
            DropdownButtonFormField<_WatermarkColor>(
              isExpanded: true,
              key: const ValueKey('watermark-color'),
              initialValue: color,
              decoration: const InputDecoration(labelText: '色'),
              items: [
                for (final option in _WatermarkColor.values)
                  DropdownMenuItem(value: option, child: Text(option.label)),
              ],
              onChanged: (value) {
                setState(() {
                  color = value ?? color;
                  error = null;
                });
              },
            ),
            TextFormField(
              key: const ValueKey('watermark-opacity'),
              initialValue: opacityPercentText,
              decoration: const InputDecoration(labelText: '不透明度 (%)'),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (value) => opacityPercentText = value,
            ),
            TextFormField(
              key: const ValueKey('watermark-angle'),
              initialValue: angleText,
              decoration: const InputDecoration(labelText: '角度 (°)'),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              onChanged: (value) => angleText = value,
            ),
            DropdownButtonFormField<String>(
              isExpanded: true,
              key: const ValueKey('watermark-position'),
              initialValue: position,
              decoration: const InputDecoration(labelText: '配置'),
              items: [
                for (final entry in _watermarkPositions.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(entry.value, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) {
                setState(() {
                  position = value ?? position;
                  error = null;
                });
              },
            ),
            if (error != null) Text(error!),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () {
              try {
                final settings = parseWatermarkInput(
                  text: text,
                  fontSizeText: fontSizeText,
                  colorR: color.r,
                  colorG: color.g,
                  colorB: color.b,
                  opacityPercentText: opacityPercentText,
                  angleText: angleText,
                  position: position,
                );
                Navigator.pop(context, settings);
              } on FormatException catch (exception) {
                setState(() {
                  error = exception.message;
                });
              }
            },
            child: const Text('適用'),
          ),
        ],
      ),
    ),
  );
}
