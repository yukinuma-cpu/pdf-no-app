import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ads/ad_gateway.dart';
import '../ads/ads_controller.dart';
import '../app_services.dart';
import '../conversion/blank_pdf_dialog.dart';
import '../conversion/image_pdf_page.dart';
import '../documents/workspace_documents.dart';
import '../editor/page_edit_flow.dart';
import '../history/history_page.dart';
import '../history/history_repository.dart';
import '../home/home_customize_page.dart';
import '../home/home_layout.dart';
import '../home/settings_store.dart';
import '../platform/file_access.dart';
import '../purchase/purchase_page.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_store.dart';
import 'pdf_password.dart';
import 'workspace_view.dart';

class PdfNoApp extends StatefulWidget {
  const PdfNoApp({super.key, required this.services});

  final AppServices services;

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
        title: 'PDFのアプリ',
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
  });

  final AppServices services;
  final ValueNotifier<DisplaySettings> display;
  final Future<void> Function(DisplaySettings) onDisplayChanged;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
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
  late Future<HomeLayout> _layout;
  late Future<List<RecentDocument>> _recent;
  bool _opening = false;

  HistoryRepository get _history => widget.services.history;

  @override
  void initState() {
    super.initState();
    _layout = widget.services.settings.loadHomeLayout();
    _recent = _history.recentDocuments(limit: 8);
    final store = widget.services.workspaceStore;
    if (store != null) {
      _autosave = WorkspaceAutosave(
        store: store,
        onError: (error) => debugPrint('workspace save: $error'),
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
      return;
    }
    var autoRestore = false;
    try {
      autoRestore = await widget.services.settings.loadAutoRestoreWorkspace();
    } catch (error) {
      debugPrint('workspace startup setting: $error');
    }
    if (!mounted) return;
    final result = await _documents.restore(snapshot);
    if (!mounted) {
      _releaseViews(result.workspace);
      return;
    }
    _restoredIds
      ..addAll(result.workspace.nodeIds)
      ..addAll(result.workspace.allViews.map((view) => view.id));
    setState(() {
      _workspace = result.workspace;
      _restoring = false;
      _canResume = _workspace.allViews.isNotEmpty;
      _recent = _history.recentDocuments(limit: 8);
    });
    if (result.unavailable.isNotEmpty) {
      _saveWorkspace();
      _notice(
        '${result.unavailable.length} 件の文書を開けませんでした。\n'
        '${result.unavailable.join('、')}',
      );
    }
    if (autoRestore && _canResume) await _showWorkspace();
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
  }

  @override
  void dispose() {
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
        _notice('白紙のPDFを作成できませんでした。');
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
      if (error.code != 'cancelled') _notice('PDFを結合できませんでした。');
      return [];
    } catch (error) {
      debugPrint('PDFの結合: $error');
      _notice('PDFを結合できませんでした。');
      return [];
    }
  }, restore: false);

  Future<void> _reopen(PickedDocument document) =>
      _open(() async => [document], restore: true);

  Future<void> _open(
    Future<List<PickedDocument>> Function() selection, {
    required bool restore,
  }) async {
    if (_opening || _restoring) return;
    setState(() => _opening = true);
    try {
      var opened = false;
      for (final document in await selection()) {
        if (!mounted) return;
        try {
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
        } on PlatformException catch (error) {
          _fileError(error);
        } catch (_) {
          _notice('PDFを開けませんでした。');
        }
      }
      if (opened && mounted) await _showWorkspace();
    } on PlatformException catch (error) {
      _fileError(error);
    } catch (_) {
      _notice('PDFを開けませんでした。');
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        _refreshRecent();
      }
    }
  }

  void _fileError(PlatformException error) {
    switch (error.code) {
      case 'cancelled':
        return;
      case 'permission_lost':
      case 'not_found':
        _notice('ファイルにアクセスできません。PDFを選び直してください。', retry: true);
      default:
        _notice('PDFを開けませんでした。');
    }
  }

  void _notice(String text, {bool retry = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        action: retry
            ? SnackBarAction(
                label: '選び直す',
                onPressed: () => _pick(multiple: false, restore: true),
              )
            : null,
      ),
    );
  }

  Future<void> _showWorkspace() async {
    setState(() => _canResume = false);
    await _documents.recordRestored(_workspace);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WorkspacePage(
          initial: _workspace,
          ids: _ids,
          documents: _documents,
          display: widget.display,
          onDisplayChanged: widget.onDisplayChanged,
          onChanged: _workspaceChanged,
          passwords: _passwords,
        ),
      ),
    );
    _refreshRecent();
  }

  Future<void> _showHistory({int tab = 0, bool favorites = false}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HistoryPage(
          services: widget.services,
          initialTab: tab,
          initialFavoritesOnly: favorites,
          onOpen: _reopen,
        ),
      ),
    );
    _refreshRecent();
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
      if (mounted) _notice('広告のプライバシー設定を開けませんでした。');
    }
  }

  void _showLicenses() => showLicensePage(
    context: context,
    applicationName: 'PDFのアプリ',
    applicationLegalese: 'Apache License 2.0\n「PDFのアプリ」の名称・ロゴ・アイコンは商標方針に従います。',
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
      _notice('ホームの設定を読み込めませんでした。');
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
      _notice('お気に入りを更新できませんでした。');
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
      0 => '今日',
      1 => '昨日',
      >= 2 && < 7 => '$days日前',
      _ => '${date.year}年${date.month}月${date.day}日',
    };
  }

  Widget _recentFiles() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('最近のファイル', style: Theme.of(context).textTheme.titleLarge),
        FutureBuilder(
          future: _recent,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return TextButton(
                onPressed: _refreshRecent,
                child: const Text('最近のファイルを再読み込み'),
              );
            }
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final documents = snapshot.data!;
            if (documents.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('最近開いたPDFはありません'),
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
                      tooltip: document.favorite ? 'お気に入りを解除' : 'お気に入りに追加',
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
    HomeItemType.openFiles => FilledButton.icon(
      key: const Key('open-files'),
      onPressed: _opening || _restoring ? null : _pick,
      icon: const Icon(Icons.folder_open),
      label: const Text('PDFを開く（複数選択可）'),
    ),
    HomeItemType.recentFiles => _recentFiles(),
    HomeItemType.favorites => OutlinedButton.icon(
      onPressed: _restoring ? null : () => _showHistory(favorites: true),
      icon: const Icon(Icons.star_border),
      label: const Text('お気に入り'),
    ),
    HomeItemType.historyTimeline => OutlinedButton(
      onPressed: _restoring ? null : _showHistory,
      child: const Text('履歴のタイムライン'),
    ),
    HomeItemType.historyCalendar => OutlinedButton(
      onPressed: _restoring ? null : () => _showHistory(tab: 1),
      child: const Text('履歴のカレンダー'),
    ),
    _ => const SizedBox.shrink(),
  };

  @override
  Widget build(BuildContext context) {
    final count = _workspace.allViews.length;
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          HomeAdSlot(controller: widget.services.ads),
          Expanded(
            child: Scaffold(
              appBar: AppBar(
                title: const Text('PDFのアプリ'),
                actions: [
                  IconButton(
                    tooltip: 'PDFを結合',
                    icon: const Icon(Icons.merge_type),
                    onPressed: _opening || _restoring ? null : _merge,
                  ),
                  if (widget.services.fileAccess
                      case final ImagePickerApi picker)
                    IconButton(
                      tooltip: '画像から PDF を作成',
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                      onPressed: _opening || _restoring
                          ? null
                          : () => _createImagePdf(picker),
                    ),
                  IconButton(
                    tooltip: '白紙の PDF を作成',
                    icon: const Icon(Icons.note_add_outlined),
                    onPressed: _opening || _restoring ? null : _createBlankPdf,
                  ),
                  IconButton(
                    tooltip: '履歴',
                    onPressed: _restoring ? null : _showHistory,
                    icon: const Icon(Icons.history),
                  ),
                  IconButton(
                    tooltip: '広告を削除・応援',
                    onPressed: _restoring
                        ? null
                        : () => unawaited(_openPurchases()),
                    icon: const Icon(Icons.favorite_border),
                  ),
                  IconButton(
                    tooltip: 'ホームをカスタマイズ',
                    onPressed: _restoring ? null : _customize,
                    icon: const Icon(Icons.tune),
                  ),
                  IconButton(
                    tooltip: 'ライセンス',
                    onPressed: _restoring ? null : _showLicenses,
                    icon: const Icon(Icons.info_outline),
                  ),
                ],
              ),
              body: Column(
                children: [
                  Expanded(
                    child: SafeArea(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: FutureBuilder<HomeLayout>(
                            future: _layout,
                            builder: (context, snapshot) => ListView(
                              padding: const EdgeInsets.all(16),
                              children: [
                                if (count > 0)
                                  OutlinedButton.icon(
                                    onPressed: _opening ? null : _showWorkspace,
                                    icon: const Icon(Icons.tab),
                                    label: Text(
                                      _canResume
                                          ? '続きから（$count タブ）'
                                          : 'ワークスペースに戻る（$count タブ）',
                                    ),
                                  ),
                                for (final item
                                    in (snapshot.data ?? HomeLayout.defaults)
                                        .items
                                        .where(homeItemLabels.containsKey))
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: _item(item),
                                  ),
                                if (widget.services.ads case final ads?)
                                  ValueListenableBuilder<bool>(
                                    valueListenable: ads.privacyOptionsRequired,
                                    builder: (context, required, _) =>
                                        ValueListenableBuilder<bool>(
                                          valueListenable:
                                              ads.purchases.adsRemoved,
                                          builder: (context, removed, _) =>
                                              required && !removed
                                              ? TextButton.icon(
                                                  onPressed: () => unawaited(
                                                    _showAdPrivacyOptions(ads),
                                                  ),
                                                  icon: const Icon(
                                                    Icons.privacy_tip_outlined,
                                                  ),
                                                  label: const Text(
                                                    '広告のプライバシー設定',
                                                  ),
                                                )
                                              : const SizedBox.shrink(),
                                        ),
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
          ),
        ],
      ),
    );
  }
}

/// ホーム専用。カスタマイズ対象のホーム項目とは独立して配置する。
class HomeAdSlot extends StatelessWidget {
  const HomeAdSlot({super.key, required this.controller});

  final AdsController? controller;

  @override
  Widget build(BuildContext context) {
    final ads = controller;
    if (ads == null) return const SizedBox.shrink();
    return ValueListenableBuilder<bool>(
      valueListenable: ads.purchases.adsRemoved,
      builder: (context, removed, _) {
        if (removed) return const SizedBox.shrink();
        return _HomeAdSlotGate(controller: ads);
      },
    );
  }
}

class _HomeAdSlotGate extends StatefulWidget {
  const _HomeAdSlotGate({required this.controller});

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
    required this.initialReservedHeight,
    required this.onReservedHeightChanged,
  });

  final AdsController controller;
  final int width;
  final int initialReservedHeight;
  final ValueChanged<int> onReservedHeightChanged;

  @override
  State<_HomeAdBanner> createState() => _HomeAdBannerState();
}

class _HomeAdBannerState extends State<_HomeAdBanner> {
  late int _reservedHeight = widget.initialReservedHeight;
  LoadedAdBanner? _banner;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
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
      final banner = _banner;
      if (banner != null) {
        setState(() => _banner = null);
        banner.dispose();
      }
      return;
    }
    unawaited(_loadBanner());
  }

  Future<void> _loadBanner() async {
    if (_loading ||
        _reservedHeight <= 0 ||
        !widget.controller.adsReady.value ||
        !widget.controller.canRequestAds.value) {
      return;
    }
    _loading = true;
    try {
      final banner = await widget.controller.loadAdaptiveBanner(widget.width);
      if (!mounted ||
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
    }
  }

  @override
  void dispose() {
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
            child: banner == null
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
