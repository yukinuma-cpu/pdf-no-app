import '../l10n/app_localizations.dart';

enum PenColor {
  black(0xFF000000),
  red(0xFFFF0000),
  blue(0xFF0000FF),
  yellow(0xFFFFFF00),
  green(0xFF00C060),
  pink(0xFFFF69B4);

  const PenColor(this.argb);

  String label(AppLocalizations l10n) => switch (this) {
    black => l10n.black,
    red => l10n.red,
    blue => l10n.blue,
    yellow => l10n.yellow,
    green => l10n.green,
    pink => l10n.pink,
  };
  final int argb;
}

enum PresetTool {
  ink(
    [1, 2, 4, 6, 8, 12],
    [
      PenPreset(PenColor.black, 2, 100),
      PenPreset(PenColor.blue, 2, 100),
      PenPreset(PenColor.red, 4, 100),
    ],
  ),
  highlight(
    [0, 2, 4, 6, 8, 12],
    [
      PenPreset(PenColor.yellow, 0, 50),
      PenPreset(PenColor.green, 2, 50),
      PenPreset(PenColor.pink, 4, 50),
    ],
  ),
  underline(
    [1, 2, 3, 4],
    [
      PenPreset(PenColor.blue, 2, 100),
      PenPreset(PenColor.blue, 1, 100),
      PenPreset(PenColor.blue, 3, 100),
    ],
  ),
  strikeOut(
    [1, 2, 3, 4],
    [
      PenPreset(PenColor.red, 2, 100),
      PenPreset(PenColor.red, 1, 100),
      PenPreset(PenColor.red, 3, 100),
    ],
  );

  const PresetTool(this.widths, this.defaults);

  String label(AppLocalizations l10n) => switch (this) {
    ink => l10n.inkAnnotation,
    highlight => l10n.highlight,
    underline => l10n.underline,
    strikeOut => l10n.strikethrough,
  };
  final List<int> widths;
  final List<PenPreset> defaults;

  String widthLabel(AppLocalizations l10n) => switch (this) {
    ink => l10n.penWidth,
    highlight => l10n.highlightExtraWidth,
    underline || strikeOut => l10n.lineWidth,
  };
}

class PenPreset {
  const PenPreset(this.color, this.width, this.opacityPercent);

  final PenColor color;
  final int width;
  final int opacityPercent;

  double get opacity => opacityPercent / 100;

  String label(AppLocalizations l10n, PresetTool tool) =>
      l10n.penPresetDescription(
        color.label(l10n),
        tool.widthLabel(l10n),
        width,
        opacityPercent,
      );

  Map<String, Object> toJson() => {
    'color': color.name,
    'width': width,
    'opacity': opacityPercent,
  };

  static PenPreset? fromJson(Object? data, PresetTool tool) {
    if (data is! Map) {
      return null;
    }
    final color = PenColor.values
        .where((c) => c.name == data['color'])
        .firstOrNull;
    final width = data['width'];
    final opacity = data['opacity'];
    if (color == null ||
        width is! int ||
        !tool.widths.contains(width) ||
        opacity is! int ||
        opacity < 10 ||
        opacity > 100 ||
        opacity % 10 != 0) {
      return null;
    }
    return PenPreset(color, width, opacity);
  }
}

class PenPresetList {
  const PenPresetList._(this.items, this.selected);

  factory PenPresetList.defaults(PresetTool tool) =>
      PenPresetList._(tool.defaults, 0);

  static const limit = 10;

  final List<PenPreset> items;
  final int selected;

  PenPreset active(PresetTool tool) =>
      items.isEmpty ? tool.defaults.first : items[selected];

  PenPresetList select(int index) => PenPresetList._(items, index);

  PenPresetList add(PenPreset preset) => items.length < limit
      ? PenPresetList._(List.unmodifiable([...items, preset]), items.length)
      : this;

  PenPresetList remove(int index) {
    final next = [...items]..removeAt(index);
    final selection = index < selected ? selected - 1 : selected;
    return PenPresetList._(
      List.unmodifiable(next),
      next.isEmpty ? 0 : selection.clamp(0, next.length - 1),
    );
  }

  PenPresetList move(int from, int to) {
    assert((from - to).abs() == 1);
    final next = [...items];
    next.insert(to, next.removeAt(from));
    // Management moves entries one position at a time.
    final selection = selected == from
        ? to
        : (selected == to ? from : selected);
    return PenPresetList._(List.unmodifiable(next), selection);
  }

  Map<String, Object> toJson() => {
    'items': items.map((preset) => preset.toJson()).toList(),
    'selected': selected,
  };

  factory PenPresetList.fromJson(Object? data, PresetTool tool) {
    if (data is! Map || data['items'] is! List) {
      return PenPresetList.defaults(tool);
    }
    final items = data['items'] as List;
    final parsed = <PenPreset>[];
    var selected = 0;
    for (var i = 0; i < items.length && parsed.length < limit; i++) {
      final preset = PenPreset.fromJson(items[i], tool);
      if (preset != null) {
        if (i == data['selected']) {
          selected = parsed.length;
        }
        parsed.add(preset);
      }
    }
    return PenPresetList._(List.unmodifiable(parsed), selected);
  }
}

class PenPresets {
  PenPresets.defaults()
    : ink = PenPresetList.defaults(PresetTool.ink),
      highlight = PenPresetList.defaults(PresetTool.highlight),
      underline = PenPresetList.defaults(PresetTool.underline),
      strikeOut = PenPresetList.defaults(PresetTool.strikeOut);

  const PenPresets._(this.ink, this.highlight, this.underline, this.strikeOut);

  final PenPresetList ink;
  final PenPresetList highlight;
  final PenPresetList underline;
  final PenPresetList strikeOut;

  PenPresetList forTool(PresetTool tool) => switch (tool) {
    PresetTool.ink => ink,
    PresetTool.highlight => highlight,
    PresetTool.underline => underline,
    PresetTool.strikeOut => strikeOut,
  };

  PenPresets update(PresetTool tool, PenPresetList list) => switch (tool) {
    PresetTool.ink => PenPresets._(list, highlight, underline, strikeOut),
    PresetTool.highlight => PenPresets._(ink, list, underline, strikeOut),
    PresetTool.underline => PenPresets._(ink, highlight, list, strikeOut),
    PresetTool.strikeOut => PenPresets._(ink, highlight, underline, list),
  };

  Map<String, Object> toJson() => {
    'ink': ink.toJson(),
    'highlight': highlight.toJson(),
    'underline': underline.toJson(),
    'strikeOut': strikeOut.toJson(),
  };

  factory PenPresets.fromJson(Object? data) {
    if (data is! Map) {
      return PenPresets.defaults();
    }
    final defaults = PenPresets.defaults();
    return PenPresets._(
      PenPresetList.fromJson(data['ink'], PresetTool.ink),
      PenPresetList.fromJson(data['highlight'], PresetTool.highlight),
      data.containsKey('underline')
          ? PenPresetList.fromJson(data['underline'], PresetTool.underline)
          : defaults.underline,
      data.containsKey('strikeOut')
          ? PenPresetList.fromJson(data['strikeOut'], PresetTool.strikeOut)
          : defaults.strikeOut,
    );
  }
}
