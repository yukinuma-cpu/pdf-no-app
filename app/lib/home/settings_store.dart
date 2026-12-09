import 'dart:convert';
import 'dart:io';

import 'home_layout.dart';

enum AppTheme { system, light, dark }

class DisplaySettings {
  const DisplaySettings({
    this.theme = AppTheme.system,
    this.invertPages = false,
  });

  final AppTheme theme;
  final bool invertPages;

  DisplaySettings copyWith({AppTheme? theme, bool? invertPages}) =>
      DisplaySettings(
        theme: theme ?? this.theme,
        invertPages: invertPages ?? this.invertPages,
      );
}

abstract interface class SettingsStore {
  Future<HomeLayout> loadHomeLayout();
  Future<void> saveHomeLayout(HomeLayout layout);
  Future<DisplaySettings> loadDisplaySettings();
  Future<void> saveDisplaySettings(DisplaySettings settings);
}

class JsonSettingsStore implements SettingsStore {
  JsonSettingsStore(this.file);

  final File file;
  File get _displayFile => File('${file.path}.display.json');

  @override
  Future<DisplaySettings> loadDisplaySettings() async {
    final display = _displayFile;
    if (!await display.exists()) return const DisplaySettings();
    try {
      final data = jsonDecode(await display.readAsString());
      if (data is Map) {
        return DisplaySettings(
          theme: AppTheme.values.firstWhere(
            (theme) => theme.name == data['theme'],
            orElse: () => AppTheme.system,
          ),
          invertPages: data['invertPages'] == true,
        );
      }
    } on FormatException {
      return const DisplaySettings();
    }
    return const DisplaySettings();
  }

  @override
  Future<void> saveDisplaySettings(DisplaySettings settings) => _write(
    _displayFile,
    {'theme': settings.theme.name, 'invertPages': settings.invertPages},
  );

  @override
  Future<HomeLayout> loadHomeLayout() async {
    if (!await file.exists()) return HomeLayout.defaults;
    try {
      final data = jsonDecode(await file.readAsString());
      return data is List ? HomeLayout.fromJson(data) : HomeLayout.defaults;
    } on FormatException {
      return HomeLayout.defaults;
    }
  }

  @override
  Future<void> saveHomeLayout(HomeLayout layout) =>
      _write(file, layout.toJson());

  Future<void> _write(File destination, Object data) async {
    final temporary = File('${destination.path}.tmp');
    await temporary.writeAsString(jsonEncode(data), flush: true);
    await temporary.rename(destination.path);
  }
}

class InMemorySettingsStore implements SettingsStore {
  InMemorySettingsStore([this.layout = HomeLayout.defaults]);

  HomeLayout layout;
  DisplaySettings display = const DisplaySettings();

  @override
  Future<DisplaySettings> loadDisplaySettings() async => display;

  @override
  Future<void> saveDisplaySettings(DisplaySettings settings) async {
    display = settings;
  }

  @override
  Future<HomeLayout> loadHomeLayout() async => layout;

  @override
  Future<void> saveHomeLayout(HomeLayout layout) async {
    this.layout = layout;
  }
}
