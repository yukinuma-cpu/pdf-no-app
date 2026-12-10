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
        content: SizedBox(
          width: 460,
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
