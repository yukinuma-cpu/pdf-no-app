import 'documents/document_opener.dart';
import 'history/history_repository.dart';
import 'home/settings_store.dart';
import 'platform/file_access.dart';

class AppServices {
  AppServices({
    required this.history,
    required this.fileAccess,
    required this.settings,
    DateTime Function()? clock,
    DocumentOpener? opener,
  }) : clock = clock ?? DateTime.now,
       opener = opener ?? DocumentOpener(fileAccess);

  final HistoryRepository history;
  final FileAccessApi fileAccess;
  final SettingsStore settings;
  final DateTime Function() clock;
  final DocumentOpener opener;
}
