import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'ads/ads_controller.dart';
import 'ads/google_mobile_ads_gateway.dart';
import 'app_services.dart';
import 'bookmarks/bookmark_repository.dart';
import 'bookmarks/rust_bookmark_repository.dart';
import 'editor/edit_autosave.dart';
import 'history/history_repository.dart';
import 'history/in_memory_history_repository.dart';
import 'home/settings_store.dart';
import 'legal/licenses.dart';
import 'library/library_store.dart';
import 'platform/file_access.dart';
import 'purchase/purchase_controller.dart';
import 'purchase/purchase_gateway.dart';
import 'src/rust/frb_generated.dart';
import 'ui/app.dart';
import 'workspace/workspace_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  registerAppLicenses();
  final support = await getApplicationSupportDirectory();
  final documents = await getApplicationDocumentsDirectory();
  await support.create(recursive: true);
  // 履歴 DB が開けない（破損・容量不足など）場合でも閲覧は続けられるよう、
  // その起動中だけメモリ上の履歴に切り替える（DB ファイルは消さない）。
  HistoryRepository history = const RustHistoryRepository();
  BookmarkRepository bookmarks = const RustBookmarkRepository();
  try {
    await history.open('${support.path}/history.sqlite3');
    await history.applyRetention(nowMs: DateTime.now().millisecondsSinceEpoch);
  } catch (error) {
    debugPrint('history database unavailable: $error');
    final fallback = InMemoryHistoryRepository();
    history = fallback;
    bookmarks = fallback.bookmarks;
  }
  final settings = JsonSettingsStore(File('${support.path}/home_layout.json'));
  final purchases = PurchaseController(
    gateway: StorePurchaseGateway(),
    settings: settings,
  );
  unawaited(purchases.initialize());
  final ads = AdsController(
    purchases: purchases,
    gateway: GoogleMobileAdsGateway(),
  );
  const fileAccess = FileAccess();
  EditDraftStore? editDrafts = EditDraftStore(support);
  if (Platform.isIOS) {
    try {
      await editDrafts.root.create(recursive: true);
      await Directory(editDrafts.workspace).create(recursive: true);
      await fileAccess.excludeFromBackup(editDrafts.root.path);
      await fileAccess.excludeFromBackup(editDrafts.workspace);
    } catch (_) {
      debugPrint('編集の自動保存領域をバックアップ対象外に設定できませんでした。');
      editDrafts = null;
    }
  }
  final services = AppServices(
    history: history,
    bookmarks: bookmarks,
    fileAccess: fileAccess,
    editDrafts: editDrafts,
    libraryStore: LibraryStore(
      IoLibraryFileSystem(Directory('${documents.path}/ライブラリ')),
    ),
    settings: settings,
    purchases: purchases,
    ads: ads,
    workspaceStore: JsonWorkspaceStore(File('${support.path}/workspace.json')),
  );
  runApp(PdfNoApp(services: services));
}
