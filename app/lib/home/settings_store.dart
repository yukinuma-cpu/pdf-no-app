import 'dart:convert';
import 'dart:io';

import '../annotations/pen_presets.dart';
import 'home_layout.dart';
import 'reader_toolbar_layout.dart';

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

class PurchaseSettings {
  PurchaseSettings({
    this.adRemovalPurchased = false,
    Set<String> processedTransactionIds = const {},
  }) : processedTransactionIds = Set.unmodifiable(processedTransactionIds);

  final bool adRemovalPurchased;
  final Set<String> processedTransactionIds;

  PurchaseSettings copyWith({
    bool? adRemovalPurchased,
    Set<String>? processedTransactionIds,
  }) => PurchaseSettings(
    adRemovalPurchased: adRemovalPurchased ?? this.adRemovalPurchased,
    processedTransactionIds:
        processedTransactionIds ?? this.processedTransactionIds,
  );
}

abstract interface class SettingsStore {
  Future<PenPresets> loadPenPresets();
  Future<void> savePenPresets(PenPresets presets);
  Future<HomeLayout> loadHomeLayout();
  Future<void> saveHomeLayout(HomeLayout layout);
  Future<ReaderToolbarLayout> loadReaderToolbarLayout();
  Future<void> saveReaderToolbarLayout(ReaderToolbarLayout layout);
  Future<DisplaySettings> loadDisplaySettings();
  Future<void> saveDisplaySettings(DisplaySettings settings);
  Future<BindingDirection?> loadDocumentBindingDirection(String documentKey);
  Future<void> saveDocumentBindingDirection(
    String documentKey,
    BindingDirection direction,
  );
  Future<bool> loadAutoRestoreWorkspace();
  Future<void> saveAutoRestoreWorkspace(bool enabled);
  Future<bool> loadFormScriptNoticeSeen();
  Future<void> saveFormScriptNoticeSeen();
  Future<PurchaseSettings> loadPurchaseSettings();
  Future<void> savePurchaseSettings(PurchaseSettings settings);
}

class JsonSettingsStore implements SettingsStore {
  JsonSettingsStore(this.file);

  final File file;
  File get _displayFile => File('${file.path}.display.json');
  File get _readerToolbarFile => File('${file.path}.toolbar.json');
  File get _startupFile => File('${file.path}.startup.json');
  File get _formNoticeFile => File('${file.path}.form-notice.json');
  File get _penPresetsFile => File('${file.path}.pen-presets.json');
  Future<void> _penPresetsWrite = Future.value();
  File get _purchaseSettingsFile => File('${file.path}.purchases.json');
  Future<void> _purchaseSettingsWrite = Future.value();

  @override
  Future<PurchaseSettings> loadPurchaseSettings() async {
    await _purchaseSettingsWrite;
    try {
      final data = jsonDecode(await _purchaseSettingsFile.readAsString());
      if (data is! Map ||
          data['adRemovalPurchased'] is! bool ||
          data['processedTransactionIds'] is! List) {
        throw const FormatException('Invalid purchase settings');
      }
      final ids = data['processedTransactionIds'];
      if (ids.any((id) => id is! String)) {
        throw const FormatException('Invalid purchase transaction IDs');
      }
      return PurchaseSettings(
        adRemovalPurchased: data['adRemovalPurchased'] as bool,
        processedTransactionIds: ids.cast<String>().toSet(),
      );
    } on FileSystemException {
      if (await _purchaseSettingsFile.exists()) rethrow;
      return PurchaseSettings();
    }
  }

  @override
  Future<void> savePurchaseSettings(PurchaseSettings settings) {
    final write = _purchaseSettingsWrite.then(
      (_) => _write(_purchaseSettingsFile, {
        'adRemovalPurchased': settings.adRemovalPurchased,
        'processedTransactionIds': settings.processedTransactionIds.toList()
          ..sort(),
      }),
    );
    _purchaseSettingsWrite = write.catchError((Object _) {});
    return write;
  }

  @override
  Future<PenPresets> loadPenPresets() async {
    await _penPresetsWrite;
    try {
      return PenPresets.fromJson(
        jsonDecode(await _penPresetsFile.readAsString()),
      );
    } on FileSystemException {
      if (await _penPresetsFile.exists()) {
        rethrow;
      }
      return PenPresets.defaults();
    } on FormatException {
      return PenPresets.defaults();
    }
  }

  @override
  Future<void> savePenPresets(PenPresets presets) {
    final write = _penPresetsWrite.then(
      (_) => _write(_penPresetsFile, presets.toJson()),
    );
    _penPresetsWrite = write.catchError((Object _) {});
    return write;
  }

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

  File get _directionsFile => File('${file.path}.directions.json');
  Future<void> _directionWrite = Future.value();

  Future<Map<String, Object?>> _readDirections() async {
    try {
      final data = jsonDecode(await _directionsFile.readAsString());
      if (data is Map<String, dynamic>) {
        return data;
      }
    } on FileSystemException {
      if (await _directionsFile.exists()) {
        rethrow;
      }
    } on FormatException {
      return {};
    }
    return {};
  }

  @override
  Future<BindingDirection?> loadDocumentBindingDirection(
    String documentKey,
  ) async {
    await _directionWrite;
    final name = (await _readDirections())[documentKey];
    return BindingDirection.values
        .where((value) => value.name == name)
        .firstOrNull;
  }

  @override
  Future<void> saveDocumentBindingDirection(
    String documentKey,
    BindingDirection direction,
  ) {
    final write = _directionWrite.then((_) async {
      final directions = await _readDirections();
      directions[documentKey] = direction.name;
      await _write(_directionsFile, directions);
    });
    _directionWrite = write.catchError((Object _) {});
    return write;
  }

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
      if (data is List) return HomeLayout.fromJson(data, legacy: true);
      if (data case {'items': final List items}) {
        return HomeLayout.fromJson(items);
      }
      return HomeLayout.defaults;
    } on FormatException {
      return HomeLayout.defaults;
    }
  }

  @override
  Future<void> saveHomeLayout(HomeLayout layout) =>
      _write(file, {'items': layout.toJson()});

  @override
  Future<ReaderToolbarLayout> loadReaderToolbarLayout() async {
    try {
      return ReaderToolbarLayout.fromJson(
        jsonDecode(await _readerToolbarFile.readAsString()),
      );
    } on FileSystemException {
      return ReaderToolbarLayout.defaults;
    } on FormatException {
      return ReaderToolbarLayout.defaults;
    }
  }

  @override
  Future<void> saveReaderToolbarLayout(ReaderToolbarLayout layout) =>
      _write(_readerToolbarFile, layout.toJson());

  Future<void> _write(File destination, Object data) async {
    final temporary = File('${destination.path}.tmp');
    await temporary.writeAsString(jsonEncode(data), flush: true);
    await temporary.rename(destination.path);
  }
}

class InMemorySettingsStore implements SettingsStore {
  InMemorySettingsStore([this.layout = HomeLayout.defaults]);

  HomeLayout layout;
  ReaderToolbarLayout readerToolbar = ReaderToolbarLayout.defaults;
  DisplaySettings display = const DisplaySettings();
  PenPresets _penPresets = PenPresets.defaults();
  PurchaseSettings purchaseSettings = PurchaseSettings();

  @override
  Future<PurchaseSettings> loadPurchaseSettings() async => purchaseSettings;

  @override
  Future<void> savePurchaseSettings(PurchaseSettings settings) async {
    purchaseSettings = settings;
  }

  @override
  Future<PenPresets> loadPenPresets() async => _penPresets;

  @override
  Future<void> savePenPresets(PenPresets presets) async {
    _penPresets = presets;
  }

  bool _autoRestoreWorkspace = false;
  bool _formScriptNoticeSeen = false;

  @override
  Future<bool> loadFormScriptNoticeSeen() async => _formScriptNoticeSeen;

  @override
  Future<void> saveFormScriptNoticeSeen() async {
    _formScriptNoticeSeen = true;
  }

  final _directions = <String, BindingDirection>{};

  @override
  Future<BindingDirection?> loadDocumentBindingDirection(
    String documentKey,
  ) async => _directions[documentKey];

  @override
  Future<void> saveDocumentBindingDirection(
    String documentKey,
    BindingDirection direction,
  ) async {
    _directions[documentKey] = direction;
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

  @override
  Future<ReaderToolbarLayout> loadReaderToolbarLayout() async => readerToolbar;

  @override
  Future<void> saveReaderToolbarLayout(ReaderToolbarLayout layout) async {
    readerToolbar = layout;
  }
}
