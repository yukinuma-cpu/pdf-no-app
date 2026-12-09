import 'dart:convert';
import 'dart:io';

import 'home_layout.dart';

abstract interface class SettingsStore {
  Future<HomeLayout> loadHomeLayout();
  Future<void> saveHomeLayout(HomeLayout layout);
}

class JsonSettingsStore implements SettingsStore {
  JsonSettingsStore(this.file);

  final File file;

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
  Future<void> saveHomeLayout(HomeLayout layout) async {
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(layout.toJson()), flush: true);
    await temporary.rename(file.path);
  }
}

class InMemorySettingsStore implements SettingsStore {
  InMemorySettingsStore([this.layout = HomeLayout.defaults]);

  HomeLayout layout;

  @override
  Future<HomeLayout> loadHomeLayout() async => layout;

  @override
  Future<void> saveHomeLayout(HomeLayout layout) async {
    this.layout = layout;
  }
}
