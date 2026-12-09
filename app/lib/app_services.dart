import 'documents/document_opener.dart';
import 'history/history_repository.dart';
import 'home/settings_store.dart';
import 'platform/file_access.dart';
import 'workspace/workspace_store.dart';

class AppServices {
  AppServices({
    required this.history,
    required this.fileAccess,
    required this.settings,
    this.workspaceStore,
    DateTime Function()? clock,
    DocumentOpener? opener,
  }) : clock = clock ?? DateTime.now,
       opener = opener ?? DocumentOpener(fileAccess);

  final HistoryRepository history;
  final FileAccessApi fileAccess;
  final SettingsStore settings;
  final JsonWorkspaceStore? workspaceStore;
  final DateTime Function() clock;
  final DocumentOpener opener;
}
