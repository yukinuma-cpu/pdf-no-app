import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../documents/workspace_documents.dart';
import '../history/history_page.dart';
import '../history/history_repository.dart';
import '../home/home_customize_page.dart';
import '../home/home_layout.dart';
import '../home/settings_store.dart';
import '../platform/file_access.dart';
import '../workspace/workspace.dart';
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

class _HomePageState extends State<HomePage> {
  final IdGen _ids = counterIdGen('id');
  late Workspace _workspace = Workspace.empty(_ids);
  late final _documents = WorkspaceDocuments(widget.services);
  late Future<HomeLayout> _layout;
  late Future<List<RecentDocument>> _recent;
  bool _opening = false;

  HistoryRepository get _history => widget.services.history;

  @override
  void initState() {
    super.initState();
    _layout = widget.services.settings.loadHomeLayout();
    _recent = _history.recentDocuments(limit: 8);
  }

  @override
  void dispose() {
    final keys = <String>{};
    for (final view in _workspace.allViews.toList().reversed) {
      final cleanup = _documents.remove(view, last: keys.add(view.documentKey));
      unawaited(cleanup().catchError((Object _) {}));
    }
    super.dispose();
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

  Future<void> _reopen(PickedDocument document) =>
      _open(() async => [document], restore: true);

  Future<void> _open(
    Future<List<PickedDocument>> Function() selection, {
    required bool restore,
  }) async {
    if (_opening) return;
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
          _workspace = next;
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
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WorkspacePage(
          initial: _workspace,
          ids: _ids,
          documents: _documents,
          display: widget.display,
          onDisplayChanged: widget.onDisplayChanged,
          onChanged: (workspace) => _workspace = workspace,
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

  Future<void> _customize() async {
    try {
      final layout = await _layout;
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => HomeCustomizePage(
            initial: layout,
            settings: widget.services.settings,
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
      onPressed: _opening ? null : _pick,
      icon: const Icon(Icons.folder_open),
      label: const Text('PDFを開く（複数選択可）'),
    ),
    HomeItemType.recentFiles => _recentFiles(),
    HomeItemType.favorites => OutlinedButton.icon(
      onPressed: () => _showHistory(favorites: true),
      icon: const Icon(Icons.star_border),
      label: const Text('お気に入り'),
    ),
    HomeItemType.historyTimeline => OutlinedButton(
      onPressed: _showHistory,
      child: const Text('履歴のタイムライン'),
    ),
    HomeItemType.historyCalendar => OutlinedButton(
      onPressed: () => _showHistory(tab: 1),
      child: const Text('履歴のカレンダー'),
    ),
    _ => const SizedBox.shrink(),
  };

  @override
  Widget build(BuildContext context) {
    final count = _workspace.allViews.length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('PDFのアプリ'),
        actions: [
          IconButton(
            tooltip: '履歴',
            onPressed: _showHistory,
            icon: const Icon(Icons.history),
          ),
          IconButton(
            tooltip: 'ホームをカスタマイズ',
            onPressed: _customize,
            icon: const Icon(Icons.tune),
          ),
          IconButton(
            tooltip: 'ライセンス',
            onPressed: () => showLicensePage(
              context: context,
              applicationName: 'PDFのアプリ',
              applicationLegalese:
                  'Apache License 2.0\n「PDFのアプリ」の名称・ロゴ・アイコンは商標方針に従います。',
            ),
            icon: const Icon(Icons.info_outline),
          ),
        ],
      ),
      bottomNavigationBar: const HomeAdSlot(),
      body: SafeArea(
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
                      label: Text('ワークスペースに戻る（$count タブ）'),
                    ),
                  for (final item
                      in (snapshot.data ?? HomeLayout.defaults).items.where(
                        homeItemLabels.containsKey,
                      ))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _item(item),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// R1 のホーム専用広告枠。実装時もホーム項目の並べ替えから独立させる。
class HomeAdSlot extends StatelessWidget {
  const HomeAdSlot({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
