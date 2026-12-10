import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton, kTouchSlop;
import 'package:material_ui/material_ui.dart';

import '../editor/page_organizer.dart';
import '../src/rust/api/annotation_api.dart';
import 'annotation_errors.dart';
import 'annotation_geometry.dart';
import 'annotation_text.dart';

abstract interface class AnnotationStore {
  Future<List<AnnotationDto>> listPage(int page);
  Future<String> add(AnnotationDto annotation);
  Future<void> delete(int page, String id);
}

enum _Tool { note, ink, freeText, highlight }

enum _AnnotationColor {
  red('赤', Colors.red, ColorDto(r: 1, g: 0, b: 0)),
  blue('青', Colors.blue, ColorDto(r: 0, g: 0, b: 1)),
  black('黒', Colors.black, ColorDto(r: 0, g: 0, b: 0));

  const _AnnotationColor(this.label, this.preview, this.pdf);

  final String label;
  final Color preview;
  final ColorDto pdf;
}

const _inkWidth = 2.0;
const _highlightColor = ColorDto(r: 1, g: 1, b: 0);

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
    this.textSource,
    this.transformationController,
  });

  final String title;
  final int initialPage;
  final List<PageGeometry> pages;
  final Widget Function(int page) preview;
  final AnnotationStore store;
  final bool canOverwrite;
  final Future<T> Function(String? name) save;
  final Future<void> Function()? refreshPreview;
  final AnnotationTextSource? textSource;
  final TransformationController? transformationController;

  @override
  State<AnnotationsPage<T>> createState() => _AnnotationsPageState<T>();
}

class _AnnotationsPageState<T extends Object>
    extends State<AnnotationsPage<T>> {
  late int _page = widget.initialPage.clamp(0, widget.pages.length - 1);
  _Tool? _tool;
  _AnnotationColor _color = _AnnotationColor.black;
  bool _dirty = false;
  bool _busy = false;
  bool _confirmingDiscard = false;
  final _added = <String, AnnotationDto>{};
  final _stroke = <PointDto>[];
  PointDto? _dragStart;
  RectDto? _draftBox;
  HighlightSelection? _draftHighlight;
  List<AnnotationCharacter>? _characters;
  bool _textLoadFailed = false;
  int _textRequest = 0;

  final _defaultTransform = TransformationController();
  final _pointers = <int, Offset>{};
  Offset? _pressStart;
  bool _dragged = false;

  TransformationController get _transform =>
      widget.transformationController ?? _defaultTransform;

  bool get _drawTool =>
      _tool == _Tool.ink || _tool == _Tool.freeText || _tool == _Tool.highlight;

  PageGeometry get _geometry => widget.pages[_page];

  @override
  void initState() {
    super.initState();
    _loadPageText();
  }

  @override
  void dispose() {
    _defaultTransform.dispose();
    super.dispose();
  }

  Future<void> _loadPageText() async {
    final source = widget.textSource;
    if (source == null) {
      return;
    }
    final request = ++_textRequest;
    try {
      final characters = await source.loadPage(_page);
      if (mounted && request == _textRequest) {
        setState(() {
          _characters = characters.any(isSelectableCharacter) ? characters : [];
        });
      }
    } catch (_) {
      if (mounted && request == _textRequest) {
        setState(() {
          _textLoadFailed = true;
        });
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    _pointers.clear();
    _pressStart = null;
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
    _resetView();
    setState(() {
      _page = page;
      _tool = null;
      _characters = null;
      _textLoadFailed = false;
      _textRequest++;
    });
    _loadPageText();
  }

  PointDto _point(Offset local, Size display) => pdfPointFromLocal(
    Offset(
      local.dx.clamp(0.0, display.width),
      local.dy.clamp(0.0, display.height),
    ),
    _geometry,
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

    await _add(
      AnnotationDto(
        id: '',
        page: _page,
        rect: anchoredAnnotationRect(point, _geometry, const Size(20, 20)),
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

  Future<void> _addFreeText(RectDto rect) => _run(() async {
    var contents = '';
    var fontSize = 12.0;
    var color = _AnnotationColor.black;
    final input =
        await showDialog<
          ({String text, double fontSize, _AnnotationColor color})
        >(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('テキストを追加'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  autofocus: true,
                  minLines: 2,
                  maxLines: 5,
                  decoration: const InputDecoration(labelText: '本文'),
                  onChanged: (value) => contents = value,
                ),
                DropdownButtonFormField<double>(
                  initialValue: fontSize,
                  decoration: const InputDecoration(labelText: '文字サイズ'),
                  items: [
                    for (final size in const [10.0, 12.0, 14.0, 18.0, 24.0])
                      DropdownMenuItem(
                        value: size,
                        child: Text('${size.toInt()} pt'),
                      ),
                  ],
                  onChanged: (value) {
                    fontSize = value ?? fontSize;
                  },
                ),
                DropdownButtonFormField<_AnnotationColor>(
                  initialValue: color,
                  decoration: const InputDecoration(labelText: '文字色'),
                  items: [
                    for (final option in _AnnotationColor.values)
                      DropdownMenuItem(
                        value: option,
                        child: Text(option.label),
                      ),
                  ],
                  onChanged: (value) {
                    color = value ?? color;
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('キャンセル'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, (
                  text: contents,
                  fontSize: fontSize,
                  color: color,
                )),
                child: const Text('追加'),
              ),
            ],
          ),
        );
    if (!mounted || input == null || input.text.trim().isEmpty) {
      return;
    }
    await _add(
      AnnotationDto(
        id: '',
        page: _page,
        rect: rect,
        opacity: 1,
        contents: input.text,
        subtype: AnnotationSubtype.freeText,
        quadPoints: const [],
        strokes: const [],
        borderWidth: 0,
        text: input.text,
        fontSize: input.fontSize,
        textColor: input.color.pdf,
      ),
    );
  });

  void _updateDrag(PointDto point) {
    final start = _dragStart;
    if (start == null) {
      return;
    }
    setState(() {
      if (_tool == _Tool.freeText) {
        _draftBox = pdfRectBetween(start, point);
      } else if (_tool == _Tool.highlight) {
        _draftHighlight = selectHighlight(_characters!, start, point);
      }
    });
  }

  void _cancelDrag() {
    setState(() {
      _stroke.clear();
      _dragStart = null;
      _draftBox = null;
      _draftHighlight = null;
    });
  }

  void _finishDrag(PointDto end) {
    final start = _dragStart;
    _cancelDrag();
    if (start == null) {
      return;
    }
    if (_tool == _Tool.freeText) {
      final rect = pdfRectBetween(start, end);
      if (rect.x2 > rect.x1 && rect.y2 > rect.y1) {
        _addFreeText(rect);
      }
    } else if (_tool == _Tool.highlight) {
      final selection = selectHighlight(_characters!, start, end);
      if (selection != null) {
        _run(
          () => _add(
            AnnotationDto(
              id: '',
              page: _page,
              rect: selection.bounds,
              color: _highlightColor,
              opacity: 1,
              contents: selection.contents,
              subtype: AnnotationSubtype.highlight,
              quadPoints: selection.quads,
              strokes: const [],
              borderWidth: 0,
              fontSize: 0,
            ),
          ),
        );
      }
    }
  }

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
    const padding = _inkWidth / 2;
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
          borderWidth: _inkWidth,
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

  void _resetView() {
    _pointers.clear();
    _pressStart = null;
    _transform.value = Matrix4.identity();
  }

  void _selectTool(_Tool tool) {
    _pressStart = null;
    setState(() {
      _tool = _tool == tool ? null : tool;
    });
  }

  PointDto _viewportPoint(Offset position, Rect page) =>
      _point(_transform.toScene(position) - page.topLeft, page.size);

  void _pointerDown(PointerDownEvent event, Rect page) {
    if (_busy || event.buttons != kPrimaryButton) {
      return;
    }
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 1) {
      _pressStart = page.contains(_transform.toScene(event.localPosition))
          ? event.localPosition
          : null;
      _dragged = false;
    } else {
      // A multi-touch gesture cancels the draft until all fingers lift.
      _pressStart = null;
      if (_stroke.isNotEmpty || _dragStart != null) {
        _cancelDrag();
      }
    }
  }

  void _transformView(
    Offset before,
    Offset after,
    double factor,
    Rect page,
    Size viewport,
  ) {
    final anchor = _transform.toScene(before);
    final scale = (_transform.value.getMaxScaleOnAxis() * factor)
        .clamp(1.0, 5.0)
        .toDouble();
    final translation = after - anchor * scale;

    double constrain(double proposed, double start, double end, double extent) {
      if ((end - start) * scale <= extent) {
        return extent / 2 - (start + end) / 2 * scale;
      }
      return proposed.clamp(extent - end * scale, -start * scale).toDouble();
    }

    _transform.value = Matrix4.identity()
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setEntry(
        0,
        3,
        constrain(translation.dx, page.left, page.right, viewport.width),
      )
      ..setEntry(
        1,
        3,
        constrain(translation.dy, page.top, page.bottom, viewport.height),
      );
  }

  void _pointerMove(PointerMoveEvent event, Rect page, Size viewport) {
    final previous = _pointers[event.pointer];
    if (previous == null) {
      return;
    }
    final position = event.localPosition;
    _pointers[event.pointer] = position;
    if (_pointers.length == 2) {
      final other = _pointers.entries
          .firstWhere((entry) => entry.key != event.pointer)
          .value;
      final span = (other - previous).distance;
      _transformView(
        (other + previous) / 2,
        (other + position) / 2,
        span > 0 ? (other - position).distance / span : 1,
        page,
        viewport,
      );
      return;
    }
    if (_pointers.length != 1) {
      return;
    }
    final start = _pressStart;
    if (start != null && (position - start).distance > kTouchSlop) {
      _dragged = true;
    }
    if (!_drawTool) {
      _transformView(previous, position, 1, page, viewport);
    } else if (start != null && _dragged) {
      final point = _viewportPoint(position, page);
      if (_tool == _Tool.ink) {
        setState(() {
          if (_stroke.isEmpty) {
            _stroke.add(_viewportPoint(start, page));
          }
          if (point != _stroke.last) {
            _stroke.add(point);
          }
        });
      } else {
        _dragStart ??= _viewportPoint(start, page);
        _updateDrag(point);
      }
    }
  }

  void _pointerUp(PointerUpEvent event, Rect page) {
    if (_pointers.remove(event.pointer) == null || _pressStart == null) {
      return;
    }
    _pressStart = null;
    final point = _viewportPoint(event.localPosition, page);
    if (_stroke.isNotEmpty) {
      _finishInk();
    } else if (_dragStart != null) {
      _finishDrag(point);
    } else if (!_dragged &&
        page.contains(_transform.toScene(event.localPosition))) {
      if (_tool == _Tool.note) {
        _addNote(point);
      } else if (_tool == _Tool.freeText) {
        _addFreeText(
          anchoredAnnotationRect(point, _geometry, const Size(160, 48)),
        );
      }
    }
  }

  Widget _canvas() => LayoutBuilder(
    builder: (context, constraints) {
      final viewport = constraints.biggest;
      final size = _geometry.displaySize;
      final fit = math.min(
        viewport.width / size.width,
        viewport.height / size.height,
      );
      final page = Alignment.center.inscribe(
        size * fit,
        Offset.zero & viewport,
      );
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) => _pointerDown(event, page),
        onPointerMove: (event) => _pointerMove(event, page, viewport),
        onPointerUp: (event) => _pointerUp(event, page),
        onPointerCancel: (event) {
          if (_pointers.remove(event.pointer) != null && _pressStart != null) {
            _pressStart = null;
            _cancelDrag();
          }
        },
        child: ClipRect(
          child: ValueListenableBuilder<Matrix4>(
            valueListenable: _transform,
            builder: (context, matrix, child) =>
                Transform(transform: matrix, child: child),
            child: Center(
              child: SizedBox.fromSize(
                size: page.size,
                child: ClipRect(
                  key: const ValueKey('annotation-canvas'),
                  child: CustomPaint(
                    foregroundPainter: _AnnotationOverlay(
                      geometry: _geometry,
                      annotations: _added.values
                          .where((item) => item.page == _page)
                          .toList(),
                      draft: List.of(_stroke),
                      draftBox: _draftBox,
                      draftQuads: _draftHighlight?.quads ?? const [],
                      color: _color.preview,
                    ),
                    child: SizedBox.expand(child: widget.preview(_page)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final idle = !_busy && _stroke.isEmpty && _dragStart == null;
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
                    tooltip: 'ページ全体を表示',
                    onPressed: idle ? _resetView : null,
                    icon: const Icon(Icons.fit_screen),
                  ),
                  IconButton(
                    tooltip: '注釈一覧',
                    onPressed: idle ? _showAnnotations : null,
                    icon: const Icon(Icons.list),
                  ),
                  IconButton(
                    tooltip: '付箋を追加',
                    isSelected: _tool == _Tool.note,
                    onPressed: idle ? () => _selectTool(_Tool.note) : null,
                    icon: const Icon(Icons.sticky_note_2_outlined),
                    selectedIcon: const Icon(Icons.sticky_note_2),
                  ),
                  IconButton(
                    tooltip: '手書き',
                    isSelected: _tool == _Tool.ink,
                    onPressed: idle ? () => _selectTool(_Tool.ink) : null,
                    icon: const Icon(Icons.draw_outlined),
                    selectedIcon: const Icon(Icons.draw),
                  ),
                  IconButton(
                    tooltip: 'テキスト',
                    isSelected: _tool == _Tool.freeText,
                    onPressed: idle ? () => _selectTool(_Tool.freeText) : null,
                    icon: const Icon(Icons.text_fields),
                  ),
                  IconButton(
                    tooltip: 'ハイライト',
                    isSelected: _tool == _Tool.highlight,
                    onPressed: idle && (_characters?.isNotEmpty ?? false)
                        ? () => _selectTool(_Tool.highlight)
                        : null,
                    icon: const Icon(Icons.highlight),
                  ),
                  if (_tool == _Tool.ink)
                    DropdownButton<_AnnotationColor>(
                      value: _color,
                      items: [
                        for (final color in _AnnotationColor.values)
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
              if (_characters?.isEmpty ?? false)
                const Text('このページには選択できる文字がありません'),
              if (_textLoadFailed) const Text('このページの文字を読み込めませんでした'),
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
    required this.geometry,
    required this.annotations,
    required this.draft,
    required this.draftBox,
    required this.draftQuads,
    required this.color,
  });

  final PageGeometry geometry;
  final List<AnnotationDto> annotations;
  final List<PointDto> draft;
  final RectDto? draftBox;
  final List<QuadDto> draftQuads;
  final Color color;

  @override
  void paint(Canvas canvas, Size display) {
    final scale = display.width / geometry.displaySize.width;
    Offset toLocal(PointDto point) =>
        localFromPdfPoint(point, geometry, display);
    Rect toLocalRect(RectDto rect) => localFromPdfRect(rect, geometry, display);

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
          ..strokeWidth = width * scale
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
    }

    void drawHighlight(List<QuadDto> quads, double alpha) {
      final paint = Paint()
        ..color = const Color(0xFFFFFF00).withValues(alpha: alpha)
        ..blendMode = BlendMode.multiply;
      for (final quad in quads) {
        canvas.drawRect(
          Rect.fromPoints(toLocal(quad.points[0]), toLocal(quad.points[3])),
          paint,
        );
      }
    }

    for (final annotation in annotations) {
      if (annotation.subtype == AnnotationSubtype.text) {
        canvas.drawRect(
          toLocalRect(annotation.rect),
          Paint()..color = Colors.amber,
        );
      } else if (annotation.subtype == AnnotationSubtype.freeText) {
        final rect = toLocalRect(annotation.rect);
        final color = annotation.textColor!;
        final painter = TextPainter(
          text: TextSpan(
            text: annotation.text,
            style: TextStyle(
              color: Color.from(
                alpha: 1,
                red: color.r,
                green: color.g,
                blue: color.b,
              ),
              fontSize: annotation.fontSize,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: annotation.rect.x2 - annotation.rect.x1);
        canvas.save();
        canvas.clipRect(rect);
        // The saved FreeText appearance follows the PDF page axes. The
        // drag defines the visible box without counter-rotating its text.
        final origin = toLocal(
          PointDto(x: annotation.rect.x1, y: annotation.rect.y2),
        );
        canvas.translate(origin.dx, origin.dy);
        canvas.scale(scale, display.height / geometry.displaySize.height);
        canvas.rotate(geometry.rotation * math.pi / 180);
        painter.paint(canvas, Offset.zero);
        canvas.restore();
        painter.dispose();
      } else if (annotation.subtype == AnnotationSubtype.highlight) {
        drawHighlight(annotation.quadPoints, annotation.opacity);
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
    drawStroke(draft, color, _inkWidth);
    final box = draftBox;
    if (box != null) {
      canvas.drawRect(
        toLocalRect(box),
        Paint()..color = Colors.blue.withValues(alpha: .18),
      );
    }
    drawHighlight(draftQuads, .45);
  }

  @override
  bool shouldRepaint(_AnnotationOverlay oldDelegate) => true;
}
