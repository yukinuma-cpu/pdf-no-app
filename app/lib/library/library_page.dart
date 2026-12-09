import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../platform/file_access.dart';
import 'library_store.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.fileAccess, this.store});

  final FileAccessApi fileAccess;
  final LibraryStore? store;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

enum _EntryAction { rename, duplicate, move, delete }

class _LibraryPageState extends State<LibraryPage> {
  late final Future<LibraryStore> _store = _loadStore();
  final _selection = <String>{};
  var _folder = '';
  var _sort = LibrarySort.name;
  var _entries = <LibraryEntry>[];
  var _busy = true;
  var _loadFailed = false;

  Future<LibraryStore> _loadStore() async {
    if (widget.store case final store?) return store;
    final documents = await getApplicationDocumentsDirectory();
    return LibraryStore(
      IoLibraryFileSystem(Directory('${documents.path}/ライブラリ')),
    );
  }

  @override
  void initState() {
    super.initState();
    _browse('');
  }

  Future<void> _run(Future<void> Function(LibraryStore store) action) async {
    setState(() => _busy = true);
    try {
      await action(await _store);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is LibraryException
                  ? error.message
                  : 'ライブラリの操作を完了できませんでした。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh(LibraryStore store, String folder) async {
    try {
      final entries = await store.list(folder, _sort);
      if (!mounted) return;
      setState(() {
        _folder = folder;
        _entries = entries;
        _selection.clear();
        _loadFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
      rethrow;
    }
  }

  Future<void> _browse(String folder) =>
      _run((store) => _refresh(store, folder));

  void _toggle(String path) {
    setState(() {
      if (!_selection.add(path)) _selection.remove(path);
    });
  }

  Future<void> _editName([LibraryEntry? entry]) => _run((store) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => _NameDialog(
        title: entry == null ? 'フォルダを作成' : '名前を変更',
        initial: entry?.name ?? '',
        save: (name) => entry == null
            ? store.createFolder(_folder, name)
            : store.rename(entry.path, name),
      ),
    );
    await _refresh(store, _folder);
  });

  Future<void> _import() => _run((store) async {
    final access = widget.fileAccess;
    final List<PickedDocument> picked;
    try {
      picked = await access.pickPdfs(multiple: false);
    } on PlatformException catch (error) {
      if (error.code == 'cancelled') return;
      rethrow;
    }
    if (picked.isEmpty || !mounted) return;
    final document = picked.single;
    final opened = await access.openForRead(document.documentKey);
    try {
      await store.importPdf(opened.path, _folder, document.displayName);
    } finally {
      try {
        await access.close(opened.handleId);
      } finally {
        await _refresh(store, _folder);
      }
    }
  });

  Future<void> _open(LibraryEntry entry) => _run((store) async {
    final path = await store.pdfPath(entry.path);
    if (!mounted) return;
    final document = PickedDocument(
      documentKey: Uri.file(path).toString(),
      displayName: entry.name,
    );
    Navigator.pop(context, document);
  });

  Future<void> _move(List<String> paths) => _run((store) async {
    if (!mounted) return;
    final destination = await showDialog<String>(
      context: context,
      builder: (_) => _MoveDialog(store: store, paths: paths, source: _folder),
    );
    if (destination == null) return;
    try {
      await store.move(paths, destination);
    } finally {
      await _refresh(store, _folder);
    }
  });

  Future<void> _delete(List<String> paths) => _run((store) async {
    final count = await store.countForDeletion(paths);
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('選択した項目を削除しますか？'),
        content: Text('フォルダの中身を含む $count 件を完全に削除します。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('削除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await store.delete(paths, confirmedCount: count);
    } finally {
      await _refresh(store, _folder);
    }
  });

  @override
  Widget build(BuildContext context) {
    final selecting = _selection.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        leading: selecting
            ? IconButton(
                tooltip: '選択を解除',
                onPressed: _busy ? null : () => setState(_selection.clear),
                icon: const Icon(Icons.close),
              )
            : null,
        title: Text(selecting ? '${_selection.length} 件を選択' : 'ライブラリ'),
        actions: selecting
            ? [
                IconButton(
                  tooltip: '選択した項目を移動',
                  onPressed: _busy ? null : () => _move(_selection.toList()),
                  icon: const Icon(Icons.drive_file_move_outline),
                ),
                IconButton(
                  tooltip: '選択した項目を削除',
                  onPressed: _busy ? null : () => _delete(_selection.toList()),
                  icon: const Icon(Icons.delete_outline),
                ),
              ]
            : [
                IconButton(
                  tooltip: 'ライブラリに保存（コピー）',
                  onPressed: _busy || _loadFailed ? null : _import,
                  icon: const Icon(Icons.file_download_outlined),
                ),
                PopupMenuButton<LibrarySort>(
                  tooltip: '並べ替え',
                  enabled: !_busy && !_loadFailed,
                  initialValue: _sort,
                  icon: const Icon(Icons.sort),
                  onSelected: (sort) {
                    _sort = sort;
                    _browse(_folder);
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: LibrarySort.name, child: Text('名前')),
                    PopupMenuItem(
                      value: LibrarySort.modified,
                      child: Text('更新日時'),
                    ),
                  ],
                ),
              ],
      ),
      floatingActionButton: selecting || _loadFailed
          ? null
          : FloatingActionButton(
              tooltip: 'フォルダを作成',
              onPressed: _busy ? null : () => _editName(),
              child: const Icon(Icons.create_new_folder_outlined),
            ),
      body: SafeArea(
        child: Column(
          children: [
            _Breadcrumbs(
              folder: _folder,
              onBrowse: _busy || selecting ? null : _browse,
            ),
            if (_busy && ModalRoute.isCurrentOf(context) != false)
              const LinearProgressIndicator(),
            if (_loadFailed)
              TextButton(
                onPressed: _busy ? null : () => _browse(_folder),
                child: const Text('一覧を再読み込み'),
              )
            else if (_entries.isEmpty && !_busy)
              const Expanded(child: Center(child: Text('このフォルダは空です')))
            else
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 88),
                  itemCount: _entries.length,
                  itemBuilder: (context, index) =>
                      _tile(_entries[index], selecting),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _tile(LibraryEntry entry, bool selecting) {
    final selected = _selection.contains(entry.path);
    return ListTile(
      key: ValueKey(entry.path),
      enabled: !_busy,
      selected: selected,
      leading: Icon(
        selecting
            ? (selected ? Icons.check_box : Icons.check_box_outline_blank)
            : (entry.isFolder
                  ? Icons.folder_outlined
                  : Icons.picture_as_pdf_outlined),
      ),
      title: Text(entry.name),
      subtitle: Text(
        MaterialLocalizations.of(context)
            .formatMediumDate(entry.modified.toLocal()),
      ),
      onLongPress: _busy ? null : () => _toggle(entry.path),
      onTap: _busy
          ? null
          : () {
              if (_selection.isNotEmpty) {
                _toggle(entry.path);
              } else if (entry.isFolder) {
                _browse(entry.path);
              } else {
                _open(entry);
              }
            },
      trailing: selecting
          ? null
          : PopupMenuButton<_EntryAction>(
              tooltip: '${entry.name}の操作',
              enabled: !_busy,
              onSelected: (action) => _act(entry, action),
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: _EntryAction.rename,
                  child: Text('名前を変更'),
                ),
                if (!entry.isFolder)
                  const PopupMenuItem(
                    value: _EntryAction.duplicate,
                    child: Text('複製'),
                  ),
                const PopupMenuItem(
                  value: _EntryAction.move,
                  child: Text('移動'),
                ),
                const PopupMenuItem(
                  value: _EntryAction.delete,
                  child: Text('削除'),
                ),
              ],
            ),
    );
  }

  Future<void> _act(LibraryEntry entry, _EntryAction action) =>
      switch (action) {
        _EntryAction.rename => _editName(entry),
        _EntryAction.duplicate => _run((store) async {
          await store.duplicate(entry.path);
          await _refresh(store, _folder);
        }),
        _EntryAction.move => _move([entry.path]),
        _EntryAction.delete => _delete([entry.path]),
      };
}

class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({required this.folder, required this.onBrowse});

  final String folder;
  final ValueChanged<String>? onBrowse;

  @override
  Widget build(BuildContext context) {
    final segments = folder.isEmpty ? <String>[] : folder.split('/');
    return SizedBox(
      width: double.infinity,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            TextButton(
              onPressed: folder.isEmpty || onBrowse == null
                  ? null
                  : () => onBrowse!(''),
              child: const Text('ライブラリ'),
            ),
            for (final (index, name) in segments.indexed) ...[
              const Icon(Icons.chevron_right, size: 16),
              TextButton(
                onPressed: index == segments.length - 1 || onBrowse == null
                    ? null
                    : () => onBrowse!(segments.take(index + 1).join('/')),
                child: Text(name),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.initial,
    required this.save,
  });

  final String title;
  final String initial;
  final Future<void> Function(String) save;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);
  String? _error;
  bool _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.save(_name.text);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is LibraryException ? error.message : '名前を保存できませんでした。';
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _name,
        enabled: !_saving,
        autofocus: true,
        decoration: InputDecoration(labelText: '名前', errorText: _error),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('キャンセル'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('保存'),
        ),
      ],
    ),
  );
}

class _MoveDialog extends StatefulWidget {
  const _MoveDialog({
    required this.store,
    required this.paths,
    required this.source,
  });

  final LibraryStore store;
  final List<String> paths;
  final String source;

  @override
  State<_MoveDialog> createState() => _MoveDialogState();
}

class _MoveDialogState extends State<_MoveDialog> {
  var _folder = '';
  late var _entries = widget.store.list(_folder, LibrarySort.name);

  void _browse(String path) => setState(() {
    _folder = path;
    _entries = widget.store.list(path, LibrarySort.name);
  });

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('移動先を選択'),
    content: SizedBox(
      width: 420,
      height: 240,
      child: Column(
        children: [
          _Breadcrumbs(folder: _folder, onBrowse: _browse),
          Expanded(
            child: FutureBuilder(
              future: _entries,
              builder: (context, snapshot) {
                if (snapshot.hasError) return const Text('移動先を開けませんでした。');
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                final folders = snapshot.data!
                    .where(
                      (entry) =>
                          entry.isFolder && !widget.paths.contains(entry.path),
                    )
                    .toList();
                return ListView.builder(
                  itemCount: folders.length,
                  itemBuilder: (context, index) {
                    final folder = folders[index];
                    return ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(folder.name),
                      onTap: () => _browse(folder.path),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('キャンセル'),
      ),
      FilledButton(
        onPressed: _folder == widget.source
            ? null
            : () => Navigator.pop(context, _folder),
        child: const Text('ここに移動'),
      ),
    ],
  );
}
