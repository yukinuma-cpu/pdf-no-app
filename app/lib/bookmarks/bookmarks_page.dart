import 'package:material_ui/material_ui.dart';

import 'bookmark_dialog.dart';
import 'bookmark_repository.dart';

enum _Action { rename, delete }

class BookmarksPage extends StatefulWidget {
  const BookmarksPage({
    super.key,
    required this.repository,
    required this.onOpen,
    this.docKey,
  });

  final BookmarkRepository repository;

  /// Opens the document and navigates to the one-based bookmark page.
  final Future<void> Function(Bookmark bookmark) onOpen;

  /// When supplied, shows only bookmarks for this document.
  final String? docKey;

  @override
  State<BookmarksPage> createState() => _BookmarksPageState();
}

class _BookmarksPageState extends State<BookmarksPage> {
  late Future<List<Bookmark>> _rows = _list();
  bool _busy = false;

  Future<List<Bookmark>> _list() async =>
      widget.repository.list(docKey: widget.docKey);

  @override
  void didUpdateWidget(BookmarksPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.docKey != widget.docKey ||
        oldWidget.repository != widget.repository) {
      _rows = _list();
    }
  }

  Future<void> _run(Future<void> Function() action, String error) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(Bookmark bookmark, _Action action) => _run(() async {
    final repository = widget.repository;
    switch (action) {
      case _Action.rename:
        final renamed = await showRenameBookmarkDialog(
          context: context,
          repository: repository,
          bookmark: bookmark,
        );
        if (renamed != true) return;
      case _Action.delete:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('しおりを削除しますか？'),
            content: Text(bookmark.name),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('キャンセル'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('削除'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        await repository.delete(id: bookmark.id);
    }
    if (mounted) {
      setState(() {
        _rows = _list();
      });
    }
  }, 'しおりを更新できませんでした。');

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('しおり')),
    body: SafeArea(
      child: FutureBuilder<List<Bookmark>>(
        key: ValueKey((widget.repository, widget.docKey)),
        future: _rows,
        builder: (context, snapshot) {
          if (!snapshot.hasData &&
              snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: TextButton(
                onPressed: () => setState(() {
                  _rows = _list();
                }),
                child: const Text('しおりを再読み込み'),
              ),
            );
          }
          final rows = snapshot.data ?? const <Bookmark>[];
          if (rows.isEmpty) {
            return const Center(child: Text('しおりがありません'));
          }
          return ListView.builder(
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final bookmark = rows[index];
              final page = 'p.${bookmark.page}';
              final displayName = bookmark.displayName;
              final doc = displayName == null || displayName.trim().isEmpty
                  ? '名前のないファイル'
                  : displayName;
              return ListTile(
                key: ValueKey(bookmark.id),
                title: Text(bookmark.name),
                subtitle: Text(
                  widget.docKey == null ? '$doc · $page' : page,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: _busy
                    ? null
                    : () => _run(
                        () => widget.onOpen(bookmark),
                        'しおりのページを開けませんでした。',
                      ),
                trailing: PopupMenuButton<_Action>(
                  tooltip: 'しおりの操作',
                  enabled: !_busy,
                  onSelected: (action) => _edit(bookmark, action),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: _Action.rename, child: Text('名前を変更')),
                    PopupMenuItem(value: _Action.delete, child: Text('削除')),
                  ],
                ),
              );
            },
          );
        },
      ),
    ),
  );
}
