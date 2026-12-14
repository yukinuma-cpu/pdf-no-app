import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kPrimaryButton, kTouchSlop;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../editor/page_organizer.dart';
import '../editor/unsaved_edit_dialog.dart';
import '../home/settings_store.dart';
import '../l10n/app_localizations.dart';
import '../src/rust/api/annotation_api.dart';
import '../signature/signature_pad.dart';
import '../signature/signature_placement.dart';
import '../signature/signature_store.dart';
import 'annotation_errors.dart';
import 'annotation_geometry.dart';
import 'annotation_shapes.dart';
import 'annotation_text.dart';
import 'pen_preset_toolbar.dart';
import 'pen_presets.dart';

abstract interface class AnnotationStore {
  Future<List<AnnotationDto>> listPage(int page);
  Future<String> add(AnnotationDto annotation, {bool simplifyInk = false});
  Future<void> update(AnnotationDto annotation);
  Future<void> delete(int page, String id);
  Future<bool> undo();
  Future<bool> redo();
  Future<bool> canUndo();
  Future<bool> canRedo();
}

class _UndoIntent extends Intent {
  const _UndoIntent();
}

class _RedoIntent extends Intent {
  const _RedoIntent();
}

const _shortcuts = <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.keyZ, control: true): _UndoIntent(),
  SingleActivator(LogicalKeyboardKey.keyZ, meta: true): _UndoIntent(),
  SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true):
      _RedoIntent(),
  SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
      _RedoIntent(),
  SingleActivator(LogicalKeyboardKey.keyY, control: true): _RedoIntent(),
};

enum _Tool {
  note,
  ink,
  freeText,
  highlight,
  underline,
  strikeOut,
  signature,
  shape,
  stamp,
  move,
}

enum _AnnotationColor {
  red(ColorDto(r: 1, g: 0, b: 0)),
  blue(ColorDto(r: 0, g: 0, b: 1)),
  black(ColorDto(r: 0, g: 0, b: 0));

  const _AnnotationColor(this.pdf);

  String label(AppLocalizations l10n) => switch (this) {
    red => l10n.red,
    blue => l10n.blue,
    black => l10n.black,
  };
  final ColorDto pdf;
}

const _noteSize = 20.0;
const _minimumPinchSpan = 8.0;

extension on PenPreset {
  Color get previewColor => Color(color.argb).withValues(alpha: opacity);
  ColorDto get pdfColor {
    final rgb = previewColor;
    return ColorDto(r: rgb.r, g: rgb.g, b: rgb.b);
  }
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
    this.discardResult,
    required this.save,
    this.refreshPreview,
    this.onEdited,
    this.restored = false,
    this.textSource,
    this.transformationController,
    this.signatureStore,
    this.settings,
  });

  final String title;
  final int initialPage;
  final List<PageGeometry> pages;
  final Widget Function(int page) preview;
  final AnnotationStore store;
  final SignatureStore? signatureStore;
  final SettingsStore? settings;
  final bool canOverwrite;
  final T? discardResult;
  final Future<T> Function(String? name) save;
  final Future<void> Function()? refreshPreview;
  final VoidCallback? onEdited;
  final bool restored;
  final AnnotationTextSource? textSource;
  final TransformationController? transformationController;

  @override
  State<AnnotationsPage<T>> createState() => _AnnotationsPageState<T>();
}

class _AnnotationsPageState<T extends Object>
    extends State<AnnotationsPage<T>> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  late int _page = widget.initialPage.clamp(0, widget.pages.length - 1);
  _Tool? _tool;
  ShapeTool _shape = ShapeTool.square;
  StampTool _stamp = StampTool.confirmed;
  AnnotationDto? _selectedShape;
  PenPresets _presets = PenPresets.defaults();
  bool _loadingPresets = false;
  bool _savingPresets = false;

  PenPreset get _inkPreset => _presets.ink.active(PresetTool.ink);
  PenPreset get _highlightPreset =>
      _presets.highlight.active(PresetTool.highlight);
  PenPreset get _underlinePreset =>
      _presets.underline.active(PresetTool.underline);
  PenPreset get _strikeOutPreset =>
      _presets.strikeOut.active(PresetTool.strikeOut);

  PresetTool? get _presetTool => switch (_tool) {
    _Tool.ink || _Tool.shape => PresetTool.ink,
    _Tool.highlight => PresetTool.highlight,
    _Tool.underline => PresetTool.underline,
    _Tool.strikeOut => PresetTool.strikeOut,
    _ => null,
  };
  // 編集・undo・redo のいずれかが 1 回でも発生したら未保存とみなし、保存成功時にクリアする
  // （undo で最後の保存状態に戻ったかの厳密比較は行わない方針）。
  bool _dirty = false;
  bool _busy = false;
  bool _canUndo = false;
  bool _canRedo = false;
  bool _confirmingDiscard = false;
  Map<String, AnnotationDto> _notes = {};
  int _noteRequest = 0;
  final _added = <String, AnnotationDto>{};
  bool _syncedFromStore = false;
  int _historyRequest = 0;
  int _pageSyncRequest = 0;
  final _draft = ValueNotifier(const _AnnotationDraft());
  final _drawing = ValueNotifier(false);
  PointDto? _dragStart;
  List<AnnotationCharacter>? _characters;
  bool _textLoadFailed = false;
  int _textRequest = 0;

  final _defaultTransform = TransformationController();
  final _pointers = <int, Offset>{};
  ({Size viewport, Rect page})? _canvasLayout;
  double? _pinchFrameScale;
  int? _drawingStylus;
  Offset? _pressStart;
  bool _dragged = false;
  SignaturePlacement? _signature;
  final _signatureRect = ValueNotifier<Rect?>(null);
  ({Offset start, Rect rect, int? handle})? _signatureDrag;

  TransformationController get _transform =>
      widget.transformationController ?? _defaultTransform;

  bool get _drawTool =>
      _tool == _Tool.ink ||
      _tool == _Tool.freeText ||
      _tool == _Tool.highlight ||
      _tool == _Tool.underline ||
      _tool == _Tool.strikeOut ||
      _tool == _Tool.shape ||
      _tool == _Tool.move;

  AnnotationSubtype? get _markupSubtype => switch (_tool) {
    _Tool.highlight => AnnotationSubtype.highlight,
    _Tool.underline => AnnotationSubtype.underline,
    _Tool.strikeOut => AnnotationSubtype.strikeOut,
    _ => null,
  };

  PageGeometry get _geometry => widget.pages[_page];

  @override
  void initState() {
    super.initState();
    final settings = widget.settings;
    if (settings != null) {
      _loadingPresets = true;
      _loadPresets(settings);
    }
    _loadPageText();
    _loadInitialHistory();
    _loadNotes();
  }

  Future<void> _loadPresets(SettingsStore settings) async {
    try {
      final presets = await settings.loadPenPresets();
      if (mounted) {
        setState(() => _presets = presets);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.penPresetLoadFailed)));
      }
    } finally {
      if (mounted) {
        setState(() => _loadingPresets = false);
      }
    }
  }

  Future<void> _changePresets(PresetTool tool, PenPresetList list) async {
    if (_savingPresets) {
      return;
    }
    final next = _presets.update(tool, list);
    final settings = widget.settings;
    if (settings == null) {
      setState(() => _presets = next);
      return;
    }
    setState(() => _savingPresets = true);
    try {
      await settings.savePenPresets(next);
      if (mounted) {
        setState(() => _presets = next);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.penPresetSaveFailed)));
      }
    } finally {
      if (mounted) {
        setState(() => _savingPresets = false);
      }
    }
  }

  @override
  void dispose() {
    _draft.dispose();
    _signatureRect.dispose();
    _drawing.dispose();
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
    _cancelGesture();
    setState(() {
      _busy = true;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              annotationErrorMessage(AppLocalizations.of(context), error),
            ),
          ),
        );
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
    final action = await askUnsavedEditAction(
      context,
      title: l10n.discardAnnotationChanges,
    );
    _confirmingDiscard = false;
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    switch (action) {
      case UnsavedEditAction.discard:
        Navigator.pop(context, widget.discardResult);
      case UnsavedEditAction.save:
        await _save(asCopy: !widget.canOverwrite);
      case null:
        break;
    }
  }

  Future<void> _loadInitialHistory() async {
    try {
      await _syncHistory();
    } catch (_) {
      // Keep undo/redo disabled if the initial query fails.
    }
  }

  Future<void> _syncHistory() async {
    final request = ++_historyRequest;
    final canUndo = await widget.store.canUndo();
    final canRedo = await widget.store.canRedo();
    if (mounted && request == _historyRequest) {
      setState(() {
        _canUndo = canUndo;
        _canRedo = canRedo;
      });
    }
  }

  Future<void> _loadPageOverlay(int page) async {
    final request = ++_pageSyncRequest;
    try {
      final annotations = await widget.store.listPage(page);
      if (mounted && request == _pageSyncRequest && _page == page) {
        setState(() {
          _added.clear();
          for (final annotation in annotations) {
            if (annotation.subtype != AnnotationSubtype.text) {
              _added[annotation.id] = annotation;
            }
          }
        });
      }
    } catch (_) {
      // Keep the existing overlay if reloading fails.
    }
  }

  Future<void> _undo() => _applyHistory(widget.store.undo);

  Future<void> _redo() => _applyHistory(widget.store.redo);

  Future<void> _applyHistory(Future<bool> Function() step) => _run(() async {
    _clearMoveSelection();
    final changed = await step();
    final request = ++_historyRequest;
    final canUndo = await widget.store.canUndo();
    final canRedo = await widget.store.canRedo();
    if (!mounted) {
      return;
    }
    if (!changed) {
      if (request == _historyRequest) {
        setState(() {
          _canUndo = canUndo;
          _canRedo = canRedo;
        });
      }
      return;
    }
    setState(() {
      _dirty = true;
      widget.onEdited?.call();
      if (request == _historyRequest) {
        _canUndo = canUndo;
        _canRedo = canRedo;
      }
    });
    final page = _page;
    final syncRequest = ++_pageSyncRequest;
    final pageAnnotations = await widget.store.listPage(page);
    final refresh = widget.refreshPreview;
    if (refresh != null) {
      await refresh();
    }
    if (!mounted || syncRequest != _pageSyncRequest) {
      return;
    }
    setState(() {
      _added.clear();
      if (refresh == null) {
        _syncedFromStore = true;
        for (final annotation in pageAnnotations) {
          if (annotation.subtype != AnnotationSubtype.text) {
            _added[annotation.id] = annotation;
          }
        }
      }
    });
    // 付箋は PDFium のプレビューから除いて Flutter で描く（C15）ので、取り消し後も読み直す。
    await _loadNotes();
  });

  Future<void> _loadNotes() async {
    final request = ++_noteRequest;
    try {
      final annotations = await widget.store.listPage(_page);
      if (mounted && request == _noteRequest) {
        setState(() {
          _notes = {
            for (final item in annotations)
              if (item.subtype == AnnotationSubtype.text) item.id: item,
          };
        });
      }
    } catch (error) {
      if (mounted && request == _noteRequest) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              annotationErrorMessage(AppLocalizations.of(context), error),
            ),
          ),
        );
      }
    }
  }

  void _move(int page) {
    _resetView();
    _clearMoveSelection();
    setState(() {
      _page = page;
      _notes = {};
      _tool = null;
      _signature = null;
      _signatureRect.value = null;
      _characters = null;
      _textLoadFailed = false;
      _textRequest++;
      _pageSyncRequest++;
    });
    _loadPageText();
    if (widget.refreshPreview == null && _syncedFromStore) {
      _loadPageOverlay(page);
    }
    _loadNotes();
  }

  PointDto _point(Offset local, Size display) => pdfPointFromLocal(
    Offset(
      local.dx.clamp(0.0, display.width),
      local.dy.clamp(0.0, display.height),
    ),
    _geometry,
    display,
  );

  Future<void> _add(
    AnnotationDto annotation, {
    bool simplifyInk = false,
  }) async {
    final id = await widget.store.add(annotation, simplifyInk: simplifyInk);
    if (!mounted) {
      return;
    }
    setState(() {
      _pageSyncRequest++;
      if (annotation.subtype == AnnotationSubtype.text) {
        _notes[id] = annotation;
      } else {
        _added[id] = annotation;
      }
      _dirty = true;
      widget.onEdited?.call();
    });
    if (annotation.subtype == AnnotationSubtype.text) {
      await _loadNotes();
    }
    await _syncHistory();
  }

  Future<void> _changeAnnotationColor(AnnotationDto annotation) async {
    final color = await showDialog<PenColor>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l10n.annotationColor),
        children: [
          for (final option in PenColor.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, option),
              child: Row(
                children: [
                  Icon(Icons.circle, color: Color(option.argb)),
                  const SizedBox(width: 12),
                  Text(option.label(l10n)),
                ],
              ),
            ),
        ],
      ),
    );
    if (!mounted || color == null) {
      return;
    }
    final selected = Color(color.argb);
    final updated = AnnotationDto(
      id: annotation.id,
      page: annotation.page,
      rect: annotation.rect,
      color: ColorDto(r: selected.r, g: selected.g, b: selected.b),
      opacity: annotation.opacity,
      author: annotation.author,
      contents: annotation.contents,
      subtype: annotation.subtype,
      quadPoints: annotation.quadPoints,
      strokes: annotation.strokes,
      borderWidth: annotation.borderWidth,
      text: annotation.text,
      fontSize: annotation.fontSize,
      textColor: annotation.textColor,
      borderColor: annotation.borderColor,
      icon: annotation.icon,
      unsupportedSubtype: annotation.unsupportedSubtype,
    );
    try {
      await widget.store.update(updated);
      if (!mounted) {
        return;
      }
      final refresh = widget.refreshPreview;
      setState(() {
        _dirty = true;
        widget.onEdited?.call();
        _pageSyncRequest++;
        if (refresh == null) {
          _added[updated.id] = updated;
        }
      });
      await _syncHistory();
      if (refresh != null) {
        await refresh();
        if (mounted) {
          setState(() => _added.remove(updated.id));
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              annotationErrorMessage(AppLocalizations.of(context), error),
            ),
          ),
        );
      }
    }
  }

  Future<void> _addNote(PointDto point) => _run(() async {
    var contents = '';
    final input = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.stickyNoteContent),
        scrollable: true,
        content: TextField(
          autofocus: true,
          maxLines: 3,
          onChanged: (value) => contents = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, contents.trim()),
            child: Text(l10n.add),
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
        rect: RectDto(
          x1: point.x,
          y1: point.y - _noteSize,
          x2: point.x + _noteSize,
          y2: point.y,
        ),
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
            title: Text(l10n.addText),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  autofocus: true,
                  minLines: 2,
                  maxLines: 5,
                  decoration: InputDecoration(labelText: l10n.textBody),
                  onChanged: (value) => contents = value,
                ),
                DropdownButtonFormField<double>(
                  initialValue: fontSize,
                  decoration: InputDecoration(labelText: l10n.fontSize),
                  items: [
                    for (final size in const [10.0, 12.0, 14.0, 18.0, 24.0])
                      DropdownMenuItem(
                        value: size,
                        child: Text(l10n.pointsValue(size.toInt())),
                      ),
                  ],
                  onChanged: (value) {
                    fontSize = value ?? fontSize;
                  },
                ),
                DropdownButtonFormField<_AnnotationColor>(
                  initialValue: color,
                  decoration: InputDecoration(labelText: l10n.textColor),
                  items: [
                    for (final option in _AnnotationColor.values)
                      DropdownMenuItem(
                        value: option,
                        child: Text(option.label(l10n)),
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
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, (
                  text: contents,
                  fontSize: fontSize,
                  color: color,
                )),
                child: Text(l10n.add),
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

  AnnotationDto? _shapeBetween(PointDto start, PointDto end) {
    final preset = _inkPreset;
    return _shape.annotation(
      page: _page,
      start: start,
      end: end,
      color: preset.pdfColor,
      opacity: preset.opacity,
      width: preset.width.toDouble(),
    );
  }

  void _clearMoveSelection() {
    if (_tool == _Tool.move) {
      setState(() {
        _selectedShape = null;
        _tool = null;
      });
    }
  }

  Future<void> _commitMove(AnnotationDto moved) => _run(() async {
    await widget.store.update(moved);
    if (!mounted) return;
    _clearMoveSelection();
    setState(() {
      _pageSyncRequest++;
      _dirty = true;
      _added[moved.id] = moved;
    });
    await _syncHistory();
    final refresh = widget.refreshPreview;
    if (refresh != null) {
      await refresh();
      if (mounted) {
        setState(_added.clear);
      }
    }
  });

  void _updateDrag(PointDto point) {
    final start = _dragStart;
    if (start == null) {
      return;
    }
    _draft.value = switch (_tool) {
      _Tool.freeText => _AnnotationDraft(box: pdfRectBetween(start, point)),
      _Tool.shape => _AnnotationDraft(shape: _shapeBetween(start, point)),
      _Tool.move => _AnnotationDraft(
        shape: _selectedShape?.translated(start, point, _geometry.cropBox),
      ),
      _ => _AnnotationDraft(
        markup: _selection(start, point),
        markupSubtype: _markupSubtype,
      ),
    };
    _drawing.value = true;
  }

  HighlightSelection? _selection(PointDto start, PointDto end) {
    final characters = _characters;
    if (characters == null) {
      return null;
    }
    return selectHighlight(
      characters,
      start,
      end,
      extraWidth: _tool == _Tool.highlight
          ? _highlightPreset.width.toDouble()
          : 0,
    );
  }

  void _cancelDrag() {
    _dragStart = null;
    _draft.value = const _AnnotationDraft();
    _drawing.value = false;
  }

  void _finishDrag(PointDto end) {
    final start = _dragStart;
    _cancelDrag();
    if (start == null) {
      return;
    }
    if (_tool == _Tool.shape) {
      final shape = _shapeBetween(start, end);
      if (shape != null) _run(() => _add(shape));
    } else if (_tool == _Tool.move) {
      final selected = _selectedShape;
      if (selected != null) {
        final moved = selected.translated(start, end, _geometry.cropBox);
        if (moved.rect != selected.rect) _commitMove(moved);
      }
    } else if (_tool == _Tool.freeText) {
      final rect = pdfRectBetween(start, end);
      if (rect.x2 > rect.x1 && rect.y2 > rect.y1) {
        _addFreeText(rect);
      }
    } else if (_markupSubtype case final subtype?) {
      final preset = switch (subtype) {
        AnnotationSubtype.highlight => _highlightPreset,
        AnnotationSubtype.underline => _underlinePreset,
        AnnotationSubtype.strikeOut => _strikeOutPreset,
        _ => _highlightPreset,
      };
      final selection = _selection(start, end);
      if (selection != null) {
        _run(
          () => _add(
            AnnotationDto(
              id: '',
              page: _page,
              rect: selection.bounds,
              color: preset.pdfColor,
              opacity: preset.opacity,
              contents: selection.contents,
              subtype: subtype,
              quadPoints: selection.quads,
              strokes: const [],
              borderWidth: preset.width.toDouble(),
              fontSize: 0,
            ),
          ),
        );
      }
    }
  }

  void _finishInk() {
    final points = _draft.value.stroke;
    _cancelDrag();
    if (points.isEmpty) {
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
    final preset = _inkPreset;
    final padding = preset.width / 2;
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
          color: preset.pdfColor,
          opacity: preset.opacity,
          subtype: AnnotationSubtype.ink,
          quadPoints: const [],
          strokes: [points],
          borderWidth: preset.width.toDouble(),
          fontSize: 0,
        ),
      ),
    );
  }

  Future<void> _showAnnotations({String? noteId}) => _run(() async {
    final page = _page;
    final annotations = (await widget.store.listPage(page))
        .where((item) => noteId == null || item.id == noteId)
        .toList();
    if (!mounted) {
      return;
    }
    final action = await showModalBottomSheet<({String id, bool move})>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.75,
        child: SafeArea(
          child: ListView(
            children: [
              ListTile(
                title: Text(
                  noteId == null ? l10n.annotationList : l10n.stickyNoteContent,
                ),
              ),
              if (annotations.isEmpty)
                ListTile(title: Text(l10n.noAnnotations)),
              for (final annotation in annotations)
                ListTile(
                  title: Text(_subtypeLabel(l10n, annotation)),
                  subtitle: Text(
                    [
                      annotation.contents ??
                          annotation.text ??
                          l10n.noAnnotationContent,
                      l10n.annotationAuthor(
                        annotation.author ?? l10n.unknownAuthor,
                      ),
                      if (annotation.subtype == AnnotationSubtype.unsupported)
                        l10n.annotationTypeNotEditable,
                    ].join('\n'),
                  ),
                  trailing: annotation.subtype == AnnotationSubtype.unsupported
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (annotation.subtype ==
                                    AnnotationSubtype.highlight ||
                                annotation.subtype ==
                                    AnnotationSubtype.underline ||
                                annotation.subtype ==
                                    AnnotationSubtype.strikeOut)
                              IconButton(
                                key: ValueKey(
                                  'annotation-color-${annotation.id}',
                                ),
                                tooltip: l10n.changeColor,
                                icon: const Icon(Icons.palette_outlined),
                                onPressed: () =>
                                    _changeAnnotationColor(annotation),
                              ),
                            if (annotation.isShapeOrStamp)
                              IconButton(
                                key: ValueKey(
                                  'annotation-move-${annotation.id}',
                                ),
                                tooltip: l10n.move,
                                icon: const Icon(Icons.open_with),
                                onPressed: () => Navigator.pop(context, (
                                  id: annotation.id,
                                  move: true,
                                )),
                              ),
                            IconButton(
                              key: ValueKey(
                                'annotation-delete-${annotation.id}',
                              ),
                              tooltip: l10n.delete,
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () => Navigator.pop(context, (
                                id: annotation.id,
                                move: false,
                              )),
                            ),
                          ],
                        ),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) {
      return;
    }
    final id = action.id;
    if (action.move) {
      _cancelGesture();
      setState(() {
        _tool = _Tool.move;
        _selectedShape = annotations.firstWhere((item) => item.id == id);
        _signature = null;
        _signatureRect.value = null;
      });
      return;
    }
    if (_selectedShape?.id == id) _clearMoveSelection();
    await widget.store.delete(page, id);
    if (!mounted) {
      return;
    }
    final wasOverlay = _added.containsKey(id) || _notes.containsKey(id);
    setState(() {
      _pageSyncRequest++;
      _dirty = true;
      widget.onEdited?.call();
      _added.remove(id);
      _notes.remove(id);
    });
    await _syncHistory();
    await _loadNotes();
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
    if (!asCopy && !await confirmPdfOverwrite(context)) return;
    if (!mounted) return;
    final name = asCopy ? await askPdfName(context, widget.title) : null;
    if (!mounted || (asCopy && name == null)) {
      return;
    }
    final result = await widget.save(name);
    if (mounted) {
      setState(() {
        _dirty = false;
      });
      Navigator.pop(context, result);
    }
  });

  void _cancelGesture() {
    _pointers.clear();
    _signatureDrag = null;
    _pressStart = null;
    _drawingStylus = null;
    _cancelDrag();
  }

  void _resetView() {
    _cancelGesture();
    _transform.value = Matrix4.identity();
  }

  void _selectTool(_Tool tool) {
    _cancelGesture();
    setState(() {
      _tool = _tool == tool ? null : tool;
      _selectedShape = null;
      _signature = null;
      _signatureRect.value = null;
    });
  }

  Future<void> _selectSignature() => _run(() async {
    final store = widget.signatureStore ?? SignatureStore.local;
    final library = await store.load();
    if (!mounted) {
      return;
    }
    if (library.loadFailed) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.savedSignatureLoadFailed)));
    }
    final signature = await chooseSignature(context, store, library);
    if (signature == null || !mounted) {
      return;
    }
    if (!library.explanationSeen) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.aboutHandwrittenSignatures),
          scrollable: true,
          content: Text(l10n.handwrittenSignatureDetails),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.confirm),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) {
        return;
      }
      await store.markExplanationSeen();
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _tool = _Tool.signature;
      _selectedShape = null;
      _signature = SignaturePlacement(signature);
      _signatureRect.value = null;
    });
  });

  Future<void> _confirmSignature() => _run(() async {
    await _add(
      _signature!.toAnnotation(
        _signatureRect.value!,
        _geometry,
        _page,
        contents: l10n.handwrittenSignatureContents,
      ),
      simplifyInk: true,
    );
    if (mounted) {
      _selectTool(_Tool.signature);
    }
  });

  Offset _signaturePoint(Offset position, Rect page) =>
      (_transform.toScene(position) - page.topLeft) *
      (_geometry.displaySize.width / page.width);

  void _startSignatureDrag(PointerDownEvent event, Rect page) {
    final rect = _signatureRect.value;
    if (rect == null) {
      return;
    }
    final point = _signaturePoint(event.localPosition, page);
    final radius = math.min(
      rect.shortestSide * 0.4,
      16 *
          _geometry.displaySize.width /
          page.width /
          _transform.value.getMaxScaleOnAxis(),
    );
    int? handle;
    var nearest = radius;
    for (final (index, corner) in SignaturePlacement.corners(rect).indexed) {
      final distance = (corner - point).distance;
      if (distance < nearest) {
        nearest = distance;
        handle = index;
      }
    }
    if (handle != null || rect.contains(point)) {
      _signatureDrag = (start: point, rect: rect, handle: handle);
      _drawing.value = true;
    }
  }

  PointDto _viewportPoint(Offset position, Rect page) =>
      _point(_transform.toScene(position) - page.topLeft, page.size);

  void _pointerDown(PointerDownEvent event, Rect page) {
    if (page.isEmpty ||
        _busy ||
        _savingPresets ||
        (event.buttons & kPrimaryButton) == 0 ||
        (_drawingStylus != null && event.kind == PointerDeviceKind.touch)) {
      return;
    }
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 1) {
      final inside = page.contains(_transform.toScene(event.localPosition));
      _pressStart = inside || _tool == _Tool.note ? event.localPosition : null;
      final selected = _selectedShape;
      if (selected != null) {
        final target = localFromPdfRect(
          selected.rect,
          _geometry,
          page.size,
        ).inflate(kTouchSlop / _transform.value.getMaxScaleOnAxis());
        if (!target.contains(
          _transform.toScene(event.localPosition) - page.topLeft,
        )) {
          _pressStart = null;
        }
      }
      _dragged = false;
      if (_tool == _Tool.signature) {
        _startSignatureDrag(event, page);
      }
      if (inside &&
          _drawTool &&
          (event.kind == PointerDeviceKind.stylus ||
              event.kind == PointerDeviceKind.invertedStylus)) {
        _drawingStylus = event.pointer;
      }
      if (inside && _tool == _Tool.ink) {
        _draft.value = _AnnotationDraft(
          stroke: [_viewportPoint(event.localPosition, page)],
        );
        _drawing.value = true;
      }
    } else {
      // A multi-touch gesture cancels the draft until all fingers lift.
      _pressStart = null;
      _dragged = true;
      _drawingStylus = null;
      _signatureDrag = null;
      _cancelDrag();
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
    _constrainTransform(after - anchor * scale, scale, page, viewport);
  }

  void _constrainTransform(
    Offset translation,
    double scale,
    Rect page,
    Size viewport,
  ) {
    if (scale == 1) {
      if (!_transform.value.isIdentity()) {
        _transform.value = Matrix4.identity();
      }
      return;
    }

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
    if (page.isEmpty || previous == null) {
      return;
    }
    final position = event.localPosition;
    _pointers[event.pointer] = position;
    if (_pointers.length == 2) {
      final other = _pointers.entries
          .firstWhere((entry) => entry.key != event.pointer)
          .value;
      final span = (other - previous).distance;
      final nextSpan = (other - position).distance;
      var factor = 1.0;
      if (span >= _minimumPinchSpan && nextSpan >= _minimumPinchSpan) {
        final scale = _transform.value.getMaxScaleOnAxis();
        if (_pinchFrameScale == null) {
          _pinchFrameScale = scale;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _pinchFrameScale = null;
          });
        }
        final frameScale = _pinchFrameScale!;
        final nextScale = (scale * nextSpan / span).clamp(
          frameScale * 0.5,
          frameScale * 2.0,
        );
        factor = nextScale / scale;
      }
      _transformView(
        (other + previous) / 2,
        (other + position) / 2,
        factor,
        page,
        viewport,
      );
      return;
    }
    if (_pointers.length != 1) {
      return;
    }
    final start = _pressStart;
    final wasDragged = _dragged;
    if (start != null && (position - start).distance > kTouchSlop) {
      _dragged = true;
    }
    if (_tool == _Tool.signature) {
      final drag = _signatureDrag;
      final placement = _signature;
      if (drag != null && placement != null) {
        final delta = _signaturePoint(position, page) - drag.start;
        final handle = drag.handle;
        _signatureRect.value = handle == null
            ? placement.move(drag.rect, delta, _geometry.displaySize)
            : placement.resize(drag.rect, handle, delta, _geometry.displaySize);
      }
    } else if (!_drawTool) {
      if (_tool != _Tool.note || _dragged) {
        final anchor = !wasDragged && _tool == _Tool.note ? start! : previous;
        _transformView(anchor, position, 1, page, viewport);
      }
    } else if (start != null) {
      if (_tool == _Tool.ink) {
        _extendStroke(_viewportPoint(position, page));
      } else if (_dragged) {
        _dragStart ??= _viewportPoint(start, page);
        _updateDrag(_viewportPoint(position, page));
      }
    }
  }

  void _extendStroke(PointDto point) {
    final stroke = _draft.value.stroke;
    if (stroke.isNotEmpty && point != stroke.last) {
      stroke.add(point);
      _draft.value = _AnnotationDraft(stroke: stroke);
    }
  }

  void _pointerUp(PointerUpEvent event, Rect page) {
    if (_pointers.remove(event.pointer) == null) {
      return;
    }
    if (_drawingStylus == event.pointer) {
      _drawingStylus = null;
    }
    if (_signatureDrag != null) {
      _signatureDrag = null;
      _pressStart = null;
      _drawing.value = false;
      return;
    }
    final start = _pressStart;
    _pressStart = null;
    if (page.isEmpty || start == null) {
      _cancelDrag();
      return;
    }
    final point = _viewportPoint(event.localPosition, page);
    if (_draft.value.stroke.isNotEmpty) {
      _extendStroke(point);
      _finishInk();
    } else if (_dragStart != null) {
      _finishDrag(point);
    } else if (!_dragged &&
        (event.localPosition - start).distance <= kTouchSlop &&
        page.contains(_transform.toScene(event.localPosition))) {
      if (_tool == null || _tool == _Tool.note) {
        final local = _transform.toScene(event.localPosition) - page.topLeft;
        final zoom = _transform.value.getMaxScaleOnAxis();
        for (final entry in _notes.entries.toList().reversed) {
          if (_noteBounds(
            entry.value.rect,
            _geometry,
            page.size,
            zoom,
          ).contains(local)) {
            _showAnnotations(noteId: entry.key);
            return;
          }
        }
      }
      if (_tool == _Tool.signature) {
        _signatureRect.value = _signature!.initiallyAt(
          _signaturePoint(event.localPosition, page),
          _geometry.displaySize,
        );
        setState(() {});
      } else if (_tool == _Tool.note &&
          page.contains(_transform.toScene(start))) {
        _addNote(point);
      } else if (_tool == _Tool.stamp) {
        _run(() => _add(_stamp.annotation(_page, point, _geometry, l10n)));
      } else if (_tool == _Tool.freeText) {
        _addFreeText(
          anchoredAnnotationRect(point, _geometry, const Size(160, 48)),
        );
      }
    }
  }

  void _updateCanvasLayout(Size viewport, Rect page) {
    final layout = (viewport: viewport, page: page);
    if (_canvasLayout == layout) {
      return;
    }
    _canvasLayout = layout;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _canvasLayout != layout) {
        return;
      }
      if (page.isEmpty) {
        _cancelGesture();
      } else {
        final matrix = _transform.value;
        _constrainTransform(
          Offset(matrix.entry(0, 3), matrix.entry(1, 3)),
          matrix.getMaxScaleOnAxis(),
          page,
          viewport,
        );
      }
    });
  }

  Widget _canvas() => LayoutBuilder(
    builder: (context, constraints) {
      final viewport = constraints.biggest;
      final size = _geometry.displaySize;
      final fit = viewport.isEmpty || size.isEmpty
          ? 0.0
          : math.min(
              viewport.width / size.width,
              viewport.height / size.height,
            );
      final page = Alignment.center.inscribe(
        size * fit,
        Offset.zero & viewport,
      );
      _updateCanvasLayout(viewport, page);
      if (page.isEmpty) {
        return const SizedBox.expand();
      }
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) => _pointerDown(event, page),
        onPointerMove: (event) => _pointerMove(event, page, viewport),
        onPointerUp: (event) => _pointerUp(event, page),
        onPointerCancel: (event) {
          if (_pointers.remove(event.pointer) != null) {
            if (_drawingStylus == event.pointer) {
              _drawingStylus = null;
            }
            _pressStart = null;
            final drag = _signatureDrag;
            if (drag != null) {
              _signatureRect.value = drag.rect;
            }
            _signatureDrag = null;
            _cancelDrag();
          }
        },
        child: ClipRect(
          child: ValueListenableBuilder<Matrix4>(
            valueListenable: _transform,
            builder: (context, matrix, preview) => Transform(
              transform: matrix,
              child: Center(
                child: SizedBox.fromSize(
                  size: page.size,
                  child: ClipRect(
                    key: const ValueKey('annotation-canvas'),
                    child: CustomPaint(
                      foregroundPainter: _AnnotationOverlay(
                        l10n: l10n,
                        geometry: _geometry,
                        annotations: {
                          for (final entry in _added.entries)
                            if (entry.value.page == _page)
                              entry.key: entry.value,
                          ..._notes,
                        },
                        zoom: matrix.getMaxScaleOnAxis(),
                        draft: _draft,
                        selectedShape: _selectedShape,
                        signature: _signature,
                        signatureRect: _signatureRect,
                        inkPreset: _inkPreset,
                        highlightPreset: _highlightPreset,
                        underlinePreset: _underlinePreset,
                        strikeOutPreset: _strikeOutPreset,
                      ),
                      child: preview,
                    ),
                  ),
                ),
              ),
            ),
            child: RepaintBoundary(
              child: SizedBox.expand(child: widget.preview(_page)),
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: _drawing,
    child: _canvas(),
    builder: (context, drawing, canvas) => _buildScaffold(canvas!, drawing),
  );

  Widget _buildScaffold(Widget canvas, bool drawing) {
    final idle = !_busy && !_savingPresets && !drawing;
    final presetTool = _presetTool;
    return PopScope<T>(
      canPop: !_dirty && !_busy && !_savingPresets,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_savingPresets) {
          _discard();
        }
      },
      child: Shortcuts(
        shortcuts: _shortcuts,
        child: Actions(
          actions: <Type, Action<Intent>>{
            _UndoIntent: CallbackAction<_UndoIntent>(
              onInvoke: (_) {
                if (idle && _canUndo) {
                  _undo();
                }
                return null;
              },
            ),
            _RedoIntent: CallbackAction<_RedoIntent>(
              onInvoke: (_) {
                if (idle && _canRedo) {
                  _redo();
                }
                return null;
              },
            ),
          },
          child: Focus(
            autofocus: true,
            child: Scaffold(
              appBar: AppBar(
                title: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  if (widget.canOverwrite)
                    IconButton(
                      tooltip: l10n.overwriteSave,
                      onPressed: idle && _dirty
                          ? () => _save(asCopy: false)
                          : null,
                      icon: const Icon(Icons.save_outlined),
                    ),
                  IconButton(
                    tooltip: l10n.saveUnderNewName,
                    onPressed: idle && (_dirty || widget.restored)
                        ? () => _save(asCopy: true)
                        : null,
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
                          tooltip: l10n.previousPage,
                          onPressed: idle && _page > 0
                              ? () => _move(_page - 1)
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Text(l10n.counter(_page + 1, widget.pages.length)),
                        IconButton(
                          tooltip: l10n.nextPage,
                          onPressed: idle && _page + 1 < widget.pages.length
                              ? () => _move(_page + 1)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                        IconButton(
                          tooltip: l10n.fitWholePage,
                          onPressed: idle ? _resetView : null,
                          icon: const Icon(Icons.fit_screen),
                        ),
                        IconButton(
                          tooltip: l10n.undo,
                          onPressed: idle && _canUndo ? _undo : null,
                          icon: const Icon(Icons.undo),
                        ),
                        IconButton(
                          tooltip: l10n.redo,
                          onPressed: idle && _canRedo ? _redo : null,
                          icon: const Icon(Icons.redo),
                        ),
                        IconButton(
                          tooltip: l10n.annotationList,
                          onPressed: idle ? _showAnnotations : null,
                          icon: const Icon(Icons.list),
                        ),
                        IconButton(
                          tooltip: l10n.addStickyNote,
                          isSelected: _tool == _Tool.note,
                          onPressed: idle
                              ? () => _selectTool(_Tool.note)
                              : null,
                          icon: const Icon(Icons.sticky_note_2_outlined),
                          selectedIcon: const Icon(Icons.sticky_note_2),
                        ),
                        IconButton(
                          tooltip: l10n.inkAnnotation,
                          isSelected: _tool == _Tool.ink,
                          onPressed: idle && !_loadingPresets
                              ? () => _selectTool(_Tool.ink)
                              : null,
                          icon: const Icon(Icons.draw_outlined),
                          selectedIcon: const Icon(Icons.draw),
                        ),
                        IconButton(
                          tooltip: l10n.textFieldType,
                          isSelected: _tool == _Tool.freeText,
                          onPressed: idle
                              ? () => _selectTool(_Tool.freeText)
                              : null,
                          icon: const Icon(Icons.text_fields),
                        ),
                        IconButton(
                          tooltip: l10n.highlight,
                          isSelected: _tool == _Tool.highlight,
                          onPressed:
                              idle &&
                                  !_loadingPresets &&
                                  (_characters?.isNotEmpty ?? false)
                              ? () => _selectTool(_Tool.highlight)
                              : null,
                          icon: const Icon(Icons.highlight),
                        ),
                        IconButton(
                          tooltip: l10n.underline,
                          isSelected: _tool == _Tool.underline,
                          onPressed:
                              idle &&
                                  !_loadingPresets &&
                                  (_characters?.isNotEmpty ?? false)
                              ? () => _selectTool(_Tool.underline)
                              : null,
                          icon: const Icon(Icons.format_underlined),
                        ),
                        IconButton(
                          tooltip: l10n.strikethrough,
                          isSelected: _tool == _Tool.strikeOut,
                          onPressed:
                              idle &&
                                  !_loadingPresets &&
                                  (_characters?.isNotEmpty ?? false)
                              ? () => _selectTool(_Tool.strikeOut)
                              : null,
                          icon: const Icon(Icons.strikethrough_s),
                        ),
                        PopupMenuButton<ShapeTool>(
                          tooltip: l10n.shape,
                          enabled: idle && !_loadingPresets,
                          icon: Icon(
                            _tool == _Tool.shape
                                ? Icons.category
                                : Icons.category_outlined,
                          ),
                          initialValue: _tool == _Tool.shape ? _shape : null,
                          onSelected: (shape) {
                            if (_tool != _Tool.shape || _shape == shape) {
                              _selectTool(_Tool.shape);
                            }
                            setState(() => _shape = shape);
                          },
                          itemBuilder: (context) => [
                            for (final shape in ShapeTool.values)
                              PopupMenuItem(
                                value: shape,
                                child: Text(shape.label(l10n)),
                              ),
                          ],
                        ),
                        PopupMenuButton<StampTool>(
                          tooltip: l10n.stamp,
                          enabled: idle,
                          icon: Icon(
                            _tool == _Tool.stamp
                                ? Icons.approval
                                : Icons.approval_outlined,
                          ),
                          initialValue: _tool == _Tool.stamp ? _stamp : null,
                          onSelected: (stamp) {
                            if (_tool != _Tool.stamp || _stamp == stamp) {
                              _selectTool(_Tool.stamp);
                            }
                            setState(() => _stamp = stamp);
                          },
                          itemBuilder: (context) => [
                            for (final stamp in StampTool.values)
                              PopupMenuItem(
                                value: stamp,
                                child: Text(stamp.displayLabel(l10n)),
                              ),
                          ],
                        ),
                        IconButton(
                          tooltip: l10n.signatureFieldType,
                          isSelected: _tool == _Tool.signature,
                          onPressed: idle ? _selectSignature : null,
                          icon: const Icon(Icons.gesture),
                        ),
                      ],
                    ),
                    if (presetTool != null)
                      PenPresetToolbar(
                        tool: presetTool,
                        presets: _presets.forTool(presetTool),
                        enabled: idle,
                        onChange: (list) => _changePresets(presetTool, list),
                      ),
                    if (_tool == _Tool.move)
                      Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(l10n.dragAnnotationToMove),
                          TextButton(
                            onPressed: idle ? _clearMoveSelection : null,
                            child: Text(l10n.cancel),
                          ),
                        ],
                      ),
                    if (_tool == _Tool.signature)
                      Column(
                        children: [
                          Text(l10n.signaturePlacementHint),
                          Wrap(
                            alignment: WrapAlignment.center,
                            children: [
                              TextButton(
                                onPressed: idle
                                    ? () => _selectTool(_Tool.signature)
                                    : null,
                                child: Text(l10n.cancelSignaturePlacement),
                              ),
                              FilledButton(
                                onPressed: idle && _signatureRect.value != null
                                    ? _confirmSignature
                                    : null,
                                child: Text(l10n.confirmSignature),
                              ),
                            ],
                          ),
                        ],
                      ),
                    if (_characters?.isEmpty ?? false)
                      Text(l10n.noSelectableText),
                    if (_textLoadFailed) Text(l10n.loadPageTextFailed),
                    Expanded(child: canvas),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _subtypeLabel(AppLocalizations l10n, AnnotationDto annotation) =>
    switch (annotation.subtype) {
      AnnotationSubtype.text => l10n.stickyNote,
      AnnotationSubtype.ink =>
        isSignatureContents(annotation.contents)
            ? l10n.signatureFieldType
            : l10n.inkAnnotation,
      AnnotationSubtype.highlight => l10n.highlight,
      AnnotationSubtype.underline => l10n.underline,
      AnnotationSubtype.strikeOut => l10n.strikethrough,
      AnnotationSubtype.freeText => l10n.textFieldType,
      AnnotationSubtype.square => l10n.rectangleShape,
      AnnotationSubtype.circle => l10n.ovalShape,
      AnnotationSubtype.line =>
        annotation.lineEndEnding == 'OpenArrow' ||
                annotation.lineEndEnding == 'ClosedArrow' ||
                annotation.lineStartEnding == 'OpenArrow' ||
                annotation.lineStartEnding == 'ClosedArrow'
            ? l10n.arrowShape
            : l10n.lineShape,
      AnnotationSubtype.stamp =>
        StampTool.displayPreset(l10n, annotation.stampPreset) ?? l10n.stamp,
      AnnotationSubtype.unsupported =>
        annotation.unsupportedSubtype ?? l10n.unsupported,
    };

class _AnnotationDraft {
  const _AnnotationDraft({
    this.stroke = const [],
    this.box,
    this.markup,
    this.markupSubtype,
    this.shape,
  });

  final List<PointDto> stroke;
  final RectDto? box;
  final HighlightSelection? markup;
  final AnnotationSubtype? markupSubtype;
  final AnnotationDto? shape;
}

Rect _noteBounds(
  RectDto rect,
  PageGeometry geometry,
  Size display,
  double zoom,
) {
  final anchor = localFromPdfPoint(
    PointDto(x: rect.x1, y: rect.y2),
    geometry,
    display,
  );
  return anchor & Size.square(_noteSize / zoom);
}

class _AnnotationOverlay extends CustomPainter {
  _AnnotationOverlay({
    required this.l10n,
    required this.geometry,
    required this.annotations,
    required this.zoom,
    required this.draft,
    required this.selectedShape,
    required this.inkPreset,
    required this.highlightPreset,
    required this.underlinePreset,
    required this.strikeOutPreset,
    required this.signature,
    required this.signatureRect,
  }) : super(repaint: Listenable.merge([draft, signatureRect]));

  final AppLocalizations l10n;

  final PageGeometry geometry;
  final Map<String, AnnotationDto> annotations;
  final double zoom;
  final ValueNotifier<_AnnotationDraft> draft;
  final AnnotationDto? selectedShape;
  final PenPreset inkPreset;
  final PenPreset highlightPreset;
  final PenPreset underlinePreset;
  final PenPreset strikeOutPreset;
  final SignaturePlacement? signature;
  final ValueNotifier<Rect?> signatureRect;

  @override
  void paint(Canvas canvas, Size display) {
    final scale = display.width / geometry.displaySize.width;
    Offset toLocal(PointDto point) =>
        localFromPdfPoint(point, geometry, display);
    Rect toLocalRect(RectDto rect) => localFromPdfRect(rect, geometry, display);

    void drawStroke(List<PointDto> points, Color color, double width) {
      if (points.isEmpty) {
        return;
      }
      final start = toLocal(points.first);
      if (points.length == 1) {
        canvas.drawCircle(start, width * scale / 2, Paint()..color = color);
        return;
      }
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

    void drawHighlight(List<QuadDto> quads, Color color) {
      final paint = Paint()
        ..color = color
        ..blendMode = BlendMode.multiply;
      for (final quad in quads) {
        canvas.drawRect(
          Rect.fromPoints(toLocal(quad.points[0]), toLocal(quad.points[3])),
          paint,
        );
      }
    }

    void drawMarkup(
      AnnotationSubtype subtype,
      List<QuadDto> quads,
      Color color,
      double lineWidth,
    ) {
      if (subtype == AnnotationSubtype.highlight) {
        drawHighlight(quads, color);
        return;
      }
      if (subtype != AnnotationSubtype.underline &&
          subtype != AnnotationSubtype.strikeOut) {
        return;
      }
      final paint = Paint()
        ..color = color
        ..strokeCap = StrokeCap.round;
      for (final quad in quads) {
        if (quad.points.length != 4) {
          continue;
        }
        final topLeft = toLocal(quad.points[0]);
        final topRight = toLocal(quad.points[1]);
        final bottomLeft = toLocal(quad.points[2]);
        final bottomRight = toLocal(quad.points[3]);
        final height =
            ((topLeft - bottomLeft).distance +
                (topRight - bottomRight).distance) /
            2;
        paint.strokeWidth = math.max(lineWidth * scale, 1.0 / zoom).toDouble();
        if (subtype == AnnotationSubtype.underline) {
          final inset = height > 1e-3
              ? (lineWidth * scale * 0.75 / height).clamp(0.0, 0.25)
              : 0.0;
          canvas.drawLine(
            Offset.lerp(bottomLeft, topLeft, inset)!,
            Offset.lerp(bottomRight, topRight, inset)!,
            paint,
          );
        } else {
          canvas.drawLine(
            Offset.lerp(bottomLeft, topLeft, 0.45)!,
            Offset.lerp(bottomRight, topRight, 0.45)!,
            paint,
          );
        }
      }
    }

    final current = draft.value;
    for (final entry in annotations.entries) {
      final annotation = entry.value;
      if (annotation.isShapeOrStamp) {
        if (current.shape == null || entry.key != selectedShape?.id) {
          annotation.paintShape(canvas, geometry, display, l10n);
        }
      } else if (annotation.subtype == AnnotationSubtype.text) {
        final rect = _noteBounds(annotation.rect, geometry, display, zoom);
        final fold = rect.width / 4;
        canvas.drawPath(
          Path()
            ..moveTo(rect.left, rect.top)
            ..lineTo(rect.right - fold, rect.top)
            ..lineTo(rect.right, rect.top + fold)
            ..lineTo(rect.right, rect.bottom)
            ..lineTo(rect.left, rect.bottom)
            ..close(),
          Paint()..color = Colors.amber,
        );
      } else if (annotation.subtype == AnnotationSubtype.freeText) {
        final rect = toLocalRect(annotation.rect);
        final color = annotation.textColor ?? const ColorDto(r: 0, g: 0, b: 0);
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
      } else if (annotation.subtype == AnnotationSubtype.highlight ||
          annotation.subtype == AnnotationSubtype.underline ||
          annotation.subtype == AnnotationSubtype.strikeOut) {
        final color = annotation.color ?? const ColorDto(r: 1, g: 1, b: 0);
        drawMarkup(
          annotation.subtype,
          annotation.quadPoints,
          Color.from(
            alpha: annotation.opacity,
            red: color.r,
            green: color.g,
            blue: color.b,
          ),
          annotation.borderWidth,
        );
      }
      final ink = annotation.color;
      if (ink != null) {
        for (final stroke in annotation.strokes) {
          drawStroke(
            stroke,
            Color.from(
              alpha: annotation.opacity,
              red: ink.r,
              green: ink.g,
              blue: ink.b,
            ),
            annotation.borderWidth,
          );
        }
      }
    }
    current.shape?.paintShape(canvas, geometry, display, l10n);
    if (selectedShape case final selection?) {
      canvas.drawRect(
        toLocalRect(current.shape?.rect ?? selection.rect),
        Paint()
          ..color = Colors.blue
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 / zoom,
      );
    }
    drawStroke(
      current.stroke,
      inkPreset.previewColor,
      inkPreset.width.toDouble(),
    );
    final box = current.box;
    if (box != null) {
      canvas.drawRect(
        toLocalRect(box),
        Paint()..color = Colors.blue.withValues(alpha: .18),
      );
    }
    final markupSubtype = current.markupSubtype;
    if (markupSubtype != null) {
      final preset = switch (markupSubtype) {
        AnnotationSubtype.highlight => highlightPreset,
        AnnotationSubtype.underline => underlinePreset,
        AnnotationSubtype.strikeOut => strikeOutPreset,
        _ => highlightPreset,
      };
      drawMarkup(
        markupSubtype,
        current.markup?.quads ?? const [],
        preset.previewColor,
        preset.width.toDouble(),
      );
    }
    final placement = signatureRect.value;
    if (placement != null) {
      signature?.paint(canvas, placement, scale, zoom);
    }
  }

  @override
  bool shouldRepaint(_AnnotationOverlay oldDelegate) => true;
}
