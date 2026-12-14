import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../annotations/annotation_geometry.dart';
import '../editor/edit_autosave.dart';
import '../editor/page_organizer.dart';
import '../editor/unsaved_edit_dialog.dart';
import '../l10n/app_localizations.dart';
import '../src/rust/api/annotation_api.dart';
import '../src/rust/api/forms_api.dart';
import 'form_errors.dart';
import 'form_store.dart';

typedef _Target = ({int field, int widget, int page, RectDto rect});

class FormsPage<T extends Object> extends StatefulWidget {
  const FormsPage({
    super.key,
    required this.title,
    required this.initialPage,
    required this.pages,
    required this.initialFields,
    required this.preview,
    required this.store,
    required this.canOverwrite,
    this.discardResult,
    required this.save,
    this.refreshPreview,
    this.autosave,
  });

  final String title;
  final int initialPage;
  final List<PageGeometry> pages;
  final List<FormFieldDto> initialFields;
  final Widget Function(int page) preview;
  final FormStore store;
  final bool canOverwrite;
  final T? discardResult;
  final Future<T> Function(String? name) save;
  final Future<void> Function()? refreshPreview;
  final EditAutosave? autosave;

  @override
  State<FormsPage<T>> createState() => _FormsPageState<T>();
}

class _FormsPageState<T extends Object> extends State<FormsPage<T>> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  final _transform = TransformationController();
  final _text = TextEditingController();
  final _textFocus = FocusNode();
  final _formFocus = FocusNode();
  late List<FormFieldDto> _fields = widget.initialFields;
  late final List<_Target> _targets = _collectTargets();
  late int _page = widget.initialPage.clamp(0, widget.pages.length - 1);
  _Target? _active;
  Set<String> _selection = {};
  bool _busy = false;
  bool _dirty = false;
  bool _confirmingDiscard = false;
  bool _reveal = false;
  String? _textError;
  Size _viewport = Size.zero;
  Size _display = Size.zero;

  FormFieldDto? get _field => _active == null ? null : _fields[_active!.field];

  bool get _hasTextInput => switch (_field) {
    FormFieldDto(kind: 'text') ||
    FormFieldDto(kind: 'combo', edit: true) => true,
    _ => false,
  };

  String _inputValue(FormFieldDto field) => field.kind == 'text'
      ? field.textValue ?? ''
      : field.selected.firstOrNull ?? '';

  bool get _pending => _hasTextInput
      ? _text.text != _inputValue(_field!)
      : _field?.multiSelect == true &&
            !setEquals(_selection, _field!.selected.toSet());

  bool _isComposing(TextEditingValue value) =>
      value.isComposingRangeValid && !value.composing.isCollapsed;

  @override
  void initState() {
    super.initState();
    _text.addListener(_textChanged);
    widget.autosave?.prepare = _commitDraftInput;
  }

  @override
  void dispose() {
    widget.autosave?.prepare = null;
    _transform.dispose();
    _text.dispose();
    _textFocus.dispose();
    _formFocus.dispose();
    super.dispose();
  }

  void _textChanged() {
    if (!_busy && _hasTextInput) {
      if (_pending && !_isComposing(_text.value)) widget.autosave?.changed();
      setState(() {
        _textError = null;
      });
    }
  }

  List<_Target> _collectTargets() {
    final targets = <_Target>[];
    for (final (index, field) in widget.initialFields.indexed) {
      for (final (position, item) in field.widgets.indexed) {
        final page = item.page;
        final rect = item.rect;
        if (page == null ||
            page < 0 ||
            page >= widget.pages.length ||
            rect == null ||
            rect.length != 4 ||
            !rect.every((value) => value.isFinite)) {
          continue;
        }
        final target = (
          field: index,
          widget: position,
          page: page,
          rect: RectDto(x1: rect[0], y1: rect[1], x2: rect[2], y2: rect[3]),
        );
        final size = widget.pages[page].displaySize;
        final bounds = _localRect(target, size);
        if (bounds.overlaps(Offset.zero & size)) {
          targets.add(target);
        }
      }
    }
    targets.sort((a, b) {
      final pageOrder = a.page.compareTo(b.page);
      if (pageOrder != 0) {
        return pageOrder;
      }
      final size = widget.pages[a.page].displaySize;
      final first = _localRect(a, size);
      final second = _localRect(b, size);
      final rowOrder = first.top.compareTo(second.top);
      if (rowOrder != 0) {
        return rowOrder;
      }
      final columnOrder = first.left.compareTo(second.left);
      return columnOrder == 0 ? a.field.compareTo(b.field) : columnOrder;
    });
    return targets;
  }

  Rect _localRect(_Target target, Size size) =>
      localFromPdfRect(target.rect, widget.pages[target.page], size);

  bool _supported(_Target target) {
    final field = _fields[target.field];
    return switch (field.kind) {
      'text' || 'checkbox' || 'combo' || 'list' => true,
      'radio' => target.widget < field.options.length,
      _ => false,
    };
  }

  bool _editable(_Target target) =>
      !_fields[target.field].readOnly && _supported(target);

  _Target? _neighbor(int direction) {
    final candidates = direction > 0 ? _targets : _targets.reversed;
    final active = _active;
    if (active == null) {
      return candidates.where((target) {
            return _editable(target) &&
                (direction > 0 ? target.page >= _page : target.page <= _page);
          }).firstOrNull ??
          candidates.where(_editable).firstOrNull;
    }
    return candidates
        .skipWhile((target) => target != active)
        .skip(1)
        .where(_editable)
        .firstOrNull;
  }

  void _message(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(Future<void> Function() action, String failure) async {
    if (_busy || _confirmingDiscard) {
      return;
    }
    setState(() {
      _busy = true;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        _message(
          formErrorMessage(
            AppLocalizations.of(context),
            error,
            fallback: failure,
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

  Future<void> _update(
    Future<void> Function() change, {
    bool refresh = true,
  }) async {
    await change();
    if (!mounted) {
      return;
    }
    setState(() {
      _dirty = true;
    });
    if (refresh) widget.autosave?.changed();
    final fields = await widget.store.fields();
    if (!mounted) {
      return;
    }
    final field = _active?.field;
    if (field != null && _hasTextInput) {
      final value = _inputValue(fields[field]);
      if (_text.text != value) {
        _text.value = TextEditingValue(
          text: value,
          selection: TextSelection.collapsed(offset: value.length),
        );
      }
    }
    setState(() {
      _fields = fields;
      if (field != null) {
        _selection = fields[field].selected.toSet();
      }
    });
    try {
      if (refresh) await widget.refreshPreview?.call();
    } catch (_) {
      if (mounted) {
        _message(l10n.pdfPreviewUpdateFailed);
      }
    }
  }

  Future<bool> _commitDraftInput() async {
    if (!mounted) return false;
    if (_busy ||
        _confirmingDiscard ||
        !_pending ||
        (_hasTextInput && _isComposing(_text.value))) {
      return _dirty;
    }
    await _run(() async {
      final committed = await _commitInput(refresh: false);
      if (committed && mounted) {
        // The snapshot must finish even if backgrounding delays the next frame.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(
              _run(() async {
                await widget.refreshPreview?.call();
              }, l10n.pdfPreviewUpdateFailed),
            );
          }
        });
      }
    }, l10n.formAutosaveFailed);
    return _dirty;
  }

  Future<bool> _commitInput({bool refresh = true}) async {
    final field = _field;
    if (field == null || !_pending) {
      return true;
    }
    if (_hasTextInput) {
      if (_isComposing(_text.value)) {
        setState(() {
          _textError = l10n.finishTextComposition;
        });
        return false;
      }
      final value = _text.text;
      final max = field.maxLen;
      if (field.kind == 'text' && max != null && pdfTextLength(value) > max) {
        setState(() {
          _textError = l10n.formCharacterLimit(max);
        });
        return false;
      }
      await _update(
        () => field.kind == 'text'
            ? widget.store.setText(field.name, value)
            : widget.store.setChoice(field.name, value.isEmpty ? [] : [value]),
        refresh: refresh,
      );
    } else {
      await _update(
        () => widget.store.setChoice(field.name, _selection.toList()),
        refresh: refresh,
      );
    }
    return true;
  }

  void _open(_Target? target, {int? page}) {
    final field = target == null ? null : _fields[target.field];
    if (field != null) {
      final value = _inputValue(field);
      _text.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    }
    setState(() {
      _active = target;
      _page = target?.page ?? page ?? _page;
      _selection = field?.selected.toSet() ?? {};
      _textError = null;
      _reveal = target != null;
    });
    if (_hasTextInput) {
      // Selecting between two text fields keeps the keyboard visible.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _active == target) {
          _textFocus.requestFocus();
        }
      });
    } else {
      _formFocus.requestFocus();
    }
  }

  Future<void> _changeButton(_Target target) {
    final field = _fields[target.field];
    if (field.kind == 'checkbox') {
      return _update(
        () => widget.store.setChecked(field.name, field.checked != true),
      );
    }
    final value = field.options[target.widget].exportValue;
    return field.selected.contains(value)
        ? Future.value()
        : _update(() => widget.store.setRadio(field.name, value));
  }

  void _tap(_Target target) {
    if (_fields[target.field].readOnly) {
      _message(l10n.readOnlyField);
      return;
    }
    if (!_supported(target)) {
      _message(l10n.unsupportedFieldType);
      return;
    }
    unawaited(
      _run(() async {
        if (_active != target && !await _commitInput()) {
          return;
        }
        if (!mounted) {
          return;
        }
        if (_active != target) {
          _open(target);
        }
        final kind = _fields[target.field].kind;
        if (kind == 'checkbox' || kind == 'radio') {
          await _changeButton(target);
        }
      }, l10n.applyFormInputFailed),
    );
  }

  void _move(_Target? target, {int? page}) {
    unawaited(
      _run(() async {
        if (await _commitInput() && mounted) {
          _open(target, page: page);
        }
      }, l10n.applyFormInputFailed),
    );
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.tab) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent && !_busy) {
      final next = _neighbor(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      if (next != null) {
        _move(next);
      }
    }
    return KeyEventResult.handled;
  }

  bool _empty(FormFieldDto field) => switch (field.kind) {
    'text' => field.textValue?.trim().isNotEmpty != true,
    'checkbox' => field.checked != true,
    'radio' => field.selected.isEmpty && field.checked != true,
    'combo' ||
    'list' => !field.selected.any((value) => value.trim().isNotEmpty),
    _ => field.textValue?.isNotEmpty != true && field.checked != true,
  };

  void _save({required bool asCopy}) {
    unawaited(
      _run(() async {
        if (!await _commitInput() || !mounted) {
          return;
        }
        _formFocus.requestFocus();
        final missing = _fields.indexed.where(
          (entry) => entry.$2.required_ && _empty(entry.$2),
        );
        if (missing.isNotEmpty) {
          // -1 means proceed with missing values. Dismissal cancels the save.
          final choice = await showModalBottomSheet<int>(
            context: context,
            showDragHandle: true,
            builder: (context) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(title: Text(l10n.missingRequiredFields)),
                  for (final (index, field) in missing)
                    ListTile(
                      title: Text(field.name),
                      enabled: _targets.any((target) => target.field == index),
                      onTap: () => Navigator.pop(context, index),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(context, -1),
                    child: Text(l10n.saveIncompleteForm),
                  ),
                ],
              ),
            ),
          );
          if (!mounted || choice == null) {
            return;
          }
          if (choice >= 0) {
            final target = _targets.firstWhere(
              (target) => target.field == choice,
            );
            if (_editable(target)) {
              _open(target);
            } else {
              _open(null, page: target.page);
              setState(() {
                _reveal = true;
              });
              _scheduleViewportUpdate(target);
              _message(
                _fields[choice].readOnly
                    ? l10n.readOnlyField
                    : l10n.unsupportedFieldType,
              );
            }
            return;
          }
        }
        if (!asCopy && !await confirmPdfOverwrite(context)) return;
        if (!mounted) return;
        final name = asCopy ? await askPdfName(context, widget.title) : null;
        if (!mounted || (asCopy && name == null)) {
          return;
        }
        final result = await widget.save(name);
        if (mounted) {
          Navigator.pop(context, result);
        }
      }, l10n.saveFormFailed),
    );
  }

  Future<void> _discard() async {
    if (_busy || _confirmingDiscard || !(_dirty || _pending)) {
      return;
    }
    _confirmingDiscard = true;
    final action = await askUnsavedEditAction(context);
    _confirmingDiscard = false;
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    switch (action) {
      case UnsavedEditAction.discard:
        Navigator.pop(context, widget.discardResult);
      case UnsavedEditAction.save:
        _save(asCopy: !widget.canOverwrite);
      case null:
        break;
    }
  }

  String _kindLabel(FormFieldDto field) => switch (field.kind) {
    'text' => l10n.textFieldType,
    'checkbox' => l10n.checkboxFieldType,
    'radio' => l10n.radioFieldType,
    'combo' => l10n.comboFieldType,
    'list' => l10n.listFieldType,
    'signature' => l10n.signatureFieldType,
    'button' => l10n.buttonFieldType,
    _ => l10n.unknownFieldType,
  };

  String _optionLabel(FormFieldDto field, String value) =>
      field.options
          .where((option) => option.exportValue == value)
          .firstOrNull
          ?.displayName ??
      value;

  String _valueLabel(_Target target, FormFieldDto field) =>
      switch (field.kind) {
        'text' when field.password && !_empty(field) => l10n.fieldFilled,
        'text' => _empty(field) ? l10n.fieldEmpty : field.textValue!,
        'checkbox' =>
          field.checked == true ? l10n.fieldChecked : l10n.fieldUnchecked,
        'radio' when target.widget < field.options.length =>
          l10n.formRadioValue(
            field.options[target.widget].displayName,
            field.selected.contains(field.options[target.widget].exportValue)
                ? l10n.fieldSelected
                : l10n.fieldUnselected,
          ),
        'combo' || 'list' =>
          field.selected.isEmpty
              ? l10n.fieldUnselected
              : field.selected
                    .map((value) => _optionLabel(field, value))
                    .join(l10n.listSeparator),
        _ => l10n.fieldEmpty,
      };

  Rect get _pageRect =>
      Alignment.center.inscribe(_display, Offset.zero & _viewport);

  void _scheduleViewportUpdate([_Target? target]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _viewport.isEmpty) {
        return;
      }
      _clampViewport(target ?? (_reveal ? _active : null));
      _reveal = false;
    });
  }

  void _clampViewport([_Target? target]) {
    final scale = _transform.value.getMaxScaleOnAxis().clamp(1.0, 5.0);
    final page = _pageRect;
    var x = _transform.value.storage[12];
    var y = _transform.value.storage[13];
    if (target != null && target.page == _page) {
      final local =
          _localRect(
            target,
            _display,
          ).intersect(Offset.zero & _display).center +
          page.topLeft;
      x = _viewport.width / 2 - local.dx * scale;
      y = _viewport.height / 2 - local.dy * scale;
    }
    double clampAxis(
      double offset,
      double start,
      double extent,
      double viewport,
    ) {
      if (extent * scale <= viewport) {
        return (viewport - extent * scale) / 2 - start * scale;
      }
      return offset.clamp(viewport - (start + extent) * scale, -start * scale);
    }

    x = clampAxis(x, page.left, page.width, _viewport.width);
    y = clampAxis(y, page.top, page.height, _viewport.height);
    final next = Matrix4.diagonal3Values(scale, scale, scale)
      ..setTranslationRaw(x, y, 0);
    if (_transform.value != next) {
      _transform.value = next;
    }
  }

  Rect _fieldRect(_Target target) => _localRect(
    target,
    _display,
  ).intersect(Offset.zero & _display).shift(_pageRect.topLeft);

  Rect _hitRect(Rect rect, double scale) {
    final hitWidth = math.min(
      _viewport.width,
      math.max(rect.width, 48 / scale),
    );
    final hitHeight = math.min(
      _viewport.height,
      math.max(rect.height, 48 / scale),
    );
    return Rect.fromLTWH(
      (rect.center.dx - hitWidth / 2).clamp(0, _viewport.width - hitWidth),
      (rect.center.dy - hitHeight / 2).clamp(0, _viewport.height - hitHeight),
      hitWidth,
      hitHeight,
    );
  }

  void _tapAt(Offset point, List<_Target> visible) {
    final scale = _transform.value.getMaxScaleOnAxis();
    _Target? closest;
    var bestDistance = double.infinity;
    var bestCenter = double.infinity;
    // Expanded targets can overlap. Prefer the closest actual PDF rectangle.
    for (final target in visible) {
      final rect = _fieldRect(target);
      if (!_hitRect(rect, scale).contains(point)) {
        continue;
      }
      final nearest = Offset(
        point.dx.clamp(rect.left, rect.right),
        point.dy.clamp(rect.top, rect.bottom),
      );
      final distance = (point - nearest).distanceSquared;
      final center = (point - rect.center).distanceSquared;
      if (distance < bestDistance ||
          (distance == bestDistance && center < bestCenter)) {
        closest = target;
        bestDistance = distance;
        bestCenter = center;
      }
    }
    if (closest != null) {
      _tap(closest);
    }
  }

  Widget _highlight(_Target target, double scale) {
    final field = _fields[target.field];
    final rect = _fieldRect(target);
    final hit = _hitRect(rect, scale);
    final color = !_editable(target)
        ? Colors.blueGrey
        : field.required_
        ? Colors.deepOrange
        : Colors.blue;
    return Positioned.fromRect(
      rect: hit,
      child: Semantics(
        container: true,
        button: true,
        label: [
          field.name,
          _kindLabel(field),
          if (field.required_) l10n.fieldRequired,
          if (field.readOnly) l10n.fieldReadOnly,
        ].join(l10n.listSeparator),
        value: _valueLabel(target, field),
        onTap: _busy ? null : () => _tap(target),
        child: Stack(
          children: [
            Positioned.fromRect(
              rect: rect.shift(-hit.topLeft),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: color.withValues(
                    alpha: _editable(target) ? 0.18 : 0.07,
                  ),
                  border: Border.all(
                    color: color.withValues(
                      alpha: _editable(target) ? 1 : 0.45,
                    ),
                    width: (target == _active ? 2 : 1) / scale,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _canvas() => LayoutBuilder(
    builder: (context, constraints) {
      final viewport = constraints.biggest;
      if (viewport.isEmpty) {
        return const SizedBox.shrink();
      }
      final size = widget.pages[_page].displaySize;
      final scale = math.min(
        viewport.width / size.width,
        viewport.height / size.height,
      );
      final display = size * scale;
      if (viewport != _viewport || display != _display || _reveal) {
        _reveal = _active != null;
        _viewport = viewport;
        _display = display;
        _scheduleViewportUpdate();
      }
      final visible = _targets.where((target) => target.page == _page).toList();
      return InteractiveViewer(
        transformationController: _transform,
        minScale: 1,
        maxScale: 5,
        onInteractionEnd: (_) => _clampViewport(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fromRect(rect: _pageRect, child: widget.preview(_page)),
            AnimatedBuilder(
              animation: _transform,
              builder: (context, _) => GestureDetector(
                excludeFromSemantics: true,
                behavior: HitTestBehavior.opaque,
                onTapUp: _busy
                    ? null
                    : (event) => _tapAt(event.localPosition, visible),
                child: Stack(
                  children: [
                    for (final target in visible)
                      _highlight(target, _transform.value.getMaxScaleOnAxis()),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _inputSheet(FormFieldDto field, double maxHeight) {
    final previous = _neighbor(-1);
    final next = _neighbor(1);
    final target = _active!;
    final multiline = field.multiline && !field.password;
    final max = field.kind == 'text' ? field.maxLen : null;
    return Material(
      elevation: 4,
      color: Theme.of(context).colorScheme.surface,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          children: [
            Text(
              field.required_ ? l10n.requiredFieldName(field.name) : field.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            Wrap(
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: _busy || previous == null
                      ? null
                      : () => _move(previous),
                  child: Text(l10n.previous),
                ),
                TextButton(
                  onPressed: _busy || next == null ? null : () => _move(next),
                  child: Text(l10n.next),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _move(null),
                  child: Text(l10n.done),
                ),
              ],
            ),
            if (_hasTextInput)
              TextField(
                controller: _text,
                focusNode: _textFocus,
                obscureText: field.password,
                minLines: multiline ? 2 : 1,
                maxLines: multiline ? 3 : 1,
                keyboardType: multiline
                    ? TextInputType.multiline
                    : TextInputType.text,
                textInputAction: multiline
                    ? TextInputAction.newline
                    : TextInputAction.done,
                // 上限は PDF コア（F1）と同じく Unicode スカラー値で数える。
                buildCounter:
                    (
                      _, {
                      required currentLength,
                      required isFocused,
                      required maxLength,
                    }) => max != null && max > 0
                    ? Text(l10n.counter(pdfTextLength(_text.text), max))
                    : null,
                inputFormatters: [
                  TextInputFormatter.withFunction((oldValue, newValue) {
                    if (_busy) {
                      return oldValue;
                    }
                    if (max == null ||
                        _isComposing(newValue) ||
                        pdfTextLength(newValue.text) <= max) {
                      return newValue;
                    }
                    final text = truncatePdfText(newValue.text, max);
                    final selection = newValue.selection;
                    return TextEditingValue(
                      text: text,
                      selection: selection.copyWith(
                        baseOffset: selection.baseOffset.clamp(0, text.length),
                        extentOffset: selection.extentOffset.clamp(
                          0,
                          text.length,
                        ),
                      ),
                    );
                  }),
                ],
                decoration: InputDecoration(
                  labelText: field.kind == 'combo'
                      ? l10n.freeTextInput
                      : l10n.input,
                  errorText: _textError,
                ),
                onEditingComplete: () {
                  if (!_busy) {
                    _move(null);
                  }
                },
              ),
            if (field.kind == 'checkbox' || field.kind == 'radio')
              TextButton(
                onPressed: _busy ? null : () => _tap(target),
                child: Text(
                  field.kind == 'radio'
                      ? _valueLabel(target, field)
                      : field.checked == true
                      ? l10n.uncheck
                      : l10n.check,
                ),
              ),
            if (field.kind == 'combo' || field.kind == 'list')
              for (final option in field.options)
                if (field.multiSelect)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(option.displayName),
                    value: _selection.contains(option.exportValue),
                    onChanged: _busy
                        ? null
                        : (checked) => _choose(field, option, checked!),
                  )
                else
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(option.displayName),
                    selected: field.selected.contains(option.exportValue),
                    trailing: field.selected.contains(option.exportValue)
                        ? const Icon(Icons.check)
                        : null,
                    onTap: _busy ? null : () => _choose(field, option, true),
                  ),
          ],
        ),
      ),
    );
  }

  void _choose(FormFieldDto field, FormOptionDto option, bool checked) {
    if (field.multiSelect) {
      setState(() {
        if (checked) {
          _selection.add(option.exportValue);
        } else {
          _selection.remove(option.exportValue);
        }
      });
      widget.autosave?.changed();
      return;
    }
    if (_hasTextInput && _isComposing(_text.value)) {
      setState(() {
        _textError = l10n.finishTextComposition;
      });
      return;
    }
    unawaited(
      _run(
        () => _update(
          () => widget.store.setChoice(
            field.name,
            checked ? [option.exportValue] : [],
          ),
        ),
        l10n.applyFormSelectionFailed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<T>(
    canPop: !_busy && !_dirty && !_pending,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) {
        unawaited(_discard());
      }
    },
    child: Scaffold(
      appBar: AppBar(
        toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
            ? 96
            : null,
        titleTextStyle: Theme.of(context).textTheme.titleMedium,
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (widget.canOverwrite)
            IconButton(
              tooltip: l10n.overwriteSave,
              onPressed: _busy ? null : () => _save(asCopy: false),
              icon: const Icon(Icons.save_outlined),
            ),
          IconButton(
            tooltip: l10n.saveUnderNewName,
            onPressed: _busy ? null : () => _save(asCopy: true),
            icon: const Icon(Icons.save_as_outlined),
          ),
        ],
      ),
      body: Focus(
        autofocus: true,
        focusNode: _formFocus,
        onKeyEvent: _handleKey,
        child: SafeArea(
          child: Column(
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (!_hasTextInput ||
                  MediaQuery.viewInsetsOf(context).bottom == 0)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: l10n.previousPage,
                      onPressed: _busy || _page == 0
                          ? null
                          : () => _move(null, page: _page - 1),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text(l10n.counter(_page + 1, widget.pages.length)),
                    IconButton(
                      tooltip: l10n.nextPage,
                      onPressed: _busy || _page + 1 == widget.pages.length
                          ? null
                          : () => _move(null, page: _page + 1),
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) => Column(
                    children: [
                      Expanded(child: _canvas()),
                      if (_field case final field?)
                        _inputSheet(
                          field,
                          math.min(
                            constraints.maxHeight * 0.8,
                            math.max(128, constraints.maxHeight * 0.55),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// PDF の MaxLen と同じ数え方（Unicode スカラー値）での文字数。F1 のコアと一致させる。
@visibleForTesting
int pdfTextLength(String text) => text.runes.length;

/// [max] スカラー値を超えないよう、書記素の途中で切らずに切り詰める。
@visibleForTesting
String truncatePdfText(String text, int max) {
  final buffer = StringBuffer();
  var count = 0;
  for (final grapheme in text.characters) {
    final length = grapheme.runes.length;
    if (count + length > max) {
      break;
    }
    buffer.write(grapheme);
    count += length;
  }
  return buffer.toString();
}
