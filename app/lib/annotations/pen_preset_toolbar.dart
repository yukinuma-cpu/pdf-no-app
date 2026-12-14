import '../l10n/app_localizations.dart';

import 'package:material_ui/material_ui.dart';

import 'pen_presets.dart';

class PenPresetToolbar extends StatefulWidget {
  const PenPresetToolbar({
    super.key,
    required this.tool,
    required this.presets,
    required this.enabled,
    required this.onChange,
  });

  final PresetTool tool;
  final PenPresetList presets;
  final bool enabled;
  final ValueChanged<PenPresetList> onChange;

  @override
  State<PenPresetToolbar> createState() => _PenPresetToolbarState();
}

class _PenPresetToolbarState extends State<PenPresetToolbar> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  final _selectedKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _revealSelection();
  }

  @override
  void didUpdateWidget(PenPresetToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.presets != oldWidget.presets) {
      _revealSelection();
    }
  }

  void _revealSelection() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final selected = _selectedKey.currentContext;
      if (selected != null) {
        Scrollable.ensureVisible(selected);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final presets = widget.presets;
    final tool = widget.tool;
    final enabled = widget.enabled;
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            key: ValueKey(tool),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (index, preset) in presets.items.indexed)
                  IconButton(
                    key: index == presets.selected ? _selectedKey : null,
                    tooltip: preset.label(l10n, tool),
                    isSelected: index == presets.selected,
                    onPressed: enabled
                        ? () {
                            if (index != presets.selected) {
                              widget.onChange(presets.select(index));
                            }
                          }
                        : null,
                    icon: _PresetSwatch(preset),
                    selectedIcon: _PresetSwatch(preset, selected: true),
                  ),
              ],
            ),
          ),
        ),
        IconButton(
          tooltip: l10n.managePresets,
          onPressed: enabled ? _manage : null,
          icon: const Icon(Icons.tune),
        ),
      ],
    );
  }

  Future<void> _manage() async {
    final tool = widget.tool;
    final presets = widget.presets;
    final result = await showDialog<PenPresetList>(
      context: context,
      builder: (_) => _ManagePresets(tool: tool, initial: presets),
    );
    if (mounted && widget.tool == tool && result != null && result != presets) {
      widget.onChange(result);
    }
  }
}

class _PresetSwatch extends StatelessWidget {
  const _PresetSwatch(this.preset, {this.selected = false});

  final PenPreset preset;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = Color(preset.color.argb).withValues(alpha: preset.opacity);
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? colors.primary : colors.outline,
          width: selected ? 2 : 1,
        ),
      ),
      child: Container(
        width: 16,
        height: preset.width + 3.0,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
    );
  }
}

class _ManagePresets extends StatefulWidget {
  const _ManagePresets({required this.tool, required this.initial});

  final PresetTool tool;
  final PenPresetList initial;

  @override
  State<_ManagePresets> createState() => _ManagePresetsState();
}

class _ManagePresetsState extends State<_ManagePresets> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  late var _presets = widget.initial;

  Future<void> _add() async {
    final preset = await showDialog<PenPreset>(
      context: context,
      builder: (_) =>
          _NewPreset(tool: widget.tool, initial: _presets.active(widget.tool)),
    );
    if (mounted && preset != null) {
      setState(() => _presets = _presets.add(preset));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    scrollable: true,
    title: Text(l10n.penPresetsTitle(widget.tool.label(l10n))),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, preset) in _presets.items.indexed)
          Row(
            children: [
              Expanded(child: Text(preset.label(l10n, widget.tool))),
              IconButton(
                tooltip: l10n.movePresetUp(index + 1),
                onPressed: index > 0
                    ? () => setState(
                        () => _presets = _presets.move(index, index - 1),
                      )
                    : null,
                icon: const Icon(Icons.arrow_upward),
              ),
              IconButton(
                tooltip: l10n.movePresetDown(index + 1),
                onPressed: index + 1 < _presets.items.length
                    ? () => setState(
                        () => _presets = _presets.move(index, index + 1),
                      )
                    : null,
                icon: const Icon(Icons.arrow_downward),
              ),
              IconButton(
                tooltip: l10n.deletePreset(index + 1),
                onPressed: () =>
                    setState(() => _presets = _presets.remove(index)),
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
        TextButton.icon(
          onPressed: _presets.items.length < PenPresetList.limit ? _add : null,
          icon: const Icon(Icons.add),
          label: Text(l10n.addPreset),
        ),
        Text(l10n.counter(_presets.items.length, PenPresetList.limit)),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(l10n.cancel),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _presets),
        child: Text(l10n.save),
      ),
    ],
  );
}

class _NewPreset extends StatefulWidget {
  const _NewPreset({required this.tool, required this.initial});

  final PresetTool tool;
  final PenPreset initial;

  @override
  State<_NewPreset> createState() => _NewPresetState();
}

class _NewPresetState extends State<_NewPreset> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  late var _color = widget.initial.color;
  late var _width = widget.initial.width;
  late var _opacity = widget.initial.opacityPercent;

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
    scrollable: true,
    title: Text(l10n.addPreset),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DropdownButtonFormField<PenColor>(
          initialValue: _color,
          isExpanded: true,
          decoration: InputDecoration(labelText: l10n.color),
          items: [
            for (final color in PenColor.values)
              DropdownMenuItem(value: color, child: Text(color.label(l10n))),
          ],
          onChanged: (value) => setState(() => _color = value ?? _color),
        ),
        DropdownButtonFormField<int>(
          initialValue: _width,
          isExpanded: true,
          decoration: InputDecoration(labelText: widget.tool.widthLabel(l10n)),
          items: [
            for (final width in widget.tool.widths)
              DropdownMenuItem(
                value: width,
                child: Text(l10n.pointsValue(width)),
              ),
          ],
          onChanged: (value) => setState(() => _width = value ?? _width),
        ),
        DropdownButtonFormField<int>(
          initialValue: _opacity,
          isExpanded: true,
          decoration: InputDecoration(labelText: l10n.opacity),
          items: [
            for (var opacity = 10; opacity <= 100; opacity += 10)
              DropdownMenuItem(
                value: opacity,
                child: Text(l10n.percentValue(opacity)),
              ),
          ],
          onChanged: (value) => setState(() => _opacity = value ?? _opacity),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(l10n.cancel),
      ),
      FilledButton(
        onPressed: () =>
            Navigator.pop(context, PenPreset(_color, _width, _opacity)),
        child: Text(l10n.add),
      ),
    ],
  );
}
