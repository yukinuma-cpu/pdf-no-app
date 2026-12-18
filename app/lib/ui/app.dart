import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show debugPrintGestureArenaDiagnostics;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ads/ad_gateway.dart';
import '../ads/ads_controller.dart';
import '../app_services.dart';
import '../annotations/annotation_flow.dart';
import '../conversion/blank_pdf_dialog.dart';
import '../conversion/image_pdf_page.dart';
import '../documents/workspace_documents.dart';
import '../editor/edit_autosave.dart';
import '../editor/edit_recovery_panel.dart';
import '../editor/page_edit_flow.dart';
import '../editor/pdf_action_messages.dart';
import '../forms/form_flow.dart';
import '../history/history_page.dart';
import '../history/history_repository.dart';
import '../home/home_customize_page.dart';
import '../home/home_layout.dart';
import '../home/library_button.dart';
import '../home/settings_store.dart';
import '../l10n/app_localizations.dart';
import '../l10n/locale_resolution.dart';
import '../library/library_store.dart';
import '../platform/file_access.dart';
import '../platform/incoming_documents.dart';
import '../purchase/purchase_page.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_store.dart';
import 'pdf_password.dart';
import 'workspace_view.dart';

class PdfNoApp extends StatefulWidget {
  const PdfNoApp({
    super.key,
    required this.services,
    this.locale,
    this.privacyPolicyUrl = const String.fromEnvironment('PRIVACY_POLICY_URL'),
  });

  final AppServices services;
  final Locale? locale;
  final String privacyPolicyUrl;

  @override
  State<PdfNoApp> createState() => _PdfNoAppState();
}

class _PdfNoAppState extends State<PdfNoApp> {
  final _display = ValueNotifier(const DisplaySettings());
  Future<void> _saving = Future.value();
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    widget.services.settings.loadDisplaySettings().then((settings) {
      if (mounted && !_changed) _display.value = settings;
    }, onError: (Object error) => debugPrint('display settings: $error'));
  }

  Future<void> _saveDisplay(DisplaySettings settings) {
    _changed = true;
    _display.value = settings;
    final store = widget.services.settings;
    final next = _saving.then((_) => store.saveDisplaySettings(settings));
    _saving = next.catchError((Object _) {});
    return next;
  }

  @override
  void dispose() {
    _display.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: _display,
      builder: (context, settings, home) => MaterialApp(
        onGenerateTitle: (context) => AppLocalizations.of(context).appName,
        locale: widget.locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        localeListResolutionCallback: resolveAppLocale,
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF2F6FDE),
          useMaterial3: true,
        ),
        darkTheme: ThemeData(
          colorSchemeSeed: const Color(0xFF2F6FDE),
          brightness: Brightness.dark,
          useMaterial3: true,
        ),
        themeMode: switch (settings.theme) {
          AppTheme.system => ThemeMode.system,
          AppTheme.light => ThemeMode.light,
          AppTheme.dark => ThemeMode.dark,
        },
        home: home,
      ),
      child: HomePage(
        services: widget.services,
        display: _display,
        onDisplayChanged: _saveDisplay,
        privacyPolicyUrl: widget.privacyPolicyUrl,
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.services,
    required this.display,
    required this.onDisplayChanged,
    this.privacyPolicyUrl = '',
  });

  final AppServices services;
  final ValueNotifier<DisplaySettings> display;
  final Future<void> Function(DisplaySettings) onDisplayChanged;
  final String privacyPolicyUrl;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  AppLocalizations get l10n => AppLocalizations.of(context);

  final IdGen _nextId = counterIdGen('id');
  final _restoredIds = <String>{};
  String _ids() {
    var id = _nextId();
    while (_restoredIds.contains(id)) {
      id = _nextId();
    }
    return id;
  }

  late Workspace _workspace = Workspace.empty(_ids);
  late final _documents = WorkspaceDocuments(widget.services);
  // Tabs outlive the workspace route, including when returning to the home page.
  final _passwords = <String, ViewerPassword>{};
  WorkspaceAutosave? _autosave;
  bool _restoring = false;
  bool _canResume = false;
  final _pages = PageController();
  final _content = <bool?>[true, null, null, null];
  int _selected = 0;
  int _settled = 0;
  int _revision = 0;
  late Future<HomeLayout> _layout;
  late Future<List<RecentDocument>> _recent;
  bool _opening = false;
  bool _homeReady = false;
  bool _workspaceTransitioning = false;
  // True from the moment a workspace route is requested until it closes, so
  // concurrent callers (incoming files, restore, a second open) cannot push a
  // second WorkspacePage with the same GlobalKey.
  bool _workspaceRouteOpen = false;
  late final _editDrafts = widget.services.editDrafts?.drafts();
  bool _drainingIncoming = false;
  bool _browsingLibrary = false;
  final _incomingQueue = <IncomingDocument>[];
  // Replaced on every push: a closing workspace route keeps its own key while
  // its exit animation runs, so reopening right away cannot reuse it (#94).
  var _workspacePageKey = GlobalKey<WorkspacePageState>();

  HistoryRepository get _history => widget.services.history;

  @override
  void initState() {
    super.initState();
    if (kDebugMode) debugPrintGestureArenaDiagnostics = true;
    _layout = widget.services.settings.loadHomeLayout();
    _recent = _history.recentDocuments(limit: 8);
    widget.services.incomingDocuments.setIncomingHandler(_receiveIncoming);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _homeReady = true;
        unawaited(_takePendingIncoming());
      }
    });
    final store = widget.services.workspaceStore;
    if (store != null) {
      _autosave = WorkspaceAutosave(
        store: store,
        onError: (error) {
          debugPrint('workspace save: $error');
          _notice(l10n.workspaceSaveFailed);
        },
      );
      WidgetsBinding.instance.addObserver(this);
      _restoring = true;
      unawaited(_restoreWorkspace(store));
    }
  }

  Future<void> _restoreWorkspace(JsonWorkspaceStore store) async {
    final snapshot = await store.load();
    if (!mounted) return;
    if (snapshot == null || snapshot.workspace.allViews.isEmpty) {
      setState(() => _restoring = false);
      unawaited(_drainIncoming());
      return;
    }
    final workspace = _documents.restore(snapshot);
    _restoredIds
      ..addAll(workspace.nodeIds)
      ..addAll(workspace.allViews.map((view) => view.id));
    setState(() {
      _workspace = workspace;
      _restoring = false;
      _canResume = true;
      _recent = _history.recentDocuments(limit: 8);
    });
    var autoRestore = false;
    try {
      autoRestore = await widget.services.settings.loadAutoRestoreWorkspace();
    } catch (error) {
      debugPrint('workspace startup setting: $error');
    }
    if (!mounted) return;
    if (autoRestore && _canResume) {
      try {
        autoRestore = (await _editDrafts)?.isNotEmpty != true;
      } catch (_) {
        autoRestore = false;
      }
    }
    if (!mounted) return;
    if (autoRestore && _canResume && !_opening) {
      _workspaceTransitioning = true;
      await _showWorkspace();
    } else {
      unawaited(_drainIncoming());
    }
  }

  bool get _inBackground => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.paused || AppLifecycleState.detached => true,
    _ => false,
  };

  void _saveWorkspace() {
    final autosave = _autosave;
    if (autosave == null) return;
    autosave.schedule(
      WorkspaceSnapshot(_workspace, {
        for (final key in _workspace.openDocumentKeys)
          key: _documents.title(key),
      }),
    );
    if (_inBackground) unawaited(autosave.flush());
  }

  void _workspaceChanged(Workspace workspace) {
    _workspace = workspace;
    _saveWorkspace();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_inBackground) unawaited(_autosave?.flush());
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.services.purchases?.refreshEntitlement());
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    widget.services.incomingDocuments.clearIncomingHandler();
    WidgetsBinding.instance.removeObserver(this);
    for (final password in _passwords.values) {
      password.close();
    }
    unawaited(_autosave?.flush());
    _releaseViews(_workspace);
    super.dispose();
  }

  void _releaseViews(Workspace workspace) {
    final keys = <String>{};
    for (final view in workspace.allViews.toList().reversed) {
      final cleanup = _documents.remove(view, last: keys.add(view.documentKey));
      unawaited(cleanup().catchError((Object _) {}));
    }
  }

  void _refreshRecent() {
    if (!mounted) return;
    setState(() {
      _revision++;
      _content.fillRange(1, _content.length, null);
      _recent = _history.recentDocuments(limit: 8);
    });
  }

  Future<void> _pick({bool multiple = true, bool restore = false}) => _open(
    () => widget.services.fileAccess.pickPdfs(multiple: multiple),
    restore: restore,
  );

  Future<void> _createImagePdf(ImagePickerApi picker) => _open(() async {
    final result = await pickAndCreateImagePdf(context, picker);
    return [?result];
  }, restore: false);

  Future<void> _createBlankPdf() => _open(() async {
    try {
      final result = await chooseAndCreateBlankPdf(context);
      return [?result];
    } catch (error) {
      debugPrint('白紙PDFの作成: $error');
      if (mounted) {
        _notice(l10n.blankPdfCreateFailed);
      }
      return [];
    }
  }, restore: false);

  Future<void> _merge() => _open(() async {
    try {
      final result = await pickAndMergePdfs(
        context,
        widget.services.fileAccess,
      );
      return [?result];
    } on PlatformException catch (error) {
      if (error.code != 'cancelled') {
        _notice(pdfReadMessage(l10n, error.code) ?? l10n.mergePdfFailed);
      }
      return [];
    } catch (error) {
      debugPrint('PDFの結合: $error');
      _notice(l10n.mergePdfFailed);
      return [];
    }
  }, restore: false);

  Future<void> _reopen(PickedDocument document) =>
      _open(() async => [document], restore: true);

  void _libraryBrowsingChanged(bool browsing) {
    _browsingLibrary = browsing;
    if (!browsing && mounted) unawaited(_drainIncoming());
  }

  Future<void> _libraryRelocated(Map<String, PickedDocument> changes) async {
    final drafts = await widget.services.editDrafts?.drafts();
    if (drafts != null &&
        drafts.any(
          (draft) =>
              changes.containsKey(draft.documentKey) ||
              changes.values.any(
                (target) => target.documentKey == draft.documentKey,
              ),
        )) {
      throw const LibraryException(LibraryError.unsavedEdits);
    }
    final updated = await _documents.relocate(_workspace, changes);
    // History is committed and the tabs now point at the new files. Nothing
    // below may throw back into LibraryStore, or it would move the files back
    // while the references stay on the new paths.
    for (final entry in changes.entries) {
      final password = _passwords.remove(entry.key);
      if (password != null) _passwords[entry.value.documentKey] = password;
    }
    // Each step runs on its own so one failure does not skip the others. A
    // failed workspace save is already reported through the autosave notice.
    for (final step in <FutureOr<void> Function()>[
      () => _workspaceChanged(updated),
      () => _autosave?.flush(),
      _refreshRecent,
    ]) {
      try {
        await step();
      } catch (error) {
        debugPrint('library relocation follow-up: $error');
      }
    }
  }

  Future<void> _takePendingIncoming() async {
    try {
      _incomingQueue.addAll(
        await widget.services.incomingDocuments.takePending(),
      );
      unawaited(_drainIncoming());
    } catch (_) {
      _notice(l10n.receiveSharedFilesFailed);
    }
  }

  Future<void> _receiveIncoming(List<IncomingDocument> documents) async {
    _incomingQueue.addAll(documents);
    unawaited(_drainIncoming());
  }

  Future<void> _drainIncoming() async {
    if (_drainingIncoming ||
        _incomingQueue.isEmpty ||
        !_homeReady ||
        _browsingLibrary ||
        _restoring ||
        _workspaceTransitioning ||
        (_opening && _workspacePageKey.currentState == null)) {
      return;
    }
    _drainingIncoming = true;
    try {
      final queued = List<IncomingDocument>.of(_incomingQueue);
      _incomingQueue.clear();
      final limitExceeded =
          queued.length > maxIncomingDocuments ||
          queued.any((item) => item.errorCode == 'limit_exceeded');
      final incoming = queued
          .where((item) => item.errorCode != 'limit_exceeded')
          .take(maxIncomingDocuments)
          .toList();
      final documents = <PickedDocument>[];
      final failureCodes = <String>[];
      for (final item in incoming) {
        final errorCode = item.errorCode;
        final documentKey = item.documentKey;
        if (errorCode != null) {
          failureCodes.add(errorCode);
        } else if (item.mimeType.toLowerCase() != 'application/pdf') {
          failureCodes.add('not_pdf');
        } else if (documentKey == null || documentKey.isEmpty) {
          failureCodes.add('invalid_pdf');
        } else {
          documents.add(
            PickedDocument(
              documentKey: documentKey,
              displayName: item.displayName.isEmpty
                  ? l10n.sharedPdf
                  : item.displayName,
              readOnly: item.readOnly,
            ),
          );
        }
      }
      var openedReadOnly = false;
      final workspacePage = _workspacePageKey.currentState;
      if (workspacePage != null) {
        for (final document in documents) {
          final opened = await workspacePage.openIncoming(
            document,
            showNotice: false,
          );
          if (opened) {
            openedReadOnly = openedReadOnly || document.readOnly;
          } else {
            failureCodes.add('open_failed');
          }
        }
      } else if (documents.isNotEmpty) {
        await _open(
          () async => documents,
          restore: false,
          incoming: true,
          waitForWorkspace: false,
          onIncomingResult: (opened, document) {
            if (opened) {
              openedReadOnly = openedReadOnly || document.readOnly;
            } else {
              failureCodes.add('open_failed');
            }
          },
        );
      }
      final failures = failureCodes.length;
      if (limitExceeded || failures > 0 || openedReadOnly) {
        final messages = <String>[];
        if (limitExceeded) messages.add(l10n.sharedFilesLimit);
        if (failures > 0) {
          messages.add(l10n.sharedFilesFailed(incoming.length, failures));
          if (failureCodes.contains('insufficient_storage')) {
            messages.add(l10n.freeUpStorage);
          }
          if (failureCodes.any(
            (code) => pdfReadMessage(l10n, code) == l10n.pdfDownloadMessage,
          )) {
            messages.add(l10n.pdfDownloadMessage);
          }
          if (failureCodes.any(
            (code) => const {
              'permission_lost',
              'not_found',
              'provider_timeout',
              'provider_busy',
              'download_required',
              'shared_copy_failed',
              'open_failed',
            }.contains(code),
          )) {
            messages.add(l10n.shareAgain);
          }
        }
        if (openedReadOnly) {
          messages.add(l10n.sharedPdfsReadOnly);
        }
        _notice(messages.join('\n'));
      }
    } finally {
      _drainingIncoming = false;
      if (_incomingQueue.isNotEmpty &&
          !_browsingLibrary &&
          !_workspaceTransitioning &&
          (!_opening || _workspacePageKey.currentState != null)) {
        unawaited(_drainIncoming());
      }
    }
  }

  Future<void> _restoreEditing(EditDraft draft) async {
    if (_opening || _workspaceRouteOpen) return;
    setState(() => _opening = true);
    try {
      final services = widget.services;
      final result = switch (draft.kind) {
        EditKind.annotations => editAnnotations(
          context,
          title: draft.title,
          documentKey: draft.documentKey,
          access: services.fileAccess,
          settings: services.settings,
          initialPage: 0,
          drafts: services.editDrafts,
          restored: draft,
        ).then((result) => result?.copy),
        EditKind.pages => organizePdf(
          context,
          title: draft.title,
          documentKey: draft.documentKey,
          access: services.fileAccess,
          drafts: services.editDrafts,
          restored: draft,
        ).then((result) => result?.copy),
        EditKind.forms => editForms(
          context,
          title: draft.title,
          documentKey: draft.documentKey,
          access: services.fileAccess,
          settings: services.settings,
          initialPage: 0,
          drafts: services.editDrafts,
          restored: draft,
        ).then((result) => result?.copy),
      };
      final copy = await result;
      if (mounted && copy != null) {
        setState(() => _opening = false);
        await _open(() async => [copy], restore: false);
      }
    } finally {
      if (mounted) setState(() => _opening = false);
      if (_incomingQueue.isNotEmpty) unawaited(_drainIncoming());
    }
  }

  Future<void> _open(
    Future<List<PickedDocument>> Function() selection, {
    required bool restore,
    bool incoming = false,
    bool waitForWorkspace = true,
    void Function(bool opened, PickedDocument document)? onIncomingResult,
  }) async {
    if (_opening || _restoring) return;
    setState(() => _opening = true);
    try {
      var opened = false;
      var alreadyInWorkspace = false;
      for (final document in await selection()) {
        if (!mounted) return;
        try {
          final activeWorkspace = incoming
              ? _workspacePageKey.currentState
              : null;
          if (activeWorkspace != null) {
            final added = await activeWorkspace.openIncoming(
              document,
              showNotice: onIncomingResult == null,
            );
            opened = added || opened;
            alreadyInWorkspace = added || alreadyInWorkspace;
            onIncomingResult?.call(added, document);
            continue;
          }
          final next = await _documents.open(
            _workspace,
            document,
            _ids,
            restore: restore,
          );
          if (!mounted) {
            final added = next.allViews.firstWhere(
              (view) => !_workspace.allViews.any(
                (existing) => existing.id == view.id,
              ),
            );
            await _documents.remove(
              added,
              last: !_workspace.openDocumentKeys.contains(added.documentKey),
            )();
            return;
          }
          _workspaceChanged(next);
          opened = true;
          if (document.readOnly && onIncomingResult == null) {
            _notice(l10n.sharedPdfReadOnly);
          }
          onIncomingResult?.call(true, document);
        } on PlatformException catch (error) {
          if (onIncomingResult != null) {
            onIncomingResult(false, document);
          } else if (!await _reviewFailedOpen(document, error) && mounted) {
            _fileError(error);
          }
        } catch (error) {
          if (onIncomingResult != null) {
            onIncomingResult(false, document);
          } else if (!await _reviewFailedOpen(document, error) && mounted) {
            _notice(l10n.openPdfFailed);
          }
        }
      }
      if (opened && mounted && !alreadyInWorkspace) {
        await _showWorkspace(waitForClose: waitForWorkspace);
      }
    } on PlatformException catch (error) {
      _fileError(error);
    } catch (_) {
      _notice(l10n.openPdfFailed);
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        _refreshRecent();
        if (_incomingQueue.isNotEmpty) unawaited(_drainIncoming());
      }
    }
  }

  Future<bool> _reviewFailedOpen(PickedDocument document, Object error) async {
    if (!mounted ||
        error is ViewerPasswordCancelled ||
        (error is PlatformException && error.code == 'cancelled')) {
      return false;
    }
    try {
      return await reviewPendingWriteBack(
        context,
        widget.services.fileAccess,
        document.documentKey,
      );
    } catch (_) {
      return false;
    }
  }

  void _fileError(PlatformException error) {
    switch (error.code) {
      case 'cancelled':
        return;
      case 'shared_copy_missing':
        _notice(l10n.missingSharedPdfCopy);
      case 'not_found':
      case 'permission_lost':
        _notice(l10n.pdfReselectMessage, retry: true);
      default:
        _notice(pdfReadMessage(l10n, error.code) ?? l10n.openPdfFailed);
    }
  }

  void _notice(String text, {bool retry = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        action: retry
            ? SnackBarAction(
                label: l10n.chooseAgain,
                onPressed: () => _pick(multiple: false, restore: true),
              )
            : null,
      ),
    );
  }

  Future<void> _showWorkspace({bool waitForClose = true}) async {
    if (_workspaceRouteOpen) return;
    _workspaceRouteOpen = true;
    setState(() => _canResume = false);
    _workspaceTransitioning = true;
    try {
      await _documents.recordRestored(_workspace);
    } catch (_) {
      _workspaceRouteOpen = false;
      rethrow;
    }
    if (!mounted) return;
    final pageKey = _workspacePageKey = GlobalKey<WorkspacePageState>();
    final route = Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WorkspacePage(
          key: pageKey,
          initial: _workspace,
          ids: _ids,
          documents: _documents,
          display: widget.display,
          onDisplayChanged: widget.onDisplayChanged,
          onChanged: _workspaceChanged,
          passwords: _passwords,
          onReviewBackup: (context, documentKey) async {
            var message = l10n.noBackupsToReview;
            try {
              if (await reviewPendingWriteBack(
                context,
                widget.services.fileAccess,
                documentKey,
              )) {
                return;
              }
            } catch (_) {
              message = l10n.backupReviewFailed;
            }
            if (context.mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text(message)));
            }
          },
        ),
      ),
    );
    unawaited(route.whenComplete(() => _workspaceRouteOpen = false));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _workspaceTransitioning = false;
      if (_incomingQueue.isNotEmpty) unawaited(_drainIncoming());
    });
    if (waitForClose) {
      await route;
      _refreshRecent();
    } else {
      unawaited(route.then((_) => _refreshRecent()));
    }
  }

  void _select(int index) {
    _pages.jumpToPage(index);
    setState(() => _settled = _selected = index);
  }

  Future<void> _openPurchases() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PurchasePage(controller: widget.services.purchases),
    ),
  );

  Future<void> _showAdPrivacyOptions(AdsController ads) async {
    try {
      await ads.showPrivacyOptions();
    } catch (error, stack) {
      debugPrint('ad privacy options failed: $error\n$stack');
      if (mounted) _notice(l10n.adPrivacySettingsFailed);
    }
  }

  Future<void> _openPrivacyPolicy() async {
    final uri = Uri.tryParse(widget.privacyPolicyUrl);
    try {
      if (uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (error) {
      debugPrint('Privacy policy launch failed: $error');
    }
    if (mounted) _notice(l10n.privacyPolicyFailed);
  }

  void _showLicenses() => showLicensePage(
    context: context,
    applicationName: l10n.appName,
    applicationLegalese: l10n.applicationLegalese,
  );

  Future<void> _customize() async {
    try {
      final layout = await _layout;
      final autoRestore = await widget.services.settings
          .loadAutoRestoreWorkspace();
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => HomeCustomizePage(
            initial: layout,
            settings: widget.services.settings,
            autoRestoreWorkspace: autoRestore,
          ),
        ),
      );
    } catch (_) {
      _notice(l10n.loadHomeSettingsFailed);
    }
    if (mounted) {
      setState(() {
        _layout = widget.services.settings.loadHomeLayout();
      });
    }
  }

  Future<void> _favorite(RecentDocument document) async {
    try {
      await _history.setFavorite(
        docKey: document.docKey,
        favorite: !document.favorite,
      );
      _refreshRecent();
    } catch (_) {
      _notice(l10n.updateFavoriteFailed);
    }
  }

  String _relativeDate(int ms) {
    final now = widget.services.clock().toLocal();
    final date = DateTime.fromMillisecondsSinceEpoch(ms);
    final days = DateTime.utc(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime.utc(date.year, date.month, date.day)).inDays;
    return switch (days) {
      0 => l10n.today,
      1 => l10n.yesterday,
      >= 2 && < 7 => l10n.daysAgo(days),
      _ => DateFormat.yMMMd(l10n.localeName).format(date),
    };
  }

  Widget _recentFiles() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.recentFiles, style: Theme.of(context).textTheme.titleLarge),
        FutureBuilder(
          future: _recent,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return TextButton(
                onPressed: _refreshRecent,
                child: Text(l10n.reloadRecentFiles),
              );
            }
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final documents = snapshot.data!;
            if (documents.isEmpty) {
              return Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(l10n.noRecentPdfs),
              );
            }
            return Column(
              children: [
                for (final document in documents)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.picture_as_pdf_outlined),
                    title: Text(document.displayName),
                    subtitle: Text(_relativeDate(document.lastOpenedMs)),
                    onTap: _opening
                        ? null
                        : () => _reopen(
                            PickedDocument(
                              documentKey: document.docKey,
                              displayName: document.displayName,
                            ),
                          ),
                    trailing: IconButton(
                      tooltip: document.favorite
                          ? l10n.removeFavorite
                          : l10n.addFavorite,
                      onPressed: () => _favorite(document),
                      icon: Icon(
                        document.favorite ? Icons.star : Icons.star_border,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _item(HomeItemType item) => switch (item) {
    HomeItemType.openFiles => HomeActionBox(
      buttonKey: const Key('open-files'),
      filled: true,
      icon: Icons.folder_open,
      label: l10n.openPdf,
      onPressed: _opening || _restoring ? null : _pick,
    ),
    HomeItemType.recentFiles => _recentFiles(),
    HomeItemType.folders => HomeLibraryButton(
      fileAccess: widget.services.fileAccess,
      libraryStore: widget.services.libraryStore,
      enabled: !_opening && !_restoring,
      onRelocated: _libraryRelocated,
      onBrowsingChanged: _libraryBrowsingChanged,
      onOpen: (document) => _open(() async => [document], restore: false),
    ),
    HomeItemType.workspaces => HomeActionBox(
      icon: Icons.tab,
      label: _workspace.allViews.isEmpty
          ? l10n.workspace
          : _canResume
          ? l10n.resumeTabs(_workspace.allViews.length)
          : l10n.returnToWorkspaceTabs(_workspace.allViews.length),
      onPressed: _workspace.allViews.isEmpty || _opening || _restoring
          ? null
          : _showWorkspace,
    ),
    HomeItemType.createBlankPdf => HomeActionBox(
      icon: Icons.note_add_outlined,
      label: l10n.createBlankPdf,
      onPressed: _opening || _restoring ? null : _createBlankPdf,
    ),
    HomeItemType.mergePdfs => HomeActionBox(
      icon: Icons.merge_type,
      label: l10n.mergePdfs,
      onPressed: _opening || _restoring ? null : _merge,
    ),
  };

  AppBar _homeAppBar() {
    final compact = MediaQuery.sizeOf(context).width < 480;
    final fileActionsEnabled = !_opening && !_restoring;
    final fileAccess = widget.services.fileAccess;
    return AppBar(
      toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
          ? 96
          : null,
      titleTextStyle: Theme.of(context).textTheme.titleMedium,
      title: Text(l10n.appName, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        if (!compact) ...[
          IconButton(
            tooltip: l10n.mergePdfs,
            icon: const Icon(Icons.merge_type),
            onPressed: fileActionsEnabled ? _merge : null,
          ),
          if (fileAccess case final ImagePickerApi picker)
            IconButton(
              tooltip: l10n.createPdfFromImages,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              onPressed: fileActionsEnabled
                  ? () => _createImagePdf(picker)
                  : null,
            ),
          IconButton(
            tooltip: l10n.createBlankPdf,
            icon: const Icon(Icons.note_add_outlined),
            onPressed: fileActionsEnabled ? _createBlankPdf : null,
          ),
        ],
        IconButton(
          tooltip: l10n.history,
          onPressed: _restoring ? null : () => _select(2),
          icon: const Icon(Icons.history),
        ),
        IconButton(
          tooltip: l10n.customizeHome,
          onPressed: _restoring ? null : _customize,
          icon: const Icon(Icons.tune),
        ),
        PopupMenuButton<_HomeMenu>(
          tooltip: l10n.more,
          enabled: !_restoring,
          icon: const Icon(Icons.more_vert),
          onSelected: (item) => switch (item) {
            _HomeMenu.merge => unawaited(_merge()),
            _HomeMenu.images => unawaited(
              _createImagePdf(fileAccess as ImagePickerApi),
            ),
            _HomeMenu.blank => unawaited(_createBlankPdf()),
            _HomeMenu.purchases => unawaited(_openPurchases()),
            _HomeMenu.privacyPolicy => unawaited(_openPrivacyPolicy()),
            _HomeMenu.licenses => _showLicenses(),
          },
          itemBuilder: (_) => [
            if (compact) ...[
              PopupMenuItem(
                value: _HomeMenu.merge,
                enabled: fileActionsEnabled,
                child: Text(l10n.mergePdfs),
              ),
              if (fileAccess is ImagePickerApi)
                PopupMenuItem(
                  value: _HomeMenu.images,
                  enabled: fileActionsEnabled,
                  child: Text(l10n.createPdfFromImages),
                ),
              PopupMenuItem(
                value: _HomeMenu.blank,
                enabled: fileActionsEnabled,
                child: Text(l10n.createBlankPdf),
              ),
            ],
            PopupMenuItem(
              value: _HomeMenu.purchases,
              child: ListTile(
                leading: const Icon(Icons.favorite_border),
                title: Text(l10n.removeAdsAndSupport),
              ),
            ),
            PopupMenuItem(
              value: _HomeMenu.privacyPolicy,
              child: ListTile(
                leading: const Icon(Icons.privacy_tip_outlined),
                title: Text(l10n.privacyPolicy),
              ),
            ),
            PopupMenuItem(
              value: _HomeMenu.licenses,
              child: ListTile(
                leading: const Icon(Icons.info_outline),
                title: Text(l10n.licenses),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _homeContent() {
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: FutureBuilder<HomeLayout>(
            future: _layout,
            builder: (context, snapshot) {
              final items = (snapshot.data ?? HomeLayout.defaults).items;
              final showRecent = items.contains(HomeItemType.recentFiles);
              return LayoutBuilder(
                builder: (context, constraints) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    children: [
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight:
                              constraints.maxHeight * (showRecent ? 0.55 : 1),
                        ),
                        child: ListView(
                          shrinkWrap: true,
                          primary: false,
                          children: [
                            if (widget.services.editDrafts case final drafts?)
                              EditRecoveryPanel(
                                recovery: drafts,
                                initialDrafts: _editDrafts!,
                                access: widget.services.fileAccess,
                                onRestore: _restoreEditing,
                              ),
                            LayoutBuilder(
                              builder: (context, bounds) => Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final item in items)
                                    if (item != HomeItemType.recentFiles)
                                      SizedBox(
                                        width: ((bounds.maxWidth - 12) / 3)
                                            .floorToDouble(),
                                        child: _item(item),
                                      ),
                                ],
                              ),
                            ),
                            if (widget.services.ads case final ads?)
                              ValueListenableBuilder<bool>(
                                valueListenable: ads.privacyOptionsRequired,
                                builder: (context, required, _) =>
                                    ValueListenableBuilder<bool>(
                                      valueListenable: ads.purchases.adsRemoved,
                                      builder: (context, removed, _) =>
                                          required && !removed
                                          ? TextButton.icon(
                                              onPressed: () => unawaited(
                                                _showAdPrivacyOptions(ads),
                                              ),
                                              icon: const Icon(
                                                Icons.privacy_tip_outlined,
                                              ),
                                              label: Text(
                                                l10n.adPrivacySettings,
                                              ),
                                            )
                                          : const SizedBox.shrink(),
                                    ),
                              ),
                          ],
                        ),
                      ),
                      if (showRecent)
                        Expanded(
                          child: ListView(
                            padding: const EdgeInsets.only(top: 12),
                            children: [_recentFiles()],
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  bool _onScrollEnd(ScrollEndNotification notification) {
    if (notification.depth == 0 && notification.metrics is PageMetrics) {
      final page = _pages.page?.round() ?? _selected;
      if (_settled != page) setState(() => _settled = page);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final destinations = [
      (Icons.home_outlined, l10n.homeTab),
      (Icons.star_border, l10n.favorites),
      (Icons.history, l10n.timeline),
      (Icons.calendar_month, l10n.calendar),
    ];
    return PopScope(
      canPop: _selected == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selected != 0) _select(0);
      },
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            HomeAdSlot(
              controller: widget.services.ads,
              content: _content[_settled],
            ),
            Expanded(
              child: Scaffold(
                bottomNavigationBar: NavigationBar(
                  selectedIndex: _selected,
                  onDestinationSelected: _select,
                  destinations: [
                    for (final (icon, label) in destinations)
                      NavigationDestination(icon: Icon(icon), label: label),
                  ],
                ),
                body: NotificationListener<ScrollEndNotification>(
                  onNotification: _onScrollEnd,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (kDebugMode &&
                          n.depth == 0 &&
                          n is! ScrollUpdateNotification) {
                        debugPrint(
                          'HOMEDBG note ${n.runtimeType} px=${n.metrics.pixels} drag=${n is ScrollStartNotification
                              ? n.dragDetails
                              : n is ScrollEndNotification
                              ? n.dragDetails
                              : null}',
                        );
                      }
                      return false;
                    },
                    child: Listener(
                      onPointerDown: (e) {
                        if (!kDebugMode || !_pages.hasClients) return;
                        final p = _pages.position;
                        debugPrint(
                          'HOMEDBG kind=${e.kind} dims=${p.hasContentDimensions} '
                          'min=${p.hasContentDimensions ? p.minScrollExtent : null} '
                          'max=${p.hasContentDimensions ? p.maxScrollExtent : null} '
                          'vp=${p.hasViewportDimension ? p.viewportDimension : null} '
                          'px=${p.hasPixels ? p.pixels : null} '
                          'act=${(p as dynamic).activity?.runtimeType} '
                          'phys=${p.physics} accept=${p.physics.shouldAcceptUserOffset(p)} '
                          'tick=${TickerMode.valuesOf(context).enabled} '
                          'npos=${_pages.positions.length} pos=${identityHashCode(p)} '
                          'slop=${MediaQuery.gestureSettingsOf(context).touchSlop}',
                        );
                      },
                      onPointerUp: (e) {
                        if (!kDebugMode || !_pages.hasClients) return;
                        final p = _pages.position;
                        debugPrint(
                          'HOMEDBG up px=${p.hasPixels ? p.pixels : null} '
                          'act=${(p as dynamic).activity?.runtimeType} '
                          'npos=${_pages.positions.length} pos=${identityHashCode(p)}',
                        );
                      },
                      child: PageView(
                        controller: _pages,
                        onPageChanged: (index) =>
                            setState(() => _selected = index),
                        children: [
                          Scaffold(appBar: _homeAppBar(), body: _homeContent()),
                          for (var i = 1; i < destinations.length; i++)
                            HistoryPage(
                              services: widget.services,
                              onOpen: _reopen,
                              revision: _revision,
                              onHistoryChanged: _refreshRecent,
                              initialFavoritesOnly: i == 1,
                              initialTab: i == 3 ? 1 : 0,
                              onContentChanged: (value) {
                                if (mounted && _content[i] != value) {
                                  setState(() => _content[i] = value);
                                }
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// ホーム専用。カスタマイズ対象のホーム項目とは独立して配置する。
class HomeAdSlot extends StatelessWidget {
  const HomeAdSlot({super.key, required this.controller, this.content = true});
  final bool? content;

  final AdsController? controller;

  @override
  Widget build(BuildContext context) {
    final ads = controller;
    if (ads == null) return const SizedBox.shrink();
    return ValueListenableBuilder<bool>(
      valueListenable: ads.purchases.adsRemoved,
      builder: (context, removed, _) {
        if (removed) return const SizedBox.shrink();
        return _HomeAdSlotGate(controller: ads, content: content);
      },
    );
  }
}

class _HomeAdSlotGate extends StatefulWidget {
  const _HomeAdSlotGate({required this.controller, required this.content});
  final bool? content;

  final AdsController controller;

  @override
  State<_HomeAdSlotGate> createState() => _HomeAdSlotGateState();
}

class _HomeAdSlotGateState extends State<_HomeAdSlotGate> {
  int _reservedHeight = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    try {
      await widget.controller.prepare();
    } catch (error, stack) {
      debugPrint('ad consent or initialization failed: $error\n$stack');
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: widget.controller.canRequestAds,
    builder: (context, canRequest, _) {
      if (!canRequest) return const SizedBox.shrink();
      return LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth.truncate();
          final orientation = MediaQuery.orientationOf(context);
          return _HomeAdBanner(
            key: ValueKey('$width:$orientation'),
            controller: widget.controller,
            width: width,
            content: widget.content,
            initialReservedHeight: _reservedHeight,
            onReservedHeightChanged: (height) {
              _reservedHeight = height;
            },
          );
        },
      );
    },
  );
}

class _HomeAdBanner extends StatefulWidget {
  const _HomeAdBanner({
    super.key,
    required this.controller,
    required this.width,
    required this.content,
    required this.initialReservedHeight,
    required this.onReservedHeightChanged,
  });

  final AdsController controller;
  final int width;
  final bool? content;
  final int initialReservedHeight;
  final ValueChanged<int> onReservedHeightChanged;

  @override
  State<_HomeAdBanner> createState() => _HomeAdBannerState();
}

class _HomeAdBannerState extends State<_HomeAdBanner> {
  late int _reservedHeight = widget.initialReservedHeight;
  LoadedAdBanner? _banner;
  bool _loading = false;
  bool _refreshPending = false;
  AppLifecycleListener? _lifecycle;

  // Home stays mounted under the workspace and other pushed routes. A banner
  // left loaded there keeps refreshing and reporting impressions while nobody
  // can see it, so it only exists while the home route is on screen.
  ValueListenable<TickerModeData>? _visible;
  bool get _isVisible => _visible?.value.enabled ?? true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.getValuesNotifier(context);
    if (identical(visible, _visible)) return;
    final replaced = _visible != null;
    _visible?.removeListener(_onVisibilityChanged);
    _visible = visible..addListener(_onVisibilityChanged);
    // A new notifier does not report its current value; sync with it once.
    if (replaced) _onVisibilityChanged();
  }

  void _onVisibilityChanged() {
    // The notifier changes while the navigator rebuilds; act after the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_isVisible) {
        if (_banner == null) unawaited(_loadBanner());
      } else {
        _clearBanner();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      _lifecycle = AppLifecycleListener(
        onHide: _clearBanner,
        onResume: _refreshBanner,
      );
    }
    widget.controller.adsReady.addListener(_onAdsReadyChanged);
    unawaited(_measureAndLoad());
  }

  Future<void> _measureAndLoad() async {
    try {
      final height = await widget.controller.getAnchoredAdaptiveBannerHeight(
        widget.width,
      );
      if (!mounted || !widget.controller.canRequestAds.value) return;
      if (height == null || height <= 0) return;
      setState(() => _reservedHeight = height);
      widget.onReservedHeightChanged(height);
      unawaited(_loadBanner());
    } catch (error, stack) {
      debugPrint('banner size request failed: $error\n$stack');
    }
  }

  void _onAdsReadyChanged() {
    if (!widget.controller.adsReady.value) {
      _clearBanner();
      return;
    }
    unawaited(_loadBanner());
  }

  void _clearBanner() {
    final banner = _banner;
    if (banner == null) return;
    setState(() => _banner = null);
    banner.dispose();
  }

  @override
  void didUpdateWidget(_HomeAdBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.content == oldWidget.content) return;
    if (widget.content == false) _clearBanner();
    if (widget.content == true && _banner == null) unawaited(_loadBanner());
  }

  void _refreshBanner() {
    _clearBanner();
    if (_loading) {
      _refreshPending = true;
      return;
    }
    unawaited(_loadBanner());
  }

  Future<void> _loadBanner() async {
    if (_loading ||
        widget.content != true ||
        !_isVisible ||
        _reservedHeight <= 0 ||
        !widget.controller.adsReady.value ||
        !widget.controller.canRequestAds.value) {
      return;
    }
    _loading = true;
    try {
      final banner = await widget.controller.loadAdaptiveBanner(widget.width);
      if (!mounted ||
          widget.content == false ||
          !_isVisible ||
          widget.controller.purchases.adsRemoved.value ||
          !widget.controller.adsReady.value ||
          !widget.controller.canRequestAds.value) {
        banner?.dispose();
        return;
      }
      if (banner != null) {
        if (banner.height != _reservedHeight) {
          debugPrint(
            'banner height mismatch: reserved=$_reservedHeight loaded=${banner.height}',
          );
          banner.dispose();
          return;
        }
        setState(() => _banner = banner);
      }
    } catch (error, stack) {
      debugPrint('banner request failed: $error\n$stack');
    } finally {
      _loading = false;
      if (_refreshPending) {
        _refreshPending = false;
        if (mounted && _banner == null) unawaited(_loadBanner());
      }
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _visible?.removeListener(_onVisibilityChanged);
    widget.controller.adsReady.removeListener(_onAdsReadyChanged);
    _banner?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_reservedHeight <= 0) return const SizedBox.shrink();
    final banner = _banner;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: _reservedHeight.toDouble(),
            width: double.infinity,
            // While a page is still loading (content == null) the banner
            // already loaded stays; only an empty page clears it.
            child: banner == null || widget.content == false
                ? null
                : Center(
                    child: SizedBox(
                      width: banner.width.toDouble(),
                      height: banner.height.toDouble(),
                      child: banner.widget,
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          const Divider(height: 1),
        ],
      ),
    );
  }
}

enum _HomeMenu { merge, images, blank, purchases, privacyPolicy, licenses }
