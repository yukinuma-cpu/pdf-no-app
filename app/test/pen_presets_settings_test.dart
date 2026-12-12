import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/annotations/pen_presets.dart';
import 'package:pdf_no_app/home/settings_store.dart';

void main() {
  test(
    'JSON settings restore both preset lists and selected indices',
    () async {
      final directory = await Directory.systemTemp.createTemp('pen-presets-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/settings.json');
      final store = JsonSettingsStore(file);
      final defaults = await store.loadPenPresets();
      expect(defaults.ink.active(PresetTool.ink).color, PenColor.black);
      expect(defaults.highlight.active(PresetTool.highlight).opacity, .5);
      expect(
        defaults.underline.active(PresetTool.underline).color,
        PenColor.blue,
      );
      expect(defaults.underline.active(PresetTool.underline).opacity, 1);
      expect(
        defaults.strikeOut.active(PresetTool.strikeOut).color,
        PenColor.red,
      );
      expect(defaults.strikeOut.active(PresetTool.strikeOut).opacity, 1);
      expect(
        defaults.highlight.active(PresetTool.highlight).color,
        PenColor.yellow,
      );

      final ink = defaults.ink
          .add(const PenPreset(PenColor.pink, 8, 60))
          .move(3, 2)
          .remove(0);
      final highlight = defaults.highlight.select(1);
      final underline = defaults.underline.select(1);
      final strikeOut = defaults.strikeOut.select(2);
      await store.savePenPresets(
        defaults
            .update(PresetTool.ink, ink)
            .update(PresetTool.highlight, highlight)
            .update(PresetTool.underline, underline)
            .update(PresetTool.strikeOut, strikeOut),
      );

      final restored = await JsonSettingsStore(file).loadPenPresets();
      expect(restored.ink.toJson(), ink.toJson());
      expect(restored.highlight.toJson(), highlight.toJson());
      expect(restored.ink.active(PresetTool.ink).opacity, .6);
      expect(
        restored.highlight.active(PresetTool.highlight).color,
        PenColor.green,
      );
      expect(restored.underline.toJson(), underline.toJson());
      expect(restored.strikeOut.toJson(), strikeOut.toJson());
    },
  );

  test('reads legacy settings and ignores unknown preset keys', () async {
    final directory = await Directory.systemTemp.createTemp('legacy-presets-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/settings.json.pen-presets.json');
    await file.writeAsString(
      jsonEncode({
        'ink': {
          'items': [
            {'color': 'red', 'width': 4, 'opacity': 70},
          ],
          'selected': 0,
        },
        'highlight': {
          'items': [
            {'color': 'pink', 'width': 4, 'opacity': 60},
          ],
          'selected': 0,
        },
        'futureTool': {'items': [], 'selected': 0},
      }),
    );
    final legacy = await JsonSettingsStore(
      File('${directory.path}/settings.json'),
    ).loadPenPresets();
    expect(legacy.ink.active(PresetTool.ink).color, PenColor.red);
    expect(legacy.highlight.active(PresetTool.highlight).color, PenColor.pink);
    expect(legacy.highlight.active(PresetTool.highlight).opacity, .6);
    expect(legacy.underline.active(PresetTool.underline).color, PenColor.blue);
    expect(legacy.strikeOut.active(PresetTool.strikeOut).color, PenColor.red);
    expect(legacy.toJson().keys.toSet(), {
      'ink',
      'highlight',
      'underline',
      'strikeOut',
    });
  });
}
