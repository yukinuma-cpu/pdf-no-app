import '../l10n/app_localizations.dart';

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
  final l10n = AppLocalizations.of(context);
  var mode = _SplitMode.ranges;
  var ranges = '';
  var size = '1';
  String? error;
  return showDialog<List<PageRange>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(l10n.splitPdf),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButton<_SplitMode>(
              value: mode,
              items: [
                DropdownMenuItem(
                  value: _SplitMode.ranges,
                  child: Text(l10n.pageRange),
                ),
                DropdownMenuItem(
                  value: _SplitMode.count,
                  child: Text(l10n.splitEveryNPages),
                ),
                DropdownMenuItem(
                  value: _SplitMode.selection,
                  child: Text(l10n.splitSelectedPages),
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
                decoration: InputDecoration(
                  labelText: l10n.pageRange,
                  hintText: '1-3, 4-10',
                ),
                onChanged: (value) => ranges = value,
              ),
            if (mode == _SplitMode.count)
              TextFormField(
                key: const ValueKey(_SplitMode.count),
                initialValue: size,
                decoration: InputDecoration(labelText: l10n.pagesPerFile),
                keyboardType: TextInputType.number,
                onChanged: (value) => size = value,
              ),
            if (error != null) Text(error!),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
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
                        error = _pageEditError(l10n, exception);
                      });
                    }
                  },
            child: Text(l10n.next),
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
  'letter': Size(215.9, 279.4),
};

Future<PageSizeChange?> askPageSize(BuildContext context) {
  final l10n = AppLocalizations.of(context);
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
        title: Text(l10n.pageSize),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButton<String>(
              value: paper,
              items: [
                for (final name in [..._paperSizes.keys, 'custom'])
                  DropdownMenuItem(
                    value: name,
                    child: Text(switch (name) {
                      'letter' => l10n.letterPaper,
                      'custom' => l10n.customPaper,
                      _ => name,
                    }),
                  ),
              ],
              onChanged: (value) {
                setState(() {
                  paper = value!;
                  error = null;
                });
              },
            ),
            if (paper == 'custom') ...[
              TextFormField(
                initialValue: widthText,
                decoration: InputDecoration(labelText: l10n.widthMm),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (value) => widthText = value,
              ),
              TextFormField(
                initialValue: heightText,
                decoration: InputDecoration(labelText: l10n.heightMm),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (value) => heightText = value,
              ),
            ],
            SwitchListTile(
              title: Text(
                landscape
                    ? l10n.landscapeOrientation
                    : l10n.portraitOrientation,
              ),
              value: landscape,
              onChanged: (value) {
                setState(() {
                  landscape = value;
                });
              },
            ),
            SwitchListTile(
              title: Text(contain ? l10n.fitPageContent : l10n.keepPageContent),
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
            child: Text(l10n.cancel),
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
                  error = l10n.invalidPageDimensions;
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
            child: Text(l10n.apply),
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
  final l10n = AppLocalizations.of(context);
  var crop = const Rect.fromLTRB(0.05, 0.05, 0.95, 0.95);
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<CropChoice>(
    context: context,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(l10n.crop),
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
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, (rect: null)),
            child: Text(l10n.reset),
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
            child: Text(l10n.apply),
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

Map<String, String> _pageNumberPositions(AppLocalizations l10n) => {
  'top_left': l10n.topLeft,
  'top_center': l10n.topCenter,
  'top_right': l10n.topRight,
  'bottom_left': l10n.bottomLeft,
  'bottom_center': l10n.bottomCenter,
  'bottom_right': l10n.bottomRight,
};

PageNumberSettings parsePageNumberInput({
  required String format,
  required String position,
  required String fontSizeText,
  required String marginText,
  required String startNumberText,
}) {
  if (!_pageNumberFormats.containsKey(format)) {
    throw const FormatException('chooseNumberFormat');
  }
  if (!const {
    'top_left',
    'top_center',
    'top_right',
    'bottom_left',
    'bottom_center',
    'bottom_right',
  }.contains(position)) {
    throw const FormatException('chooseNumberPosition');
  }
  final fontSize = double.tryParse(fontSizeText.trim());
  if (fontSize == null ||
      !fontSize.isFinite ||
      fontSize <= 0 ||
      fontSize > 1000) {
    throw const FormatException('fontSizeOutOfRange');
  }
  final margin = double.tryParse(marginText.trim());
  if (margin == null || !margin.isFinite || margin < 0 || margin > 10000) {
    throw const FormatException('marginOutOfRange');
  }
  final startNumber = int.tryParse(startNumberText.trim());
  if (startNumber == null || startNumber < 1) {
    throw const FormatException('startNumberOutOfRange');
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
  final l10n = AppLocalizations.of(context);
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
        title: Text(l10n.pageNumber),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              isExpanded: true,
              key: const ValueKey('page-number-format'),
              initialValue: format,
              decoration: InputDecoration(labelText: l10n.numberFormat),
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
              decoration: InputDecoration(labelText: l10n.position),
              items: [
                for (final entry in _pageNumberPositions(l10n).entries)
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
              decoration: InputDecoration(labelText: l10n.fontSizePt),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (value) => fontSizeText = value,
            ),
            TextFormField(
              key: const ValueKey('page-number-margin'),
              initialValue: marginText,
              decoration: InputDecoration(labelText: l10n.marginPoints),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (value) => marginText = value,
            ),
            TextFormField(
              key: const ValueKey('page-number-start'),
              initialValue: startNumberText,
              decoration: InputDecoration(labelText: l10n.startNumber),
              keyboardType: TextInputType.number,
              onChanged: (value) => startNumberText = value,
            ),
            if (error != null) Text(error!),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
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
                  error = _pageEditError(l10n, exception);
                });
              }
            },
            child: Text(l10n.apply),
          ),
        ],
      ),
    ),
  );
}

enum _WatermarkColor {
  gray(0.5, 0.5, 0.5),
  black(0.0, 0.0, 0.0),
  red(0.85, 0.15, 0.15),
  blue(0.15, 0.35, 0.85),
  green(0.15, 0.55, 0.25);

  const _WatermarkColor(this.r, this.g, this.b);

  String label(AppLocalizations l10n) => switch (this) {
    gray => l10n.gray,
    black => l10n.black,
    red => l10n.red,
    blue => l10n.blue,
    green => l10n.green,
  };
  final double r;
  final double g;
  final double b;
}

Map<String, String> _watermarkPositions(AppLocalizations l10n) =>
    <String, String>{'center': l10n.centerPosition, 'tiled': l10n.tilePosition};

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
    throw const FormatException('enterWatermarkText');
  }
  final fontSize = double.tryParse(fontSizeText.trim());
  if (fontSize == null ||
      !fontSize.isFinite ||
      fontSize <= 0 ||
      fontSize > 1000) {
    throw const FormatException('fontSizeOutOfRange');
  }
  for (final channel in [colorR, colorG, colorB]) {
    if (!channel.isFinite || channel < 0 || channel > 1) {
      throw const FormatException('invalidColor');
    }
  }
  final opacityPercent = double.tryParse(opacityPercentText.trim());
  if (opacityPercent == null ||
      !opacityPercent.isFinite ||
      opacityPercent < 0 ||
      opacityPercent > 100) {
    throw const FormatException('opacityOutOfRange');
  }
  final angle = double.tryParse(angleText.trim());
  if (angle == null || !angle.isFinite || angle < -360 || angle > 360) {
    throw const FormatException('angleOutOfRange');
  }
  if (!const {'center', 'tiled'}.contains(position)) {
    throw const FormatException('chooseWatermarkPosition');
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
  final l10n = AppLocalizations.of(context);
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
        title: Text(l10n.watermark),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              key: const ValueKey('watermark-text'),
              initialValue: text,
              decoration: InputDecoration(
                labelText: l10n.watermarkText,
                hintText: l10n.watermarkExample,
              ),
              onChanged: (value) => text = value,
            ),
            TextFormField(
              key: const ValueKey('watermark-font-size'),
              initialValue: fontSizeText,
              decoration: InputDecoration(labelText: l10n.fontSizePt),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (value) => fontSizeText = value,
            ),
            DropdownButtonFormField<_WatermarkColor>(
              isExpanded: true,
              key: const ValueKey('watermark-color'),
              initialValue: color,
              decoration: InputDecoration(labelText: l10n.color),
              items: [
                for (final option in _WatermarkColor.values)
                  DropdownMenuItem(
                    value: option,
                    child: Text(option.label(l10n)),
                  ),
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
              decoration: InputDecoration(labelText: l10n.opacityPercent),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (value) => opacityPercentText = value,
            ),
            TextFormField(
              key: const ValueKey('watermark-angle'),
              initialValue: angleText,
              decoration: InputDecoration(labelText: l10n.angleDegrees),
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
              decoration: InputDecoration(labelText: l10n.placement),
              items: [
                for (final entry in _watermarkPositions(l10n).entries)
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
            child: Text(l10n.cancel),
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
                  error = _pageEditError(l10n, exception);
                });
              }
            },
            child: Text(l10n.apply),
          ),
        ],
      ),
    ),
  );
}

String _pageEditError(AppLocalizations l10n, FormatException error) =>
    switch (error.message) {
      'page_range_out_of_bounds' => l10n.pageRangeOutOfBounds(
        error.source as int,
      ),
      'page_count_must_be_positive' => l10n.pageCountMustBePositive,
      'chooseNumberFormat' => l10n.chooseNumberFormat,
      'chooseNumberPosition' => l10n.chooseNumberPosition,
      'fontSizeOutOfRange' => l10n.fontSizeOutOfRange,
      'marginOutOfRange' => l10n.marginOutOfRange,
      'startNumberOutOfRange' => l10n.startNumberOutOfRange,
      'enterWatermarkText' => l10n.enterWatermarkText,
      'invalidColor' => l10n.invalidColor,
      'opacityOutOfRange' => l10n.opacityOutOfRange,
      'angleOutOfRange' => l10n.angleOutOfRange,
      'chooseWatermarkPosition' => l10n.chooseWatermarkPosition,
      _ => l10n.invalidPageRange,
    };
