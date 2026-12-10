import 'dart:convert';
import 'dart:io';

import 'home_layout.dart';

enum AppTheme { system, light, dark }

enum PageLayoutMode { single, spread, spreadCover }

enum BindingDirection { leftToRight, rightToLeft }

class DisplaySettings {
  const DisplaySettings({
    this.theme = AppTheme.system,
    this.invertPages = false,
    this.pageLayout = PageLayoutMode.single,
    this.bindingDirection = BindingDirection.leftToRight,
  });

  final AppTheme theme;
  final bool invertPages;
  final PageLayoutMode pageLayout;
  final BindingDirection bindingDirection;

  DisplaySettings copyWith({
    AppTheme? theme,
    bool? invertPages,
    PageLayoutMode? pageLayout,
    BindingDirection? bindingDirection,
  }) => DisplaySettings(
    theme: theme ?? this.theme,
    invertPages: invertPages ?? this.invertPages,
    pageLayout: pageLayout ?? this.pageLayout,
    bindingDirection: bindingDirection ?? this.bindingDirection,
  );
}

abstract interface class SettingsStore {
  Future<HomeLayout> loadHomeLayout();
  Future<void> saveHomeLayout(HomeLayout layout);
  Future<DisplaySettings> loadDisplaySettings();
  Future<void> saveDisplaySettings(DisplaySettings settings);
  Future<bool> loadAutoRestoreWorkspace();
  Future<void> saveAutoRestoreWorkspace(bool enabled);
  Future<bool> loadFormScriptNoticeSeen();
  Future<void> saveFormScriptNoticeSeen();
}

class JsonSettingsStore implements SettingsStore {
  JsonSettingsStore(this.file);

  final File file;
  File get _displayFile => File('${file.path}.display.json');
  File get _startupFile => File('${file.path}.startup.json');
  File get _formNoticeFile => File('${file.path}.form-notice.json');

  @override
  Future<bool> loadFormScriptNoticeSeen() async {
    try {
      return jsonDecode(await _formNoticeFile.readAsString()) == true;
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  @override
  Future<void> saveFormScriptNoticeSeen() => _write(_formNoticeFile, true);

  @override
  Future<bool> loadAutoRestoreWorkspace() async {
    try {
      return jsonDecode(await _startupFile.readAsString()) == true;
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  @override
  Future<void> saveAutoRestoreWorkspace(bool enabled) =>
      _write(_startupFile, enabled);

  @override
  Future<DisplaySettings> loadDisplaySettings() async {
    final display = _displayFile;
    if (!await display.exists()) {
      return const DisplaySettings();
    }
    try {
      final data = jsonDecode(await display.readAsString());
      if (data is Map) {
        return DisplaySettings(
          theme: AppTheme.values.firstWhere(
            (theme) => theme.name == data['theme'],
            orElse: () => AppTheme.system,
          ),
          invertPages: data['invertPages'] == true,
          pageLayout: PageLayoutMode.values.firstWhere(
            (mode) => mode.name == data['pageLayout'],
            orElse: () => PageLayoutMode.single,
          ),
          bindingDirection: BindingDirection.values.firstWhere(
            (direction) => direction.name == data['bindingDirection'],
            orElse: () => BindingDirection.leftToRight,
          ),
        );
      }
    } on FormatException {
      return const DisplaySettings();
    }
    return const DisplaySettings();
  }

  @override
  Future<void> saveDisplaySettings(DisplaySettings settings) =>
      _write(_displayFile, {
        'theme': settings.theme.name,
        'invertPages': settings.invertPages,
        'pageLayout': settings.pageLayout.name,
        'bindingDirection': settings.bindingDirection.name,
      });

  @override
  Future<HomeLayout> loadHomeLayout() async {
    if (!await file.exists()) {
      return HomeLayout.defaults;
    }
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
  bool _autoRestoreWorkspace = false;
  bool _formScriptNoticeSeen = false;

  @override
  Future<bool> loadFormScriptNoticeSeen() async => _formScriptNoticeSeen;

  @override
  Future<void> saveFormScriptNoticeSeen() async {
    _formScriptNoticeSeen = true;
  }

  @override
  Future<bool> loadAutoRestoreWorkspace() async => _autoRestoreWorkspace;

  @override
  Future<void> saveAutoRestoreWorkspace(bool enabled) async {
    _autoRestoreWorkspace = enabled;
  }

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
