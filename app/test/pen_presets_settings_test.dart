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
      expect(
        defaults.highlight.active(PresetTool.highlight).color,
        PenColor.yellow,
      );

      final ink = defaults.ink
          .add(const PenPreset(PenColor.pink, 8, 60))
          .move(3, 2)
          .remove(0);
      final highlight = defaults.highlight.select(1);
      await store.savePenPresets(
        defaults
            .update(PresetTool.ink, ink)
            .update(PresetTool.highlight, highlight),
      );

      final restored = await JsonSettingsStore(file).loadPenPresets();
      expect(restored.ink.toJson(), ink.toJson());
      expect(restored.highlight.toJson(), highlight.toJson());
      expect(restored.ink.active(PresetTool.ink).opacity, .6);
      expect(
        restored.highlight.active(PresetTool.highlight).color,
        PenColor.green,
      );
    },
  );
}
