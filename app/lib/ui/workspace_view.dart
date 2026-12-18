import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Split;
import 'package:pdfrx/pdfrx.dart';

import '../pdf/search_pattern.dart';
import '../annotations/annotation_flow.dart';
import '../conversion/image_export_dialog.dart';
import '../documents/workspace_documents.dart';
import '../editor/pdf_action_messages.dart';
import '../editor/page_edit_flow.dart';
import '../editor/pdf_processing_flow.dart';
import '../forms/form_flow.dart';
import '../home/reader_toolbar_layout.dart';
import '../home/settings_store.dart';
import '../l10n/app_localizations.dart';
import '../ocr/ocr_save_flow.dart';
import '../platform/file_access.dart';
import '../print/pdf_printer.dart';
import '../share/pdf_sharer.dart';
import '../src/rust/api/core_api.dart' as core;
import '../workspace/workspace.dart';
import 'page_layout.dart';
import 'pdf_password.dart';
import 'reader_toolbar.dart';
import '../pdf/font_fallback.dart';

typedef PdfDirectionReader = Future<String?> Function({required String path});

Future<BindingDirection?> readDocumentBindingDirection({
  required SettingsStore settings,
  required String documentKey,
  required Future<String> path,
  required PdfDirectionReader readPdfDirection,
}) async {
  final String localPath;
  try {
    localPath = await path;
  } catch (_) {
    return null;
  }
  try {
    final saved = await settings.loadDocumentBindingDirection(documentKey);
    if (saved != null) {
      return saved;
    }
  } catch (error) {
    debugPrint('document binding settings: $error');
  }
  try {
    return await readPdfDirection(path: localPath) == 'r2l'
        ? BindingDirection.rightToLeft
        : null;
  } catch (error) {
    debugPrint('PDF reading direction: $error');
    return null;
  }
}

class _DocumentBinding {
  _DocumentBinding(this.revision);

  final Object? revision;
  BindingDirection? direction;
  bool loaded = false;
}

/// タブ・分割・フローティングを表示するワークスペース画面。
/// この画面には広告を表示しない（D-002）。
class WorkspacePage extends StatefulWidget {
  const WorkspacePage({
    super.key,
    required this.initial,
    required this.ids,
    required this.documents,
    required this.onChanged,
    required this.display,
    required this.onDisplayChanged,
    this.readPdfDirection = core.pdfReadingDirection,
    this.passwords,
    this.onReviewBackup,
    this.openPdf = openViewerPdf,
  });

  final Workspace initial;
  final IdGen ids;
  final WorkspaceDocuments documents;
  final ValueChanged<Workspace> onChanged;
  final ValueNotifier<DisplaySettings> display;
  final Future<void> Function(DisplaySettings) onDisplayChanged;
  final PdfDirectionReader readPdfDirection;
  final Map<String, ViewerPassword>? passwords;
  final Future<void> Function(BuildContext, String)? onReviewBackup;
  final OpenViewerPdf openPdf;

  @override
  State<WorkspacePage> createState() => WorkspacePageState();
}

class WorkspacePageState extends State<WorkspacePage>
    with WidgetsBindingObserver {
  AppLocalizations get l10n => AppLocalizations.of(context);

  late Workspace _w = widget.initial;
  final _readers = <String, _PdfReader>{};
  final _bindings = <String, _DocumentBinding>{};
  late final _passwords = widget.passwords ?? <String, ViewerPassword>{};
  Future<void> _passwordDialogs = Future.value();
  bool _returningHome = false;
  bool _fullScreen = false;
  // Reading chrome (the one-row top bar) slides away while the page is
  // dragged and returns on a tap, unless a screen reader is in use.
  bool _chromeHidden = false;
  ({int pointer, Offset start, bool moved})? _gesture;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _readerArea = GlobalKey();
  final _readerPointers = <int>{};
  ({int pointer, Offset start, Duration time, bool fromLeft})? _edgeSwipe;
  bool _edgeSwipeMoving = false;
  bool _exclusionCleared = false;
  bool _fileAction = false;
  final _toolbarLayout = ValueNotifier(ReaderToolbarLayout.defaults);
  bool _toolbarLayoutChanged = false;
  Future<void> _systemUiChange = Future.value();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadToolbarLayout());
  }

  @override
  void didHaveMemoryPressure() {
    _trimReaderCaches();
    // PaintingBinding already clears its keep-alive cache on memory pressure.
    // Drop its live-image tracking handles too; mounted ImageStreams keep
    // their own references. pdfrx's page bitmaps use a separate cache.
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  void _trimReaderCaches() {
    // The reader map contains only mounted viewers. Editor routes and their
    // autosave trackers own their resources independently of these viewers.
    for (final reader in _readers.values) {
      final controller = reader.controller;
      if (controller.isReady) controller.releaseCachedResources();
    }
  }

  Future<void> _loadToolbarLayout() async {
    try {
      final layout = await widget.documents.services.settings
          .loadReaderToolbarLayout();
      if (mounted && !_toolbarLayoutChanged) _toolbarLayout.value = layout;
    } catch (error) {
      debugPrint('reader toolbar settings: $error');
    }
  }

  void _toggleFullScreen() {
    FocusScope.of(context).unfocus();
    setState(() {
      _fullScreen = !_fullScreen;
      _chromeHidden = false;
    });
    _setSystemUi(_fullScreen);
  }

  void _setSystemUi(bool immersive) {
    _systemUiChange = _systemUiChange
        .then((_) async {
          await SystemChrome.setEnabledSystemUIMode(
            immersive ? SystemUiMode.immersive : SystemUiMode.edgeToEdge,
          );
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
            // Keep dispatch order without waiting for the optional native reply.
            unawaited(
              const OptionalMethodChannel('jp.pdfnoapp.app/reader_system_ui')
                  .invokeMethod<void>('setImmersive', immersive)
                  .catchError(
                    (Object error) => debugPrint('system UI: $error'),
                  ),
            );
          }
        })
        .catchError((Object error) => debugPrint('system UI: $error'));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _toolbarLayout.dispose();
    if (_fullScreen) _setSystemUi(false);
    if (widget.passwords == null) {
      for (final password in _passwords.values) {
        password.close();
      }
    }
    super.dispose();
  }

  void _set(Workspace w) {
    final visible = w.visibleViewIds;
    final hidden = _w.visibleViewIds.difference(visible);
    if (hidden.isNotEmpty) {
      // Capture the last transform even if its post-frame report has not run.
      for (final id in hidden) {
        final reader = _readers[id];
        if (reader != null) w = w.updateView(id, reader.capturePosition);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _trimReaderCaches();
      });
    }
    setState(() => _w = w);
    widget.onChanged(w);
  }

  Future<bool> openIncoming(
    PickedDocument document, {
    bool showNotice = true,
  }) async {
    if (!mounted) return false;
    try {
      final before = _w;
      var next = await widget.documents.open(
        before,
        document,
        widget.ids,
        restore: false,
      );
      if (mounted && !identical(before, _w)) {
        // The user changed the workspace (e.g. closed a tab) while the shared
        // file was being opened. Re-apply only the new view to the current
        // workspace instead of replacing it with one built from the old state.
        final added = next.allViews
            .where((view) => !before.allViews.any((old) => old.id == view.id))
            .firstOrNull;
        if (added != null) {
          next = _w.openDocument(
            added.documentKey,
            () => added.id,
            page: added.page,
            zoom: added.savedZoom,
          );
        } else {
          next = _w;
        }
      }
      if (!mounted) {
        final added = next.allViews.firstWhere(
          (view) => !_w.allViews.any((existing) => existing.id == view.id),
        );
        await widget.documents.remove(
          added,
          last: !_w.openDocumentKeys.contains(added.documentKey),
        )();
        return false;
      }
      _set(next);
      if (showNotice && document.readOnly) {
        _notice(l10n.sharedPdfReadOnly);
      }
      return true;
    } on PlatformException catch (error) {
      if (showNotice) {
        _notice(
          error.code == 'permission_lost' || error.code == 'not_found'
              ? l10n.sharedPdfAccessLost
              : l10n.openPdfFailed,
        );
      }
    } catch (_) {
      if (showNotice) _notice(l10n.openPdfFailed);
    }
    return false;
  }

  Future<void> _close(String id) async {
    final view = _w.allViews.where((view) => view.id == id).firstOrNull;
    if (view == null) return;
    final next = _w.closeView(id);
    final last = !next.openDocumentKeys.contains(view.documentKey);
    if (last) {
      _bindings.remove(view.documentKey);
      _passwords.remove(view.documentKey)?.close();
    }
    final closing = widget.documents.close(
      view,
      last: last,
      afterUnmount: WidgetsBinding.instance.endOfFrame,
    );
    _set(next);
    try {
      await closing;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.savePositionOrReleaseFailed)),
        );
      }
    }
  }

  Future<String?> _requestPassword(ViewState view, bool incorrect) {
    final request = _passwordDialogs.then((_) async {
      if (!mounted || _returningHome) {
        return null;
      }
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) {
        return null;
      }
      final visible = _w.visibleViewIds;
      final views = _w.allViews.where(
        (item) =>
            item.documentKey == view.documentKey && visible.contains(item.id),
      );
      final target =
          views.where((item) => item.id == view.id).firstOrNull ??
          views.firstOrNull;
      if (target == null) {
        return null;
      }
      final password = await showPdfPasswordDialog(
        context,
        incorrect: incorrect,
      );
      if (mounted && password == null && route.isActive) {
        _returningHome = true;
        unawaited(_close(target.id));
        final navigator = Navigator.of(context);
        navigator.popUntil((candidate) => identical(candidate, route));
        navigator.pop();
      }
      return password;
    });
    _passwordDialogs = request.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return request;
  }

  Future<void> _runFileAction(
    Future<void> Function() action,
    String failure,
  ) async {
    if (_fileAction) return;
    setState(() => _fileAction = true);
    try {
      await action();
    } on PlatformException catch (error) {
      if (error.code != 'cancelled') {
        debugPrint('$failure ${error.code}: ${error.message}');
        _notice(pdfReadMessage(l10n, error.code) ?? failure);
      }
    } catch (error) {
      final restriction = pdfEditRestriction(l10n, error);
      if (restriction != null) {
        _notice(restriction);
      } else {
        debugPrint('$failure $error');
        _notice(failure);
      }
    } finally {
      if (mounted) setState(() => _fileAction = false);
    }
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _openOutput(PickedDocument copy, {ViewState? position}) async {
    final next = await widget.documents.open(
      _w,
      copy,
      widget.ids,
      restore: false,
      positionFrom: position,
    );
    if (mounted) {
      _set(next);
    } else {
      final added = next.allViews.firstWhere(
        (view) => view.documentKey == copy.documentKey,
      );
      await widget.documents.remove(added, last: true)();
    }
  }

  Future<void> _organize(ViewState view) => _runFileAction(() async {
    if (_readers[view.id]?.isProtected == true) {
      _notice(l10n.protectedPdfMessage);
      return;
    }
    final key = view.documentKey;
    final result = await organizePdf(
      context,
      drafts: widget.documents.services.editDrafts,
      title: widget.documents.title(key),
      documentKey: key,
      access: widget.documents.services.fileAccess,
    );
    if (result == null || !mounted) {
      return;
    }
    final copy = result.copy;
    if (copy != null) {
      final current = _w.allViews.firstWhere(
        (current) => current.id == view.id,
      );
      await _openOutput(
        copy,
        position: current.copyWith(
          page: result.history.mappedPosition(current.page),
        ),
      );
      return;
    }
    await _reloadAfterEdit(key, mapPage: result.history.mappedPosition);
  }, l10n.openOrganizerFailed);

  Future<void> _processPdf(ViewState view, {required bool compress}) =>
      _runFileAction(() async {
        if (_readers[view.id]?.isProtected == true) {
          _notice(l10n.protectedPdfMessage);
          return;
        }
        final key = view.documentKey;
        final result = await processPdf(
          context,
          title: widget.documents.title(key),
          documentKey: key,
          access: widget.documents.services.fileAccess,
          compress: compress,
        );
        if (result == null || !mounted) {
          return;
        }
        final copy = result.copy;
        if (copy != null) {
          await _openOutput(copy, position: compress ? view : null);
        } else {
          await _reloadAfterEdit(key, mapPage: compress ? null : (_) => 0);
        }
      }, compress ? l10n.compressPdfFailed : l10n.processPagesFailed);

  Future<void> _annotate(ViewState view, int page) => _runFileAction(() async {
    if (_readers[view.id]?.isProtected == true) {
      _notice(l10n.protectedPdfMessage);
      return;
    }
    final key = view.documentKey;
    final result = await editAnnotations(
      context,
      drafts: widget.documents.services.editDrafts,
      title: widget.documents.title(key),
      documentKey: key,
      access: widget.documents.services.fileAccess,
      settings: widget.documents.services.settings,
      initialPage: page,
    );
    if (result == null || !mounted) {
      return;
    }
    final copy = result.copy;
    if (copy != null) {
      await _openOutput(copy, position: view.copyWith(page: page));
    } else {
      await _reloadAfterEdit(key);
    }
  }, l10n.saveAnnotationsFailed);

  Future<void> _fillForms(ViewState view, int page) => _runFileAction(() async {
    if (_readers[view.id]?.isProtected == true) {
      _notice(l10n.protectedPdfMessage);
      return;
    }
    final key = view.documentKey;
    final result = await editForms(
      context,
      drafts: widget.documents.services.editDrafts,
      title: widget.documents.title(key),
      documentKey: key,
      access: widget.documents.services.fileAccess,
      settings: widget.documents.services.settings,
      initialPage: page,
    );
    if (result == null || !mounted) {
      return;
    }
    final copy = result.copy;
    if (copy != null) {
      await _openOutput(copy, position: view.copyWith(page: page));
    } else {
      await _reloadAfterEdit(key);
    }
  }, l10n.saveFormFailed);

  Future<void> _reloadAfterEdit(
    String key, {
    int Function(int)? mapPage,
  }) async {
    try {
      final closePrevious = await widget.documents.reload(key, _w.allViews);
      try {
        if (!mounted) {
          return;
        }
        var next = _w;
        for (final current in _w.allViews.where(
          (current) => current.documentKey == key,
        )) {
          _readers.remove(current.id);
          next = next.updateView(
            current.id,
            (current) => current.copyWith(
              page: mapPage?.call(current.page) ?? current.page,
              scrollX: mapPage == null ? null : 0,
              scrollY: mapPage == null ? null : 0,
              hasScrollPosition: mapPage == null ? null : false,
            ),
          );
        }
        _set(next);
        await WidgetsBinding.instance.endOfFrame;
      } finally {
        await closePrevious();
      }
    } catch (error) {
      debugPrint('保存後の再読込: $error');
      _notice(l10n.pdfSavedReloadNeeded);
    }
  }

  Future<void> _merge() => _runFileAction(() async {
    final result = await pickAndMergePdfs(
      context,
      widget.documents.services.fileAccess,
    );
    if (result != null && mounted) await _openOutput(result);
  }, l10n.mergePdfFailed);

  Future<void> _exportImages(_PdfReader reader) => _runFileAction(() async {
    if (!reader._ready) return;
    if (reader.isProtected) {
      _notice(l10n.protectedPdfMessage);
      return;
    }
    await showImageExport(
      context,
      document: reader.controller.document,
      currentPage: reader.page,
    );
  }, l10n.exportImagesFailed);

  Future<void> _recognizeText(ViewState view, _PdfReader reader) =>
      _runFileAction(() async {
        if (!reader._ready || reader.pageCount == 0) return;
        if (reader.isProtected) {
          _notice(l10n.protectedPdfMessage);
          return;
        }
        final copy = await showPdfOcr(
          context,
          access: widget.documents.services.fileAccess,
          documentKey: view.documentKey,
          title: widget.documents.title(view.documentKey),
          currentPage: reader.page,
        );
        if (copy != null && mounted) await _openOutput(copy);
      }, l10n.openOcrFailed);

  Future<void> _export(ViewState view) => _runFileAction(() async {
    final path = await widget.documents.path(view);
    await widget.documents.services.fileAccess.exportPdf(path);
  }, l10n.exportPdfFailed);

  void _positionChanged(ViewState view) {
    if (!mounted || !_w.visibleViewIds.contains(view.id)) return;
    _w = _w.updateView(view.id, (_) => view);
    widget.onChanged(_w);
    widget.documents.schedulePosition(
      view,
      onError: () {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.saveReadingPositionFailed)));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _w.visibleViewIds;
    final focused = _w.groupById(_w.focusedGroupId)?.active;
    final reader = focused == null || !visible.contains(focused.id)
        ? null
        : _readers[focused.id];
    _syncGestureExclusion();
    return PopScope<void>(
      canPop: !_fullScreen && !_fileAction,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullScreen && !_fileAction) _toggleFullScreen();
      },
      child: Scaffold(
        key: _scaffoldKey,
        drawer: _fullScreen ? null : _tabsDrawer(),
        endDrawer: _fullScreen || reader == null || reader.pageCount == 0
            ? null
            : _thumbnailsDrawer(reader),
        // Reader pointer handling opens the menus inside the system edges.
        drawerEnableOpenDragGesture: false,
        endDrawerEnableOpenDragGesture: false,
        body: AbsorbPointer(
          absorbing: _fileAction,
          child: SafeArea(
            top: !_fullScreen,
            bottom: !_fullScreen,
            child: Column(
              children: [
                if (_fileAction) const LinearProgressIndicator(),
                if (!_fullScreen) _topBar(focused, reader),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) => Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: (event) {
                        _readerPointers.add(event.pointer);
                        if (_readerPointers.length > 1) _edgeSwipe = null;
                      },
                      onPointerUp: (event) => _endReaderPointer(event.pointer),
                      onPointerCancel: (event) =>
                          _endReaderPointer(event.pointer),
                      child: Stack(
                        key: _readerArea,
                        children: [
                          Positioned.fill(child: _pane(_w.root, visible)),
                          for (final f in _w.floats)
                            if (!f.minimized)
                              _floating(f, box.biggest, visible),
                          if (_fullScreen)
                            PositionedDirectional(
                              end: 12,
                              bottom: 12,
                              child: SafeArea(
                                child: IconButton.filledTonal(
                                  tooltip: l10n.exitFullScreen,
                                  icon: const Icon(Icons.fullscreen_exit),
                                  onPressed: _fileAction
                                      ? null
                                      : _toggleFullScreen,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _readerPointerMove(PointerMoveEvent event) {
    final gesture = _gesture;
    if (gesture == null || gesture.pointer != event.pointer || gesture.moved) {
      return;
    }
    if ((event.position - gesture.start).distance < 24) return;
    _gesture = (pointer: gesture.pointer, start: gesture.start, moved: true);
    // Keep the bar while the keyboard is up (typing a search) or while a
    // screen reader navigates, which needs the controls in place.
    if (_chromeHidden ||
        MediaQuery.accessibleNavigationOf(context) ||
        MediaQuery.viewInsetsOf(context).bottom > 0) {
      return;
    }
    setState(() => _chromeHidden = true);
  }

  void _readerPointerUp(PointerUpEvent event) {
    final gesture = _gesture;
    _gesture = null;
    if (gesture == null || gesture.pointer != event.pointer) return;
    if (!gesture.moved && _chromeHidden) {
      setState(() => _chromeHidden = false);
    }
  }

  void _edgeSwipeMove(PointerMoveEvent event) {
    final swipe = _edgeSwipe;
    if (swipe != null && swipe.pointer == event.pointer) {
      final delta = event.position - swipe.start;
      if (!_edgeSwipeMoving &&
          event.timeStamp - swipe.time >= kLongPressTimeout) {
        _edgeSwipe = null;
      } else if (delta.distance >= kTouchSlop) {
        _edgeSwipeMoving = true;
        final inward = swipe.fromLeft ? delta.dx : -delta.dx;
        if (inward < delta.dy.abs() * 2 || inward <= 0) {
          _edgeSwipe = null;
        }
      }
    }
  }

  void _edgeSwipeUp(PointerUpEvent event) {
    final swipe = _edgeSwipe;
    if (kDebugMode) {
      debugPrint(
        'EDGEDBG up swipe=$swipe moving=$_edgeSwipeMoving pos=${event.position}',
      );
    }
    if (swipe != null &&
        swipe.pointer == event.pointer &&
        !_fullScreen &&
        !MediaQuery.accessibleNavigationOf(context)) {
      final delta = event.position - swipe.start;
      final inward = swipe.fromLeft ? delta.dx : -delta.dx;
      if (_edgeSwipeMoving && inward >= 48 && inward >= delta.dy.abs() * 2) {
        if (swipe.fromLeft) {
          _scaffoldKey.currentState?.openDrawer();
        } else {
          _scaffoldKey.currentState?.openEndDrawer();
        }
      }
    }
  }

  void _endReaderPointer(int pointer) {
    _readerPointers.remove(pointer);
    if (_edgeSwipe?.pointer == pointer) _edgeSwipe = null;
  }

  /// One row: back, the reader toolbar (overflowing into its menu), the open
  /// document's name (opens the tab list) and the workspace menu.
  Widget _topBar(ViewState? focused, _PdfReader? reader) {
    final hidden = _chromeHidden && !MediaQuery.accessibleNavigationOf(context);
    final bar = Material(
      color: Theme.of(context).colorScheme.surface,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (Navigator.canPop(context)) const BackButton(),
          _tabsButton(focused),
          Expanded(
            child: focused != null && reader != null
                ? ValueListenableBuilder<DisplaySettings>(
                    key: ValueKey(focused.id),
                    valueListenable: widget.display,
                    builder: (_, display, _) =>
                        ValueListenableBuilder<ReaderToolbarLayout>(
                          valueListenable: _toolbarLayout,
                          builder: (_, toolbarLayout, _) => ReaderToolbar(
                            reader: reader,
                            toolbarLayout: toolbarLayout,
                            settings: widget.documents.services.settings,
                            onToolbarLayoutChanged: (layout) {
                              _toolbarLayoutChanged = true;
                              _toolbarLayout.value = layout;
                            },
                            onOrganize: () => _organize(focused),
                            onThumbnails: () =>
                                _scaffoldKey.currentState?.openEndDrawer(),
                            onOcr: () => _recognizeText(focused, reader),
                            onAnnotations: () =>
                                _annotate(focused, reader.page - 1),
                            onForms: () => _fillForms(focused, reader.page - 1),
                            pageLayout: display.pageLayout,
                            onPageLayoutChanged: _setPageLayout,
                            bindingDirection:
                                _bindings[focused.documentKey]?.direction ??
                                display.bindingDirection,
                            onBindingDirectionChanged: (direction) =>
                                _saveDocumentBinding(
                                  focused.documentKey,
                                  direction,
                                ),
                            bookmarks: (
                              repository: widget.documents.services.bookmarks,
                              docKey: focused.documentKey,
                            ),
                            printDocument: reader.isProtected
                                ? PrintDocumentSource(
                                    name: widget.documents.title(
                                      focused.documentKey,
                                    ),
                                    loadBytes: () async =>
                                        throw const PdfPrintException(
                                          PdfPrintFailureReason
                                              .passwordProtected,
                                        ),
                                  )
                                : PrintDocumentSource.fromFileAccess(
                                    fileAccess:
                                        widget.documents.services.fileAccess,
                                    documentKey: focused.documentKey,
                                    name: widget.documents.title(
                                      focused.documentKey,
                                    ),
                                  ),
                            shareDocument: ShareDocumentSource.fromFileAccess(
                              fileAccess: widget.documents.services.fileAccess,
                              documentKey: focused.documentKey,
                              name: normalizeShareFilename(
                                widget.documents.title(focused.documentKey),
                                fallback: l10n.defaultPdfFileName,
                              ),
                              isPasswordProtected: reader.isProtected,
                            ),
                            shareService: PdfShareService(
                              sharer: widget.documents.services.pdfSharer,
                            ),
                          ),
                        ),
                  )
                : const SizedBox(height: 48),
          ),
          _workspaceMenu(focused, reader),
        ],
      ),
    );
    return ClipRect(
      child: AnimatedAlign(
        alignment: Alignment.bottomCenter,
        heightFactor: hidden ? 0 : 1,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        child: IgnorePointer(
          ignoring: hidden,
          child: ExcludeFocus(excluding: hidden, child: bar),
        ),
      ),
    );
  }

  Widget _tabsButton(ViewState? focused) {
    final count = _w.allViews.length;
    final title = focused == null
        ? l10n.noTabs
        : widget.documents.title(focused.documentKey);
    return ConstrainedBox(
      // Phones leave most of the row to the reader toolbar.
      constraints: BoxConstraints(
        maxWidth: math.max(
          72,
          MediaQuery.sizeOf(context).width *
              (MediaQuery.sizeOf(context).width < 600 ? 0.22 : 0.32),
        ),
      ),
      child: Tooltip(
        message: l10n.openTabs(count),
        child: TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: _fileAction
              ? null
              : () => _scaffoldKey.currentState?.openDrawer(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 4),
              Badge.count(count: count, child: const Icon(Icons.tab_outlined)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _workspaceMenu(ViewState? focused, _PdfReader? reader) {
    final active = focused;
    return PopupMenuButton<VoidCallback>(
      enabled: !_fileAction,
      tooltip: l10n.workspaceActions,
      icon: const Icon(Icons.dashboard_customize_outlined),
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        if (active != null) ...[
          PopupMenuItem(
            enabled: _readers[active.id] != null,
            value: () => _organize(active),
            child: Text(l10n.organizePages),
          ),
          PopupMenuItem(
            enabled: _readers[active.id] != null,
            value: () => _processPdf(active, compress: false),
            child: Text(l10n.impositionTitle),
          ),
          PopupMenuItem(
            enabled: _readers[active.id] != null,
            value: () => _processPdf(active, compress: true),
            child: Text(l10n.compressionTitle),
          ),
          if (Uri.tryParse(active.documentKey)?.scheme == 'file')
            PopupMenuItem(
              value: () => _export(active),
              child: Text(l10n.exportPdf),
            ),
          const PopupMenuDivider(),
        ],
        PopupMenuItem(value: _merge, child: Text(l10n.mergePdfs)),
        if (reader != null && reader.pageCount > 0)
          PopupMenuItem(
            value: () => _exportImages(reader),
            child: Text(l10n.exportAsImages),
          ),
        PopupMenuItem(
          value: () => _set(_w.splitFocused(SplitAxis.horizontal, widget.ids)),
          child: Text(l10n.splitSideBySide),
        ),
        PopupMenuItem(
          value: () => _set(_w.splitFocused(SplitAxis.vertical, widget.ids)),
          child: Text(l10n.splitTopAndBottom),
        ),
        PopupMenuItem(
          value: () => _set(_w.addFloating(focused?.documentKey, widget.ids)),
          child: Text(l10n.openFloatingWindow),
        ),
        for (final window in _w.floats.where((window) => window.minimized))
          PopupMenuItem(
            value: () => _set(
              _w
                  .updateFloating(
                    window.group.id,
                    (f) => f.copyWith(minimized: false),
                  )
                  .bringToFront(window.group.id),
            ),
            child: Text(
              l10n.restoreFloatingWindow(
                window.group.active == null
                    ? l10n.emptyWindow
                    : widget.documents.title(window.group.active!.documentKey),
              ),
            ),
          ),
        PopupMenuItem(
          value: _showDisplaySettings,
          child: Text(l10n.displaySettings),
        ),
        PopupMenuItem(value: _toggleFullScreen, child: Text(l10n.fullScreen)),
      ],
    );
  }

  /// Opens PDFs in the window [groupId] (the focused one when null).
  Future<void> _addTabs(String? groupId) => _runFileAction(() async {
    if (groupId != null) _set(_w.copyWith(focusedGroupId: groupId));
    final picked = await widget.documents.services.fileAccess.pickPdfs();
    for (final document in picked) {
      if (!mounted) return;
      await openIncoming(document);
    }
  }, l10n.openPdfFailed);

  void _showGroup(String groupId) {
    if (_w.floats.any((f) => f.group.id == groupId)) {
      _set(
        _w
            .updateFloating(groupId, (f) => f.copyWith(minimized: false))
            .bringToFront(groupId),
      );
    } else {
      _set(_w.copyWith(focusedGroupId: groupId));
    }
  }

  /// Side menu from the left: every tab, grouped per window (pane or floating
  /// window), to switch, open, close or move between windows.
  Widget _tabsDrawer() {
    final groups = _w.allGroups.toList();
    final floating = {for (final f in _w.floats) f.group.id};
    final theme = Theme.of(context);
    return Drawer(
      child: SafeArea(
        // Not a lazy ListView: every row is built, so the shown tab can be
        // scrolled into view when the drawer opens (_RevealOnOpen).
        child: SingleChildScrollView(
          key: const Key('workspace-tabs'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                title: Text(
                  l10n.openTabs(_w.allViews.length),
                  style: theme.textTheme.titleMedium,
                ),
                trailing: groups.length > 1
                    ? null
                    : IconButton(
                        tooltip: l10n.openPdfs,
                        icon: const Icon(Icons.add),
                        onPressed: _fileAction
                            ? null
                            : () {
                                _scaffoldKey.currentState?.closeDrawer();
                                _addTabs(null);
                              },
                      ),
              ),
              for (var gi = 0; gi < groups.length; gi++) ...[
                if (groups.length > 1)
                  ListTile(
                    dense: true,
                    title: Text(
                      [
                        l10n.tabGroupLabel(gi + 1),
                        if (floating.contains(groups[gi].id))
                          l10n.tabWindowFloating,
                        if (groups[gi].id == _w.focusedGroupId)
                          l10n.tabWindowFocused,
                      ].join(' · '),
                      style: theme.textTheme.labelLarge,
                    ),
                    trailing: IconButton(
                      tooltip: l10n.openPdfInWindow(gi + 1),
                      icon: const Icon(Icons.add),
                      onPressed: _fileAction
                          ? null
                          : () {
                              _scaffoldKey.currentState?.closeDrawer();
                              _addTabs(groups[gi].id);
                            },
                    ),
                  ),
                if (groups[gi].tabs.isEmpty)
                  ListTile(enabled: false, title: Text(l10n.noTabs)),
                for (var i = 0; i < groups[gi].tabs.length; i++)
                  _RevealOnOpen(
                    reveal:
                        i == groups[gi].activeIndex &&
                        groups[gi].id == _w.focusedGroupId,
                    child: ListTile(
                      selected: i == groups[gi].activeIndex,
                      leading: Icon(
                        i == groups[gi].activeIndex &&
                                groups[gi].id == _w.focusedGroupId
                            ? Icons.check
                            : Icons.description_outlined,
                      ),
                      title: Text(
                        widget.documents.title(groups[gi].tabs[i].documentKey),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () {
                        final g = groups[gi];
                        _scaffoldKey.currentState?.closeDrawer();
                        _set(_w.activateTab(g.id, i));
                        _showGroup(g.id);
                      },
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (groups.length > 1)
                            PopupMenuButton<String>(
                              tooltip: l10n.moveTab,
                              icon: const Icon(Icons.drive_file_move_outline),
                              onSelected: (target) => _set(
                                _w.moveView(groups[gi].tabs[i].id, target),
                              ),
                              itemBuilder: (_) => [
                                for (var to = 0; to < groups.length; to++)
                                  if (to != gi)
                                    PopupMenuItem(
                                      value: groups[to].id,
                                      child: Text(l10n.moveTabToWindow(to + 1)),
                                    ),
                              ],
                            ),
                          IconButton(
                            tooltip: l10n.closeTab,
                            icon: const Icon(Icons.close),
                            onPressed: () => _close(groups[gi].tabs[i].id),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Side menu from the right: thumbnails of the focused document's pages.
  Widget _thumbnailsDrawer(_PdfReader reader) {
    return Drawer(
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              title: Text(
                l10n.thumbnails,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: reader,
                builder: (_, _) => ReaderThumbnailGrid(
                  reader: reader,
                  onSelected: (page) {
                    _scaffoldKey.currentState?.closeEndDrawer();
                    reader.goToPage(page);
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Observe the document's pointer stream without competing with pdfrx's
  // scale recognizer. Floating panes do not start menu swipes.
  void _startEdgeSwipe(PointerDownEvent event, TabGroup group) {
    _edgeSwipe = null;
    if (kDebugMode) {
      final c = _readers[group.active?.id]?.controller;
      final ok = c?.isReady == true;
      debugPrint(
        'EDGEDBG down kind=${event.kind} ptrs=$_readerPointers '
        'full=$_fullScreen a11y=${MediaQuery.accessibleNavigationOf(context)} '
        'floats=${_w.floats.length} pos=${event.position} '
        'insets=${MediaQuery.of(context).systemGestureInsets} '
        'size=${MediaQuery.of(context).size} box=${(_readerArea.currentContext?.findRenderObject() as RenderBox?)?.size} '
        'ready=${c?.isReady} vis=${ok ? c!.visibleRect : null} '
        'doc=${ok ? c!.documentSize : null} zoom=${ok ? c!.currentZoom : null}',
      );
    }
    // Fingers (and injected events, whose kind is unknown) start menu swipes;
    // a mouse or trackpad drags the document.
    if (event.kind == PointerDeviceKind.mouse ||
        event.kind == PointerDeviceKind.trackpad ||
        _readerPointers.isNotEmpty ||
        _fullScreen ||
        MediaQuery.accessibleNavigationOf(context) ||
        _w.floats.any((f) => f.group.id == group.id)) {
      return;
    }
    final box = _readerArea.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final local = box.globalToLocal(event.position);
    final media = MediaQuery.of(context);
    final insets = media.systemGestureInsets;
    final leftInset = math.max(
      insets.left,
      defaultTargetPlatform == TargetPlatform.iOS ? 20.0 : 0.0,
    );
    if (event.position.dx < leftInset ||
        event.position.dx >= media.size.width - insets.right ||
        event.position.dy < insets.top ||
        event.position.dy >= media.size.height - insets.bottom) {
      return;
    }
    final fromLeft = local.dx < box.size.width / 3;
    if (!fromLeft && local.dx < box.size.width * 2 / 3) return;
    final reader = _readers[group.active?.id];
    if (!fromLeft && (reader == null || reader.pageCount == 0)) return;
    final controller = reader?.controller;
    if (controller != null &&
        controller.isReady &&
        (controller.textSelectionDelegate.hasSelectedText ||
            readerCanPanInward(
              controller.visibleRect,
              controller.documentSize,
              controller.currentZoom,
              fromLeft: fromLeft,
            ))) {
      return;
    }
    if (kDebugMode) debugPrint('EDGEDBG armed fromLeft=$fromLeft');
    _edgeSwipeMoving = false;
    _edgeSwipe = (
      pointer: event.pointer,
      start: event.position,
      time: event.timeStamp,
      fromLeft: fromLeft,
    );
  }

  void _syncGestureExclusion() {
    if (_exclusionCleared ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    _exclusionCleared = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        const OptionalMethodChannel('jp.pdfnoapp.app/reader_system_ui')
            .invokeMethod<void>('setGestureExclusion', const <List<double>>[])
            .catchError(
              (Object error) => debugPrint('gesture exclusion: $error'),
            ),
      );
    });
  }

  Future<void> _setPageLayout(PageLayoutMode mode) async {
    final settings = widget.display.value;
    if (mode == settings.pageLayout) {
      return;
    }
    await _saveDisplaySettings(settings.copyWith(pageLayout: mode));
  }

  Future<void> _setBindingDirection(BindingDirection direction) async {
    final settings = widget.display.value;
    if (direction == settings.bindingDirection) {
      return;
    }
    await _saveDisplaySettings(settings.copyWith(bindingDirection: direction));
  }

  _DocumentBinding _documentBinding(ViewState view, Object? revision) {
    final key = view.documentKey;
    final existing = _bindings[key];
    if (existing != null && existing.revision == revision) {
      return existing;
    }
    final binding = _DocumentBinding(revision);
    _bindings[key] = binding;
    unawaited(
      readDocumentBindingDirection(
        settings: widget.documents.services.settings,
        documentKey: key,
        path: widget.documents.path(view),
        readPdfDirection: widget.readPdfDirection,
      ).then((direction) {
        if (mounted && identical(_bindings[key], binding)) {
          setState(() {
            binding.direction ??= direction;
            binding.loaded = true;
          });
        }
      }),
    );
    return binding;
  }

  Future<void> _saveDocumentBinding(
    String key,
    BindingDirection direction,
  ) async {
    try {
      await widget.documents.services.settings.saveDocumentBindingDirection(
        key,
        direction,
      );
      final binding = _bindings[key];
      if (mounted && binding != null) {
        setState(() => binding.direction = direction);
      }
    } catch (_) {
      _notice(l10n.saveBindingDirectionFailed);
    }
  }

  Future<void> _saveDisplaySettings(DisplaySettings settings) async {
    try {
      await widget.onDisplayChanged(settings);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.saveDisplaySettingsFailed)));
      }
    }
  }

  void _showDisplaySettings() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: ValueListenableBuilder(
          valueListenable: widget.display,
          builder: (context, settings, _) {
            Future<void> save(DisplaySettings next) async {
              try {
                await widget.onDisplayChanged(next);
              } catch (_) {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(l10n.saveDisplaySettingsFailed)),
                );
              }
            }

            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.displaySettings,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(l10n.theme),
                  DropdownButton<AppTheme>(
                    itemHeight: null,
                    isExpanded: true,
                    value: settings.theme,
                    items: [
                      DropdownMenuItem(
                        value: AppTheme.system,
                        child: Text(l10n.systemTheme),
                      ),
                      DropdownMenuItem(
                        value: AppTheme.light,
                        child: Text(l10n.lightTheme),
                      ),
                      DropdownMenuItem(
                        value: AppTheme.dark,
                        child: Text(l10n.darkTheme),
                      ),
                    ],
                    onChanged: (theme) {
                      if (theme != null) save(settings.copyWith(theme: theme));
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.invertPageColors),
                    value: settings.invertPages,
                    onChanged: (invert) =>
                        save(settings.copyWith(invertPages: invert)),
                  ),
                  DropdownButton<PageLayoutMode>(
                    itemHeight: null,
                    isExpanded: true,
                    value: settings.pageLayout,
                    items: [
                      for (final mode in PageLayoutMode.values)
                        DropdownMenuItem(
                          value: mode,
                          child: Text(
                            l10n.pageLayoutSetting(pageLayoutLabel(l10n, mode)),
                          ),
                        ),
                    ],
                    onChanged: (mode) {
                      if (mode != null) {
                        unawaited(_setPageLayout(mode));
                      }
                    },
                  ),
                  DropdownButton<BindingDirection>(
                    itemHeight: null,
                    isExpanded: true,
                    value: settings.bindingDirection,
                    // Disabled in single-page layout: keep the text readable
                    // (WCAG contrast) and say when it applies.
                    disabledHint: Text(
                      l10n.bindingDirectionSpreadHint(
                        bindingDirectionLabel(l10n, settings.bindingDirection),
                      ),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    items: [
                      for (final direction in BindingDirection.values)
                        DropdownMenuItem(
                          value: direction,
                          child: Text(
                            l10n.bindingDirectionSetting(
                              bindingDirectionLabel(l10n, direction),
                            ),
                          ),
                        ),
                    ],
                    onChanged: settings.pageLayout == PageLayoutMode.single
                        ? null
                        : (direction) {
                            if (direction != null) {
                              unawaited(_setBindingDirection(direction));
                            }
                          },
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _pane(PaneNode n, Set<String> visible) => switch (n) {
    TabGroup() => _tabGroup(n, visible),
    Split() => _split(n, visible),
  };

  Widget _split(Split s, Set<String> visible) {
    final horizontal = s.axis == SplitAxis.horizontal;
    return LayoutBuilder(
      builder: (context, box) {
        final total = horizontal ? box.maxWidth : box.maxHeight;
        if (total < 8) return const SizedBox.shrink();
        final minimum = math.min(48.0, total / 2);
        final a = (total * s.ratio).clamp(minimum, total - minimum);
        final divider = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (d) {
            final delta = horizontal ? d.delta.dx : d.delta.dy;
            _set(_w.setSplitRatio(s.id, (a + delta) / total));
          },
          child: Container(
            width: horizontal ? 8 : null,
            height: horizontal ? null : 8,
            color: Theme.of(context).dividerColor,
          ),
        );
        final children = [
          if (!_fullScreen)
            SizedBox(
              width: horizontal ? a - 4 : null,
              height: horizontal ? null : a - 4,
              child: _pane(s.first, visible),
            ),
          divider,
          Expanded(child: _pane(s.second, visible)),
        ];
        return horizontal
            ? Row(children: children)
            : Column(children: children);
      },
    );
  }

  Widget _tabGroup(TabGroup g, Set<String> visible) {
    final focused = g.id == _w.focusedGroupId;
    final active = g.active;
    final revision = active == null
        ? null
        : widget.documents.revision(active.documentKey);
    final binding = active != null && visible.contains(active.id)
        ? _documentBinding(active, revision)
        : null;
    final scheme = Theme.of(context).colorScheme;
    final pane = DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(
          color: focused ? scheme.primary : Colors.transparent,
          width: 2,
        ),
      ),
      child: Column(
        children: [
          Expanded(
            child: active == null || !visible.contains(active.id)
                ? Center(child: Text(l10n.noTabs))
                : binding?.loaded != true
                ? const Center(child: CircularProgressIndicator())
                : Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerMove: _readerPointerMove,
                    onPointerUp: _readerPointerUp,
                    onPointerCancel: (_) => _gesture = null,
                    onPointerDown: (event) {
                      _gesture = (
                        pointer: event.pointer,
                        start: event.position,
                        moved: false,
                      );
                      if (focused) return;
                      _set(
                        _w.floats.any((f) => f.group.id == g.id)
                            ? _w.bringToFront(g.id)
                            : _w.activateTab(g.id, g.activeIndex),
                      );
                    },
                    child: _DocumentView(
                      key: ValueKey((active.id, revision)),
                      revision: revision,
                      view: active,
                      path: widget.documents.path(active),
                      onReviewBackup: widget.onReviewBackup,
                      onRetry: () async {
                        await widget.documents.retry(active);
                        if (mounted) {
                          setState(() => _bindings.remove(active.documentKey));
                        }
                      },
                      password: _passwords.putIfAbsent(
                        active.documentKey,
                        ViewerPassword.new,
                      ),
                      openPdf: widget.openPdf,
                      requestPassword: (incorrect) =>
                          _requestPassword(active, incorrect),
                      display: widget.display,
                      documentBinding: binding?.direction,
                      onPositionChanged: (view) {
                        if (widget.documents.revision(view.documentKey) ==
                            revision) {
                          _positionChanged(view);
                        }
                      },
                      onReady: (reader) {
                        if (widget.documents.revision(active.documentKey) ==
                            revision) {
                          setState(() {
                            _readers[active.id] = reader;
                          });
                        }
                      },
                      onDetach: (reader) {
                        if (identical(_readers[active.id], reader)) {
                          _readers.remove(active.id);
                        }
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => _startEdgeSwipe(event, g),
      onPointerMove: _edgeSwipeMove,
      onPointerUp: _edgeSwipeUp,
      child: pane,
    );
  }

  Widget _floating(FloatingWindow f, Size area, Set<String> visible) {
    final maxX = math.max(0.0, area.width - f.width);
    final maxY = math.max(0.0, area.height - f.height);
    return Positioned(
      key: ValueKey(f.group.id),
      left: f.x.clamp(0, maxX),
      top: f.y.clamp(0, maxY),
      width: math.min(f.width, area.width),
      height: math.min(f.height, area.height),
      child: Material(
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: Theme.of(context).colorScheme.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            Positioned.fill(child: _tabGroup(f.group, visible)),
            if (!_fullScreen)
              PositionedDirectional(
                top: 4,
                end: 4,
                child: Material(
                  color: Theme.of(context).colorScheme.surface
                      .withValues(alpha: 0.85),
                  shape: const StadiumBorder(),
                  elevation: 2,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        onTapDown: (_) => _set(_w.bringToFront(f.group.id)),
                        onPanUpdate: (d) => _set(
                          _w.updateFloating(
                            f.group.id,
                            (fw) => fw.copyWith(
                              x: (fw.x.clamp(0, maxX) + d.delta.dx).clamp(
                                0,
                                maxX,
                              ),
                              y: (fw.y.clamp(0, maxY) + d.delta.dy).clamp(
                                0,
                                maxY,
                              ),
                            ),
                          ),
                        ),
                        child: const SizedBox.square(
                          dimension: 48,
                          child: ExcludeSemantics(
                            child: Icon(Icons.open_with, size: 20),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: l10n.minimizeWindow,
                        iconSize: 20,
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.minimize),
                        onPressed: () {
                          final next = _w.updateFloating(
                            f.group.id,
                            (fw) => fw.copyWith(minimized: true),
                          );
                          final group = next.allGroups.firstWhere(
                            (g) =>
                                g.active != null &&
                                next.visibleViewIds.contains(g.active!.id),
                            orElse: () => next.allGroups.first,
                          );
                          _set(next.copyWith(focusedGroupId: group.id));
                        },
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 表示中のビューだけがコントローラーと描画キャッシュを所有する。
class _DocumentView extends StatefulWidget {
  const _DocumentView({
    super.key,
    required this.view,
    required this.path,
    required this.onRetry,
    required this.onReviewBackup,
    required this.password,
    required this.openPdf,
    required this.requestPassword,
    required this.revision,
    required this.display,
    required this.documentBinding,
    required this.onPositionChanged,
    required this.onReady,
    required this.onDetach,
  });

  final ViewState view;
  final Future<String> path;
  final Future<void> Function() onRetry;
  final Future<void> Function(BuildContext, String)? onReviewBackup;
  final ViewerPassword password;
  final OpenViewerPdf openPdf;
  final Future<String?> Function(bool) requestPassword;
  final Object? revision;
  final ValueListenable<DisplaySettings> display;
  final BindingDirection? documentBinding;
  final ValueChanged<ViewState> onPositionChanged;
  final ValueChanged<_PdfReader> onReady;
  final ValueChanged<_PdfReader> onDetach;

  @override
  State<_DocumentView> createState() => _DocumentViewState();
}

// The shared reference can outlive the viewer that first opened it.
PdfDocumentRef _viewerDocumentRef(
  String path,
  ViewerPassword password,
  Object? revision,
  OpenViewerPdf openPdf,
  Future<String?> Function(bool) requestPassword,
) => PdfDocumentRefByLoader(
  (_) => password.open(path, openPdf: openPdf, prompt: requestPassword),
  key: PdfDocumentRefKey(path, [password, revision]),
);

const _invertedPages = ColorFilter.matrix([
  -1,
  0,
  0,
  0,
  255,
  0,
  -1,
  0,
  0,
  255,
  0,
  0,
  -1,
  0,
  255,
  0,
  0,
  0,
  1,
  0,
]);
const _originalPages = ColorFilter.matrix([
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
]);

class _SpreadPageLayout extends PdfPageLayoutStrategy {
  const _SpreadPageLayout(this.mode, this.bindingDirection);

  static const _gap = 8.0;
  final PageLayoutMode mode;
  final BindingDirection bindingDirection;

  @override
  PdfPageLayout resolve(PdfPageLayoutContext context) {
    final layout = spreadLayout(
      [for (final page in context.pages) Size(page.width, page.height)],
      mode,
      gap: _gap,
      bindingDirection: bindingDirection,
    );
    return PdfPageLayout(
      pageLayouts: layout.pageRects,
      documentSize: layout.documentSize,
      margin: _gap,
      fitMode: PdfFitMode.fit,
      primaryAxis: Axis.vertical,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _SpreadPageLayout &&
      other.mode == mode &&
      other.bindingDirection == bindingDirection;

  @override
  int get hashCode => Object.hash(mode, bindingDirection);
}

final _linkPaint = Paint()
  ..color = Colors.blue.withAlpha(50)
  ..style = PaintingStyle.fill;

/// Tints only links the viewer can follow (a URL or a page destination).
///
/// pdfrx also reports annotations that merely carry a comment, such as
/// highlights and sticky notes, as links. Tinting those paints blue over the
/// annotation's own colour, so a saved yellow highlight looked green.
@visibleForTesting
void paintNavigableLinks(
  Canvas canvas,
  Rect pageRect,
  PdfPage page,
  List<PdfLink> links,
) {
  for (final link in links) {
    if (link.url == null && link.dest == null) continue;
    for (final rect in link.rects) {
      canvas.drawRect(
        rect.toRectInDocument(page: page, pageRect: pageRect),
        _linkPaint,
      );
    }
  }
}

class _DocumentViewState extends State<_DocumentView> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  final _controller = PdfViewerController();
  late final _reader = _PdfReader(_controller, widget.display);
  late final _initialPage = widget.view.page + 1;
  late var _layoutMode = widget.display.value.pageLayout;
  late var _bindingDirection =
      widget.documentBinding ?? widget.display.value.bindingDirection;
  late var _params = _createParams(_layoutMode, _bindingDirection);

  PdfViewerParams _createParams(
    PageLayoutMode mode,
    BindingDirection bindingDirection,
  ) => PdfViewerParams(
    layoutStrategy: mode == PageLayoutMode.single
        ? const SequentialPagesLayout()
        : _SpreadPageLayout(mode, bindingDirection),
    sizeDelegateProvider: mode == PageLayoutMode.single
        ? null
        : PdfViewerSizeDelegateProviderLegacy(
            calculateInitialZoom: (_, _, fit, widthFit) =>
                math.min(fit, widthFit),
          ),
    onViewerReady: _ready,
    onPageChanged: (_) => _queuePosition(),
    errorBannerBuilder: (_, error, _, _) => error is ViewerPasswordCancelled
        ? const SizedBox.shrink()
        : _readError(),
    textSelectionParams: const PdfTextSelectionParams(),
    customizeContextMenuItems: (_, items) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        final label = switch (item.type) {
          ContextMenuButtonType.copy => l10n.copy,
          ContextMenuButtonType.selectAll => l10n.selectAll,
          _ => item.label,
        };
        items[i] = ContextMenuButtonItem(
          onPressed: item.onPressed,
          type: item.type,
          label: label,
        );
      }
    },
    linkHandlerParams: PdfLinkHandlerParams(
      onLinkTap: _openLink,
      customPainter: paintNavigableLinks,
    ),
    pagePaintCallbacks: [_reader.searcher.pageTextMatchPaintCallback],
  );
  PdfDocumentRef? _documentRef;

  // PdfViewer reopens a document after missing fonts load only while it still
  // shows the same PdfDocumentRef instance (refs compare by identity), so the
  // ref is kept across rebuilds and replaced only when its key changes.
  PdfDocumentRef _documentRefFor(String localPath) {
    final ref = _viewerDocumentRef(
      localPath,
      widget.password,
      widget.revision,
      widget.openPdf,
      widget.requestPassword,
    );
    final current = _documentRef;
    if (current != null && current.key == ref.key) return current;
    return _documentRef = ref;
  }

  bool _restoring = true;
  bool _layoutJumpPending = false;
  bool _positionQueued = false;
  ViewState? _lastReported;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_queuePosition);
  }

  @override
  void didUpdateWidget(covariant _DocumentView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final view = widget.view;
    if (identical(view, _lastReported) ||
        (view.page == oldWidget.view.page &&
            view.savedZoom == oldWidget.view.savedZoom)) {
      return;
    }
    _lastReported = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_restoring && identical(view, widget.view)) {
        unawaited(_restore(view, jump: true));
      }
    });
  }

  Future<void> _ready(PdfDocument _, PdfViewerController controller) async {
    await _restore(widget.view);
    if (mounted && controller.isReady) widget.onReady(_reader);
  }

  Future<void> _restore(ViewState view, {bool jump = false}) async {
    if (!_controller.isReady) return;
    _restoring = true;
    try {
      if (jump && _controller.pageCount > 0) {
        await _controller.goToPage(
          pageNumber: view.page + 1,
          duration: Duration.zero,
        );
      }
      final zoom = view.savedZoom;
      if (mounted &&
          _controller.isReady &&
          !jump &&
          zoom != null &&
          zoom.isFinite &&
          zoom > 0 &&
          view.hasScrollPosition &&
          view.page >= 0 &&
          view.page < _controller.layout.pageLayouts.length) {
        final page = _controller.layout.pageLayouts[view.page];
        await _controller.goToPosition(
          documentOffset: page.topLeft + Offset(view.scrollX, view.scrollY),
          zoom: zoom,
        );
        return;
      }
      if (mounted &&
          _controller.isReady &&
          zoom != null &&
          zoom.isFinite &&
          zoom > 0 &&
          (zoom - _controller.currentZoom).abs() > 0.001) {
        await _controller.setZoom(
          _controller.centerPosition,
          zoom,
          duration: Duration.zero,
        );
      }
    } finally {
      _restoring = false;
      _queuePosition();
    }
  }

  void _updateLayout(DisplaySettings display) {
    final mode = display.pageLayout;
    final direction = widget.documentBinding ?? display.bindingDirection;
    if (mode == _layoutMode &&
        (mode == PageLayoutMode.single || direction == _bindingDirection)) {
      return;
    }
    final page = _controller.isReady ? _controller.pageNumber : null;
    _layoutMode = mode;
    _bindingDirection = direction;
    _params = _createParams(mode, direction);
    if (page == null || _layoutJumpPending) {
      return;
    }

    // Relayout happens during the child's build. Ignore position changes
    // reported before the same page has been reached in the new geometry.
    _layoutJumpPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!mounted || !_controller.isReady || _controller.pageCount == 0) {
          return;
        }
        final zoom = _layoutMode == PageLayoutMode.single
            ? _controller.coverScale
            : math.min(
                _controller.alternativeFitScale ?? _controller.coverScale,
                _controller.coverScale,
              );
        await _controller.setZoom(
          _controller.centerPosition,
          zoom,
          duration: Duration.zero,
        );
        if (mounted && _controller.isReady && _controller.pageCount > 0) {
          await _controller.goToPage(pageNumber: page, duration: Duration.zero);
        }
      } finally {
        _layoutJumpPending = false;
        _queuePosition();
      }
    });
  }

  void _queuePosition() {
    if (!mounted || _restoring || _layoutJumpPending || _positionQueued) {
      return;
    }
    _positionQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _positionQueued = false;
      if (!mounted ||
          _restoring ||
          _layoutJumpPending ||
          !_controller.isReady) {
        return;
      }
      final previous = _lastReported ?? widget.view;
      final updated = _reader.capturePosition(previous);
      if (!identical(updated, previous)) {
        _lastReported = updated;
        widget.onPositionChanged(updated);
      }
      _reader.refreshPage();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _openLink(PdfLink link) {
    if (link.dest != null && _controller.isReady) {
      unawaited(_controller.goToDest(link.dest));
      return;
    }
    final url = link.url;
    if (url == null) return;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.externalLink),
        content: SelectableText(url.toString()),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.close),
          ),
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: url.toString()));
              Navigator.pop(context);
            },
            child: Text(l10n.copyLink),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    widget.onDetach(_reader);
    _controller.removeListener(_queuePosition);
    _reader.dispose();
    super.dispose();
  }

  Widget _readError({VoidCallback? onRetry}) {
    final reviewBackup = widget.onReviewBackup;
    final key = widget.view.documentKey;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.loadPdfFailed),
          if (onRetry != null)
            TextButton(onPressed: onRetry, child: Text(l10n.tryAgain)),
          if (reviewBackup != null && Uri.tryParse(key)?.scheme != 'file')
            TextButton(
              onPressed: () => reviewBackup(context, key),
              child: Text(l10n.reviewBackup),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: widget.path,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _readError(onRetry: widget.onRetry);
        }
        final localPath = snapshot.data;
        if (localPath == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return ValueListenableBuilder<DisplaySettings>(
          valueListenable: widget.display,
          builder: (context, display, _) {
            _updateLayout(display);
            return ColorFiltered(
              colorFilter: display.invertPages
                  ? _invertedPages
                  : _originalPages,
              child: PdfViewer(
                _documentRefFor(localPath),
                controller: _controller,
                fontManager: appPdfFontManager,
                initialPageNumber: _initialPage,
                params: _params,
              ),
            );
          },
        );
      },
    );
  }
}

class _PdfReader extends ChangeNotifier implements ReaderActions {
  _PdfReader(this.controller, this.display) {
    searcher.addListener(notifyListeners);
  }

  bool get isProtected => _ready && controller.document.permissions != null;

  final PdfViewerController controller;
  final ValueListenable<DisplaySettings> display;

  ViewState capturePosition(ViewState previous) {
    if (!controller.isReady) return previous;
    final page = controller.pageNumber;
    final zoom = controller.currentZoom;
    if (page == null || !zoom.isFinite || zoom <= 0) return previous;
    final bounds = controller.layout.pageLayouts;
    if (page < 1 || page > bounds.length) return previous;
    final scroll = controller.visibleRect.topLeft - bounds[page - 1].topLeft;
    if (!scroll.isFinite) return previous;
    if (page - 1 == previous.page &&
        previous.savedZoom != null &&
        previous.hasScrollPosition &&
        (zoom - previous.zoom).abs() <= 0.001 &&
        (scroll.dx - previous.scrollX).abs() <= 0.01 &&
        (scroll.dy - previous.scrollY).abs() <= 0.01) {
      return previous;
    }
    return previous.copyWith(
      page: page - 1,
      zoom: zoom,
      scrollX: scroll.dx,
      scrollY: scroll.dy,
      hasScrollPosition: true,
    );
  }

  late final PdfTextSearcher searcher = PdfTextSearcher(
    controller,
    // A text-only ensureVisible can leave the previous page dominant after
    // the search controls close and the viewport grows.
    onNavigateToMatch: (controller, match) async {
      if (controller.pageNumber != match.pageNumber) {
        await controller.goToPage(
          pageNumber: match.pageNumber,
          anchor: PdfPageAnchor.center,
        );
      }
      final index = searcher.currentIndex;
      if (!_ready ||
          index == null ||
          !identical(searcher.matches[index], match)) {
        return;
      }
      final bounds = controller.calcRectForRectInsidePage(
        pageNumber: match.pageNumber,
        rect: match.bounds,
      );
      final visible = controller.visibleRect;
      if (!visible.contains(bounds.topLeft) ||
          !visible.contains(bounds.bottomRight)) {
        await controller.ensureVisible(bounds, margin: 50);
      }
    },
  );
  int _reportedPage = 0;
  int _reportedCount = 0;
  bool _disposed = false;

  bool get _ready => !_disposed && controller.isReady;

  @override
  int get page => _ready ? controller.pageNumber ?? 1 : 1;

  @override
  int get pageCount => _ready ? controller.pageCount : 0;

  void refreshPage() {
    if (_reportedPage == page && _reportedCount == pageCount) return;
    _reportedPage = page;
    _reportedCount = pageCount;
    notifyListeners();
  }

  @override
  Future<void> goToPage(int page) async {
    if (_ready) await controller.goToPage(pageNumber: page);
  }

  @override
  String matchCount(AppLocalizations l10n) {
    final count = searcher.matches.length;
    if (searcher.isSearching) return l10n.searchInProgress(count);
    final index = searcher.currentIndex;
    return index == null
        ? l10n.matchCount(count)
        : l10n.matchOfTotal(index + 1, count);
  }

  @override
  bool get hasMatches => searcher.matches.isNotEmpty;

  @override
  void search(String query) {
    if (!_ready) return;
    if (query.trim().isEmpty) {
      searcher.resetTextSearch();
    } else {
      searcher.startTextSearch(widthInsensitivePattern(query.trim()));
    }
  }

  @override
  Future<void> moveMatch({required bool forward}) async {
    if (!_ready) return;
    if (forward) {
      await searcher.goToNextMatch();
    } else {
      await searcher.goToPrevMatch();
    }
  }

  ReaderOutlineEntry _outlineEntry(PdfOutlineNode node) => ReaderOutlineEntry(
    node.title,
    node.children.map(_outlineEntry).toList(),
    navigate: node.dest == null
        ? null
        : () {
            if (_ready) unawaited(controller.goToDest(node.dest));
          },
  );

  @override
  Future<List<ReaderOutlineEntry>> loadOutline() async {
    if (!_ready) return [];
    final nodes = await controller.useDocument((doc) => doc.loadOutline());
    return nodes?.map(_outlineEntry).toList() ?? [];
  }

  @override
  Widget thumbnail(int page) {
    if (!_ready) return const SizedBox.shrink();
    final preview = PdfPageView(
      document: controller.document,
      pageNumber: page,
      maximumDpi: 36,
    );
    return display.value.invertPages
        ? ColorFiltered(colorFilter: _invertedPages, child: preview)
        : preview;
  }

  @override
  void dispose() {
    _disposed = true;
    searcher.dispose();
    super.dispose();
  }
}

/// Whether the document can still follow an inward finger movement.
@visibleForTesting
bool readerCanPanInward(
  Rect visible,
  Size document,
  double zoom, {
  required bool fromLeft,
  double margin = 8, // the reader layout's page margin (_gap)
}) {
  // The layout margin around the pages is part of the document size but is
  // not content worth panning to (at fit width the page fills the view while
  // the margins stay outside it). Allow it and one pixel of rounding error.
  final tolerance = margin + 1 / zoom;
  if (visible.width >= document.width - margin - tolerance) return false;
  return fromLeft
      ? visible.left > tolerance
      : visible.right < document.width - tolerance;
}

/// Scrolls the tab list so the shown tab is in view when the drawer opens
/// (the drawer's list is built fresh each time it opens).
class _RevealOnOpen extends StatefulWidget {
  const _RevealOnOpen({required this.reveal, required this.child});

  final bool reveal;
  final Widget child;

  @override
  State<_RevealOnOpen> createState() => _RevealOnOpenState();
}

class _RevealOnOpenState extends State<_RevealOnOpen> {
  @override
  void initState() {
    super.initState();
    if (!widget.reveal) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0.4,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
