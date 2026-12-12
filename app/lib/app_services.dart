import 'ads/ads_controller.dart';
import 'bookmarks/bookmark_repository.dart';
import 'bookmarks/rust_bookmark_repository.dart';
import 'documents/document_opener.dart';
import 'editor/edit_autosave.dart';
import 'history/history_repository.dart';
import 'history/in_memory_history_repository.dart';
import 'home/settings_store.dart';
import 'library/library_store.dart';
import 'platform/file_access.dart';
import 'purchase/purchase_controller.dart';
import 'platform/incoming_documents.dart';
import 'share/pdf_sharer.dart';
import 'workspace/workspace_store.dart';

class AppServices {
  AppServices({
    required this.history,
    required this.fileAccess,
    required this.settings,
    BookmarkRepository? bookmarks,
    this.libraryStore,
    this.workspaceStore,
    this.editDrafts,
    this.purchases,
    this.ads,
    this.incomingDocuments = const IncomingDocuments(),
    DateTime Function()? clock,
    DocumentOpener? opener,
    this.pdfSharer = const PrintingPdfSharer(),
  }) : bookmarks =
           bookmarks ??
           (history is InMemoryHistoryRepository
               ? history.bookmarks
               : const RustBookmarkRepository()),
       clock = clock ?? DateTime.now,
       opener = opener ?? DocumentOpener(fileAccess);

  final HistoryRepository history;
  final BookmarkRepository bookmarks;
  final FileAccessApi fileAccess;
  final SettingsStore settings;
  final LibraryStore? libraryStore;
  final JsonWorkspaceStore? workspaceStore;
  final EditDraftStore? editDrafts;
  final PurchaseController? purchases;
  final AdsController? ads;
  final IncomingDocumentsApi incomingDocuments;
  final DateTime Function() clock;
  final DocumentOpener opener;
  final PdfSharer pdfSharer;
}
