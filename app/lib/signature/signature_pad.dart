import '../l10n/app_localizations.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:material_ui/material_ui.dart';

import '../editor/unsaved_edit_dialog.dart';
import 'signature.dart';
import 'signature_store.dart';

Future<HandwrittenSignature?> chooseSignature(
  BuildContext context,
  SignatureStore store,
  SignatureLibrary library,
) => Navigator.of(context).push<HandwrittenSignature>(
  MaterialPageRoute(
    builder: (_) => _SignaturePicker(store: store, library: library),
  ),
);

class _SignaturePicker extends StatefulWidget {
  const _SignaturePicker({required this.store, required this.library});

  final SignatureStore store;
  final SignatureLibrary library;

  @override
  State<_SignaturePicker> createState() => _SignaturePickerState();
}

class _SignaturePickerState extends State<_SignaturePicker> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  late List<HandwrittenSignature> _entries = widget.library.entries;
  bool _busy = false;
  bool _openedPad = false;

  @override
  void initState() {
    super.initState();
    if (_entries.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_openedPad) _create();
      });
    }
  }

  Future<void> _change(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Exception {
      if (mounted) _showError();
    } on StateError {
      if (mounted) _showError();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError() => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(l10n.modifySavedSignatureFailed)));

  Future<void> _create() => _change(() async {
    _openedPad = true;
    final signature = await Navigator.of(context).push<HandwrittenSignature>(
      MaterialPageRoute(builder: (_) => const SignaturePad()),
    );
    if (signature == null || !mounted) return;
    await widget.store.add(signature);
    if (mounted) Navigator.pop(context, signature);
  });

  Future<void> _delete(HandwrittenSignature signature) => _change(() async {
    await widget.store.delete(signature);
    final updated = await widget.store.load();
    if (!mounted) return;
    if (updated.loadFailed) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.savedSignatureLoadFailed)));
    }
    setState(() => _entries = updated.entries);
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(l10n.chooseSignature)),
    body: SafeArea(
      child: ListView(
        children: [
          for (final (index, signature) in _entries.indexed)
            ListTile(
              title: Text(
                l10n.savedSignatureLabel(
                  index + 1,
                  signature.color.label(l10n),
                ),
              ),
              subtitle: SignaturePreview(signature: signature, height: 56),
              onTap: _busy ? null : () => Navigator.pop(context, signature),
              trailing: IconButton(
                tooltip: l10n.deleteSignature,
                onPressed: _busy ? null : () => _delete(signature),
                icon: const Icon(Icons.delete_outline),
              ),
            ),
          ListTile(
            leading: const Icon(Icons.add),
            title: Text(l10n.createNewSignature),
            subtitle: _entries.length >= SignatureStore.maxEntries
                ? Text(l10n.signatureLimitReached)
                : null,
            onTap: _busy || _entries.length >= SignatureStore.maxEntries
                ? null
                : _create,
          ),
        ],
      ),
    ),
  );
}

class SignaturePad extends StatefulWidget {
  const SignaturePad({super.key});

  @override
  State<SignaturePad> createState() => _SignaturePadState();
}

class _SignaturePadState extends State<SignaturePad> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  final _strokes = <List<SignaturePoint>>[];
  final _redo = <List<SignaturePoint>>[];
  final _repaint = ValueNotifier(0);
  SignatureColor _color = SignatureColor.black;
  Size? _referenceSize;
  int? _pointer;
  int _count = 0;
  bool _confirmingExit = false;

  Future<void> _confirmExit() async {
    if (_confirmingExit || _strokes.isEmpty) return;
    _confirmingExit = true;
    try {
      final action = await askUnsavedEditAction(
        context,
        title: l10n.discardSignatureConfirm,
        canSave: false,
      );
      if (mounted && action == UnsavedEditAction.discard) {
        Navigator.pop(context);
      }
    } finally {
      _confirmingExit = false;
    }
  }

  @override
  void dispose() {
    _repaint.dispose();
    super.dispose();
  }

  void _record(PointerEvent event, Size display) {
    final stroke = _strokes.last;
    if (stroke.length >= HandwrittenSignature.maxStrokePoints ||
        _count >= HandwrittenSignature.maxPoints) {
      return;
    }
    final reference = _referenceSize!;
    final x =
        (event.localPosition.dx / display.width).clamp(0.0, 1.0).toDouble() *
        reference.width;
    final y =
        (event.localPosition.dy / display.height).clamp(0.0, 1.0).toDouble() *
        reference.height;
    final range = event.pressureMax - event.pressureMin;
    final pressure =
        (event.kind == PointerDeviceKind.stylus ||
                event.kind == PointerDeviceKind.invertedStylus) &&
            range > 0 &&
            event.pressure.isFinite
        ? ((event.pressure - event.pressureMin) / range)
              .clamp(0.0, 1.0)
              .toDouble()
        : 0.5;
    if (stroke.isNotEmpty && stroke.last.x == x && stroke.last.y == y) return;
    stroke.add(SignaturePoint(x, y, pressure));
    _count++;
    _repaint.value++;
  }

  void _start(PointerDownEvent event, Size size) {
    if (_pointer != null ||
        (event.buttons & kPrimaryButton) == 0 ||
        _count >= HandwrittenSignature.maxPoints ||
        size.isEmpty) {
      return;
    }
    _referenceSize ??= size;
    setState(() {
      _pointer = event.pointer;
      _redo.clear();
      _strokes.add([]);
      _record(event, size);
    });
  }

  void _end(int pointer, {bool cancel = false}) {
    if (_pointer != pointer) return;
    setState(() {
      _pointer = null;
      if (cancel) _count -= _strokes.removeLast().length;
    });
  }

  void _undo() => setState(() {
    final stroke = _strokes.removeLast();
    _redo.add(stroke);
    _count -= stroke.length;
  });

  void _restore() => setState(() {
    final stroke = _redo.removeLast();
    _strokes.add(stroke);
    _count += stroke.length;
  });

  void _clear() => setState(() {
    _strokes.clear();
    _redo.clear();
    _referenceSize = null;
    _count = 0;
  });

  Future<void> _preview() async {
    final signature = HandwrittenSignature.fromPad(
      _color,
      _referenceSize!,
      _strokes,
    );
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.signaturePreview),
        content: SizedBox(
          width: 300,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SignaturePreview(signature: signature, height: 120),
              const SizedBox(height: 8),
              Text(
                l10n.signatureWidthHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.redrawSignature),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.saveSignature),
          ),
        ],
      ),
    );
    if (accepted == true && mounted) Navigator.pop(context, signature);
  }

  @override
  Widget build(BuildContext context) {
    final idle = _pointer == null;
    final scaffold = Scaffold(
      appBar: AppBar(title: Text(l10n.createSignature)),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Text(l10n.signatureDrawHint),
              const SizedBox(height: 8),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final size = constraints.biggest;
                    return Listener(
                      key: const ValueKey('signature-pad'),
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (event) => _start(event, size),
                      onPointerMove: (event) {
                        if (event.pointer == _pointer && !size.isEmpty) {
                          _record(event, size);
                        }
                      },
                      onPointerUp: (event) => _end(event.pointer),
                      onPointerCancel: (event) =>
                          _end(event.pointer, cancel: true),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          border: Border.all(color: Colors.grey),
                        ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              child: CustomPaint(
                                painter: _PadPainter(
                                  idle
                                      ? _strokes.toList()
                                      : _strokes
                                            .take(_strokes.length - 1)
                                            .toList(),
                                  _color.color,
                                  _referenceSize,
                                ),
                              ),
                            ),
                            if (!idle)
                              CustomPaint(
                                painter: _PadPainter(
                                  [_strokes.last],
                                  _color.color,
                                  _referenceSize,
                                  repaint: _repaint,
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DropdownButton<SignatureColor>(
                    value: _color,
                    items: [
                      for (final color in SignatureColor.values)
                        DropdownMenuItem(
                          value: color,
                          child: Text(color.label(l10n)),
                        ),
                    ],
                    onChanged: idle
                        ? (color) => setState(() => _color = color!)
                        : null,
                  ),
                  IconButton(
                    tooltip: l10n.undoStroke,
                    onPressed: idle && _strokes.isNotEmpty ? _undo : null,
                    icon: const Icon(Icons.undo),
                  ),
                  IconButton(
                    tooltip: l10n.redoStroke,
                    onPressed: idle && _redo.isNotEmpty ? _restore : null,
                    icon: const Icon(Icons.redo),
                  ),
                  IconButton(
                    tooltip: l10n.clearSignature,
                    onPressed: idle && _strokes.isNotEmpty ? _clear : null,
                    icon: const Icon(Icons.delete_outline),
                  ),
                  FilledButton(
                    onPressed: idle && _strokes.isNotEmpty ? _preview : null,
                    child: Text(l10n.preview),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    return PopScope<HandwrittenSignature>(
      canPop: _strokes.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_confirmExit());
      },
      child: scaffold,
    );
  }
}

class _PadPainter extends CustomPainter {
  _PadPainter(this.strokes, this.color, this.referenceSize, {super.repaint});

  final List<List<SignaturePoint>> strokes;
  final Color color;
  final Size? referenceSize;

  @override
  void paint(Canvas canvas, Size size) {
    final reference = referenceSize;
    if (reference == null) return;
    canvas.clipRect(Offset.zero & size);
    paintSignatureStrokes(
      canvas,
      strokes,
      color,
      3,
      (point) => Offset(
        point.x * size.width / reference.width,
        point.y * size.height / reference.height,
      ),
      pressure: true,
    );
  }

  @override
  bool shouldRepaint(_PadPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.referenceSize != referenceSize ||
      oldDelegate.strokes.length != strokes.length ||
      oldDelegate.strokes.indexed.any((entry) => entry.$2 != strokes[entry.$1]);
}

class SignaturePreview extends StatelessWidget {
  const SignaturePreview({
    super.key,
    required this.signature,
    required this.height,
  });

  final HandwrittenSignature signature;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: ColoredBox(
      color: Colors.white,
      child: CustomPaint(
        painter: _PreviewPainter(signature),
        child: const SizedBox.expand(),
      ),
    ),
  );
}

class _PreviewPainter extends CustomPainter {
  const _PreviewPainter(this.signature);

  final HandwrittenSignature signature;

  @override
  void paint(Canvas canvas, Size size) {
    final height =
        math.min(size.height, size.width / signature.aspectRatio) * 0.9;
    final rect = Alignment.center.inscribe(
      Size(height * signature.aspectRatio, height),
      Offset.zero & size,
    );
    paintSignature(canvas, rect, signature, width: 2, pressure: true);
  }

  @override
  bool shouldRepaint(_PreviewPainter oldDelegate) =>
      oldDelegate.signature != signature;
}
