import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import '../editor/page_organizer.dart';
import '../src/rust/api/annotation_api.dart';
import 'annotation_errors.dart';
import 'annotation_geometry.dart';

abstract interface class AnnotationStore {
  Future<List<AnnotationDto>> listPage(int page);
  Future<String> add(AnnotationDto annotation);
  Future<void> delete(int page, String id);
}

typedef AnnotationPageInfo = ({Size size, bool rotated});

enum _Tool { note, ink }

enum _InkColor {
  red('赤', Colors.red, ColorDto(r: 1, g: 0, b: 0)),
  blue('青', Colors.blue, ColorDto(r: 0, g: 0, b: 1)),
  black('黒', Colors.black, ColorDto(r: 0, g: 0, b: 0));

  const _InkColor(this.label, this.preview, this.pdf);

  final String label;
  final Color preview;
  final ColorDto pdf;
}

class AnnotationsPage<T extends Object> extends StatefulWidget {
  const AnnotationsPage({
    super.key,
    required this.title,
    required this.initialPage,
    required this.pages,
    required this.preview,
    required this.store,
    required this.canOverwrite,
    required this.save,
    this.refreshPreview,
  });

  final String title;
  final int initialPage;
  final List<AnnotationPageInfo> pages;
  final Widget Function(int page) preview;
  final AnnotationStore store;
  final bool canOverwrite;
  final Future<T> Function(String? name) save;
  final Future<void> Function()? refreshPreview;

  @override
  State<AnnotationsPage<T>> createState() => _AnnotationsPageState<T>();
}

class _AnnotationsPageState<T extends Object>
    extends State<AnnotationsPage<T>> {
  late int _page = widget.initialPage.clamp(0, widget.pages.length - 1);
  _Tool? _tool;
  _InkColor _color = _InkColor.black;
  bool _dirty = false;
  bool _busy = false;
  bool _confirmingDiscard = false;
  final _added = <String, AnnotationDto>{};
  final _stroke = <PointDto>[];

  AnnotationPageInfo get _info => widget.pages[_page];

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(annotationErrorMessage(error))));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _discard() async {
    if (_busy || !_dirty || _confirmingDiscard) {
      return;
    }
    _confirmingDiscard = true;
    final accepted = await confirmPageAction(context, '注釈の変更を破棄しますか？', '破棄');
    _confirmingDiscard = false;
    if (accepted && mounted) {
      Navigator.pop(context);
    }
  }

  void _move(int page) {
    setState(() {
      _page = page;
      _tool = null;
      _stroke.clear();
    });
  }

  PointDto _point(Offset local, Size display) => pdfPointFromLocal(
    Offset(
      local.dx.clamp(0.0, display.width),
      local.dy.clamp(0.0, display.height),
    ),
    _info.size,
    display,
  );

  Future<void> _add(AnnotationDto annotation) async {
    final id = await widget.store.add(annotation);
    if (mounted) {
      setState(() {
        _added[id] = annotation;
        _dirty = true;
      });
    }
  }

  Future<void> _addNote(PointDto point) => _run(() async {
    var contents = '';
    final input = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('付箋の内容'),
        content: TextField(
          autofocus: true,
          maxLines: 3,
          onChanged: (value) => contents = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, contents.trim()),
            child: const Text('追加'),
          ),
        ],
      ),
    );
    if (!mounted || input == null || input.isEmpty) {
      return;
    }

    final size = _info.size;
    final width = math.min(20.0, size.width);
    final height = math.min(20.0, size.height);
    final left = math.min(point.x, size.width - width);
    final top = math.max(point.y, height);
    await _add(
      AnnotationDto(
        id: '',
        page: _page,
        rect: RectDto(x1: left, y1: top - height, x2: left + width, y2: top),
        opacity: 1,
        contents: input,
        subtype: AnnotationSubtype.text,
        icon: 'Note',
        quadPoints: const [],
        strokes: const [],
        borderWidth: 0,
        fontSize: 0,
      ),
    );
  });

  void _finishInk() {
    final points = List<PointDto>.of(_stroke);
    setState(() {
      _stroke.clear();
    });
    if (points.length < 2) {
      return;
    }
    var minX = points.first.x;
    var minY = points.first.y;
    var maxX = minX;
    var maxY = minY;
    for (final point in points.skip(1)) {
      minX = math.min(minX, point.x);
      minY = math.min(minY, point.y);
      maxX = math.max(maxX, point.x);
      maxY = math.max(maxY, point.y);
    }
    const width = 2.0;
    const padding = width / 2;
    _run(
      () => _add(
        AnnotationDto(
          id: '',
          page: _page,
          rect: RectDto(
            x1: minX - padding,
            y1: minY - padding,
            x2: maxX + padding,
            y2: maxY + padding,
          ),
          color: _color.pdf,
          opacity: 1,
          subtype: AnnotationSubtype.ink,
          quadPoints: const [],
          strokes: [points],
          borderWidth: width,
          fontSize: 0,
        ),
      ),
    );
  }

  Future<void> _showAnnotations() => _run(() async {
    final page = _page;
    final annotations = await widget.store.listPage(page);
    if (!mounted) {
      return;
    }
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('注釈一覧')),
          if (annotations.isEmpty) const ListTile(title: Text('注釈はありません')),
          for (final annotation in annotations)
            ListTile(
              title: Text(_subtypeLabel(annotation)),
              subtitle: Text(
                [
                  annotation.contents ?? annotation.text ?? '内容なし',
                  '作成者: ${annotation.author ?? '不明'}',
                  if (annotation.subtype == AnnotationSubtype.unsupported)
                    'この種類は編集できません',
                ].join('\n'),
              ),
              trailing: annotation.subtype == AnnotationSubtype.unsupported
                  ? null
                  : IconButton(
                      tooltip: '削除',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => Navigator.pop(context, annotation.id),
                    ),
            ),
        ],
      ),
    );
    if (!mounted || id == null) {
      return;
    }
    await widget.store.delete(page, id);
    if (!mounted) {
      return;
    }
    final wasOverlay = _added.containsKey(id);
    setState(() {
      _dirty = true;
      _added.remove(id);
    });
    final refresh = widget.refreshPreview;
    if (!wasOverlay && refresh != null) {
      await refresh();
      if (mounted) {
        setState(() {
          _added.clear();
        });
      }
    }
  });

  Future<void> _save({required bool asCopy}) => _run(() async {
    final name = asCopy ? await askPdfName(context, widget.title) : null;
    if (!mounted || (asCopy && name == null)) {
      return;
    }
    final result = await widget.save(name);
    if (mounted) {
      Navigator.pop(context, result);
    }
  });

  Widget _canvas() => Center(
    child: AspectRatio(
      aspectRatio: _info.size.aspectRatio,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final display = constraints.biggest;
          final active = !_busy && !_info.rotated;
          return GestureDetector(
            key: const ValueKey('annotation-canvas'),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onTapUp: active && _tool == _Tool.note
                ? (event) => _addNote(_point(event.localPosition, display))
                : null,
            onPanStart: active && _tool == _Tool.ink
                ? (event) => setState(() {
                    _stroke
                      ..clear()
                      ..add(_point(event.localPosition, display));
                  })
                : null,
            onPanUpdate: active && _tool == _Tool.ink
                ? (event) => setState(() {
                    final point = _point(event.localPosition, display);
                    if (_stroke.isNotEmpty && point != _stroke.last) {
                      _stroke.add(point);
                    }
                  })
                : null,
            onPanEnd: active && _tool == _Tool.ink ? (_) => _finishInk() : null,
            onPanCancel: active && _tool == _Tool.ink
                ? () => setState(() {
                    _stroke.clear();
                  })
                : null,
            child: ClipRect(
              child: CustomPaint(
                foregroundPainter: _AnnotationOverlay(
                  size: _info.size,
                  annotations: _added.values
                      .where((item) => item.page == _page)
                      .toList(),
                  draft: List.of(_stroke),
                  color: _color.preview,
                ),
                child: SizedBox.expand(child: widget.preview(_page)),
              ),
            ),
          );
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final idle = !_busy && _stroke.isEmpty;
    final canAdd = idle && !_info.rotated;
    return PopScope<T>(
      canPop: !_dirty && !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _discard();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          actions: [
            if (widget.canOverwrite)
              IconButton(
                tooltip: '上書き保存',
                onPressed: idle && _dirty ? () => _save(asCopy: false) : null,
                icon: const Icon(Icons.save_outlined),
              ),
            IconButton(
              tooltip: '別名で保存',
              onPressed: idle && _dirty ? () => _save(asCopy: true) : null,
              icon: const Icon(Icons.save_as_outlined),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (_busy) const LinearProgressIndicator(),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    tooltip: '前のページ',
                    onPressed: idle && _page > 0
                        ? () => _move(_page - 1)
                        : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text('${_page + 1} / ${widget.pages.length}'),
                  IconButton(
                    tooltip: '次のページ',
                    onPressed: idle && _page + 1 < widget.pages.length
                        ? () => _move(_page + 1)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                  IconButton(
                    tooltip: '注釈一覧',
                    onPressed: idle ? _showAnnotations : null,
                    icon: const Icon(Icons.list),
                  ),
                  IconButton(
                    tooltip: '付箋を追加',
                    isSelected: _tool == _Tool.note,
                    onPressed: canAdd
                        ? () => setState(() {
                            _tool = _Tool.note;
                          })
                        : null,
                    icon: const Icon(Icons.sticky_note_2_outlined),
                    selectedIcon: const Icon(Icons.sticky_note_2),
                  ),
                  IconButton(
                    tooltip: '手書き',
                    isSelected: _tool == _Tool.ink,
                    onPressed: canAdd
                        ? () => setState(() {
                            _tool = _Tool.ink;
                          })
                        : null,
                    icon: const Icon(Icons.draw_outlined),
                    selectedIcon: const Icon(Icons.draw),
                  ),
                  if (_tool == _Tool.ink)
                    DropdownButton<_InkColor>(
                      value: _color,
                      items: [
                        for (final color in _InkColor.values)
                          DropdownMenuItem(
                            value: color,
                            child: Text(color.label),
                          ),
                      ],
                      onChanged: idle
                          ? (value) => setState(() {
                              _color = value ?? _color;
                            })
                          : null,
                    ),
                ],
              ),
              if (_info.rotated) const Text('回転したページには注釈を追加できません。'),
              Expanded(child: _canvas()),
            ],
          ),
        ),
      ),
    );
  }
}

String _subtypeLabel(AnnotationDto annotation) => switch (annotation.subtype) {
  AnnotationSubtype.text => '付箋',
  AnnotationSubtype.ink => '手書き',
  AnnotationSubtype.highlight => 'ハイライト',
  AnnotationSubtype.underline => '下線',
  AnnotationSubtype.strikeOut => '取り消し線',
  AnnotationSubtype.freeText => 'テキスト',
  AnnotationSubtype.unsupported => annotation.unsupportedSubtype ?? '未対応',
};

class _AnnotationOverlay extends CustomPainter {
  const _AnnotationOverlay({
    required this.size,
    required this.annotations,
    required this.draft,
    required this.color,
  });

  final Size size;
  final List<AnnotationDto> annotations;
  final List<PointDto> draft;
  final Color color;

  @override
  void paint(Canvas canvas, Size display) {
    Offset toLocal(PointDto point) => localFromPdfPoint(point, size, display);

    void drawStroke(List<PointDto> points, Color color, double width) {
      if (points.length < 2) {
        return;
      }
      final start = toLocal(points.first);
      final path = Path()..moveTo(start.dx, start.dy);
      for (final point in points.skip(1)) {
        final local = toLocal(point);
        path.lineTo(local.dx, local.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = width * display.width / size.width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
    }

    for (final annotation in annotations) {
      if (annotation.subtype == AnnotationSubtype.text) {
        final rect = annotation.rect;
        canvas.drawRect(
          Rect.fromPoints(
            toLocal(PointDto(x: rect.x1, y: rect.y2)),
            toLocal(PointDto(x: rect.x2, y: rect.y1)),
          ),
          Paint()..color = Colors.amber,
        );
      }
      final ink = annotation.color;
      if (ink != null) {
        for (final stroke in annotation.strokes) {
          drawStroke(
            stroke,
            Color.from(alpha: 1, red: ink.r, green: ink.g, blue: ink.b),
            annotation.borderWidth,
          );
        }
      }
    }
    drawStroke(draft, color, 2);
  }

  @override
  bool shouldRepaint(_AnnotationOverlay oldDelegate) => true;
}
