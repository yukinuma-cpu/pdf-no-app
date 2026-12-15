import 'dart:io';

import 'package:intl/intl.dart';

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n/app_localizations.dart';
import '../platform/file_access.dart';
import 'library_store.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.fileAccess,
    this.store,
    this.loadStore,
    this.onRelocated,
  });

  final FileAccessApi fileAccess;
  final LibraryStore? store;
  final Future<LibraryStore> Function()? loadStore;
  final LibraryRelocation? onRelocated;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

enum _EntryAction { select, rename, duplicate, move, delete }

class _LibraryPageState extends State<LibraryPage> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  LibraryStore? _store;
  final _selection = <String>{};
  var _folder = '';
  var _sort = LibrarySort.name;
  var _entries = <LibraryEntry>[];
  var _busy = true;
  var _loadFailed = false;

  Future<LibraryStore> _loadStore() async {
    if (widget.store case final store?) return store;
    if (widget.loadStore case final load?) return load();
    final documents = await getApplicationDocumentsDirectory();
    return LibraryStore(
      IoLibraryFileSystem(Directory('${documents.path}/ライブラリ')),
    );
  }

  @override
  void initState() {
    super.initState();
    _browse('', initial: true);
  }

  Future<void> _run(
    Future<void> Function(LibraryStore store) action, {
    bool initial = false,
  }) async {
    if (!initial) {
      if (_busy || !mounted) return;
      setState(() {
        _busy = true;
      });
    }
    try {
      final store = _store ??= await _loadStore();
      if (mounted) await action(store);
    } catch (error) {
      if (mounted) {
        if (_store == null) {
          setState(() {
            _loadFailed = true;
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is LibraryException
                  ? _libraryError(l10n, error.code)
                  : l10n.libraryActionFailed,
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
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
      if (mounted) {
        setState(() {
          _loadFailed = true;
        });
      }
      rethrow;
    }
  }

  Future<void> _browse(String folder, {bool initial = false}) =>
      _run((store) => _refresh(store, folder), initial: initial);

  void _back() {
    if (_busy) return;
    if (_selection.isNotEmpty) {
      setState(_selection.clear);
    } else if (_folder.isNotEmpty) {
      final separator = _folder.lastIndexOf('/');
      _browse(separator < 0 ? '' : _folder.substring(0, separator));
    }
  }

  void _toggle(String path) {
    if (_busy) return;
    setState(() {
      if (!_selection.add(path)) _selection.remove(path);
    });
  }

  Future<void> _editName([LibraryEntry? entry]) => _run((store) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _NameDialog(
        title: entry == null ? l10n.createFolder : l10n.rename,
        initial: entry?.name ?? '',
        save: (name) => entry == null
            ? store.createFolder(_folder, name)
            : store.rename(entry.path, name, onRelocated: widget.onRelocated),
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
    final document = picked.first;
    final opened = await access.openForRead(document.documentKey);
    await _changeAndRefresh(store, () async {
      try {
        await store.importPdf(opened.path, _folder, document.displayName);
      } finally {
        await access.close(opened.handleId);
      }
    });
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
    await _changeAndRefresh(
      store,
      () => store.move(paths, destination, onRelocated: widget.onRelocated),
    );
  });

  Future<void> _delete(List<String> paths) => _run((store) async {
    final count = await store.countForDeletion(paths);
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        insetPadding: _dialogInsetPadding(context),
        scrollable: true,
        title: Text(l10n.deleteLibrarySelectionConfirm),
        content: Text(l10n.libraryDeleteCount(count)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _changeAndRefresh(
      store,
      () => store.delete(paths, confirmedCount: count),
    );
  });

  Future<void> _changeAndRefresh(
    LibraryStore store,
    Future<void> Function() change,
  ) async {
    try {
      await change();
    } catch (_) {
      try {
        await _refresh(store, _folder);
      } catch (_) {
        // Keep the operation error. A failed refresh also shows a reload button.
      }
      rethrow;
    }
    await _refresh(store, _folder);
  }

  @override
  Widget build(BuildContext context) {
    final selecting = _selection.isNotEmpty;
    return PopScope<PickedDocument>(
      canPop: !_busy && !selecting && _folder.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
              ? 96
              : null,
          titleTextStyle: Theme.of(context).textTheme.titleMedium,
          leading: selecting
              ? IconButton(
                  tooltip: l10n.clearSelection,
                  onPressed: _busy ? null : _back,
                  icon: const Icon(Icons.close),
                )
              : _folder.isEmpty
              ? null
              : BackButton(onPressed: _back),
          title: Text(
            selecting
                ? l10n.librarySelectionCount(_selection.length)
                : l10n.library,
          ),
          actions: selecting
              ? [
                  IconButton(
                    tooltip: l10n.moveSelectedItems,
                    onPressed: _busy ? null : () => _move(_selection.toList()),
                    icon: const Icon(Icons.drive_file_move_outline),
                  ),
                  IconButton(
                    tooltip: l10n.deleteSelectedItems,
                    onPressed: _busy
                        ? null
                        : () => _delete(_selection.toList()),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ]
              : [
                  IconButton(
                    tooltip: l10n.copyToLibrary,
                    onPressed: _busy || _loadFailed ? null : _import,
                    icon: const Icon(Icons.file_download_outlined),
                  ),
                  PopupMenuButton<LibrarySort>(
                    tooltip: l10n.sort,
                    enabled: !_busy && !_loadFailed,
                    initialValue: _sort,
                    icon: const Icon(Icons.sort),
                    onSelected: (sort) {
                      if (_busy) return;
                      _sort = sort;
                      _browse(_folder);
                    },
                    itemBuilder: (context) => [
                      CheckedPopupMenuItem(
                        value: LibrarySort.name,
                        checked: _sort == LibrarySort.name,
                        child: Text(l10n.name),
                      ),
                      CheckedPopupMenuItem(
                        value: LibrarySort.modified,
                        checked: _sort == LibrarySort.modified,
                        child: Text(l10n.modifiedDate),
                      ),
                    ],
                  ),
                ],
        ),
        floatingActionButton: selecting || _loadFailed
            ? null
            : FloatingActionButton(
                tooltip: l10n.createFolder,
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
                  child: Text(l10n.reloadList),
                )
              else if (_entries.isEmpty && !_busy)
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        l10n.emptyFolder,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                )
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
        DateFormat.MMMEd(l10n.localeName).format(entry.modified.toLocal()),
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
              tooltip: l10n.libraryEntryActions(entry.name),
              enabled: !_busy,
              onSelected: (action) => _act(entry, action),
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: _EntryAction.select,
                  child: Text(l10n.select),
                ),
                PopupMenuItem(
                  value: _EntryAction.rename,
                  child: Text(l10n.rename),
                ),
                if (!entry.isFolder)
                  PopupMenuItem(
                    value: _EntryAction.duplicate,
                    child: Text(l10n.duplicate),
                  ),
                PopupMenuItem(value: _EntryAction.move, child: Text(l10n.move)),
                PopupMenuItem(
                  value: _EntryAction.delete,
                  child: Text(l10n.delete),
                ),
              ],
            ),
    );
  }

  Future<void> _act(LibraryEntry entry, _EntryAction action) =>
      switch (action) {
        _EntryAction.select => Future.sync(() => _toggle(entry.path)),
        _EntryAction.rename => _editName(entry),
        _EntryAction.duplicate => _run((store) async {
          await store.duplicate(entry.path);
          await _refresh(store, _folder);
        }),
        _EntryAction.move => _move([entry.path]),
        _EntryAction.delete => _delete([entry.path]),
      };
}

class _Breadcrumbs extends StatefulWidget {
  const _Breadcrumbs({required this.folder, required this.onBrowse});

  final String folder;
  final ValueChanged<String>? onBrowse;

  @override
  State<_Breadcrumbs> createState() => _BreadcrumbsState();
}

class _BreadcrumbsState extends State<_Breadcrumbs> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollToEnd();
  }

  @override
  void didUpdateWidget(_Breadcrumbs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.folder != oldWidget.folder) _scrollToEnd();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final folder = widget.folder;
    final onBrowse = widget.onBrowse;
    final segments = folder.isEmpty ? <String>[] : folder.split('/');
    return SizedBox(
      width: double.infinity,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final segmentMaxWidth = constraints.maxWidth.isFinite
              ? math.min(180.0, math.max(96.0, constraints.maxWidth * 0.65))
              : 180.0;
          return SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                TextButton(
                  onPressed: folder.isEmpty || onBrowse == null
                      ? null
                      : () => onBrowse(''),
                  child: Text(l10n.library),
                ),
                for (final (index, name) in segments.indexed) ...[
                  const Icon(Icons.chevron_right, size: 16),
                  TextButton(
                    onPressed: index == segments.length - 1 || onBrowse == null
                        ? null
                        : () => onBrowse(segments.take(index + 1).join('/')),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: segmentMaxWidth),
                      child: Text(name),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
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
  AppLocalizations get l10n => AppLocalizations.of(context);

  late final _name = TextEditingController(text: widget.initial);
  String? _error;
  bool _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
    });
    try {
      await widget.save(_name.text);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is LibraryException
            ? _libraryError(l10n, error.code)
            : l10n.saveNameFailed;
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
      insetPadding: _dialogInsetPadding(context),
      scrollable: true,
      title: Text(widget.title),
      content: TextField(
        controller: _name,
        enabled: !_saving,
        autofocus: true,
        decoration: InputDecoration(
          labelText: l10n.name,
          errorText: _error,
          errorMaxLines: 3,
        ),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(onPressed: _saving ? null : _save, child: Text(l10n.save)),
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
  AppLocalizations get l10n => AppLocalizations.of(context);

  var _folder = '';
  late var _entries = widget.store.list(_folder, LibrarySort.name);

  void _browse(String path) => setState(() {
    _folder = path;
    _entries = widget.store.list(path, LibrarySort.name);
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final inset = _dialogInsetPadding(context);
    final maxContentWidth = math.max(160.0, size.width - inset.horizontal - 48);
    final dialogWidth = math.min(
      420.0,
      math.min(size.width * 0.85, maxContentWidth),
    );
    final dialogHeight = math.max(120.0, math.min(420.0, size.height * 0.4));
    return AlertDialog(
      insetPadding: inset,
      title: Text(l10n.selectDestination),
      scrollable: true,
      content: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            _Breadcrumbs(folder: _folder, onBrowse: _browse),
            Expanded(
              child: FutureBuilder(
                future: _entries,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return SingleChildScrollView(
                      child: Text(l10n.openDestinationFailed),
                    );
                  }
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final folders = snapshot.data!
                      .where(
                        (entry) =>
                            entry.isFolder &&
                            !widget.paths.contains(entry.path),
                      )
                      .toList();
                  return ListView.builder(
                    itemCount: folders.length,
                    itemBuilder: (context, index) {
                      final folder = folders[index];
                      return ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(
                          folder.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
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
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _folder == widget.source
              ? null
              : () => Navigator.pop(context, _folder),
          child: Text(l10n.moveHere),
        ),
      ],
    );
  }
}

EdgeInsets _dialogInsetPadding(BuildContext context) {
  final width = MediaQuery.sizeOf(context).width;
  return EdgeInsets.symmetric(horizontal: width < 400 ? 16 : 40, vertical: 24);
}

String _libraryError(AppLocalizations l10n, LibraryError code) =>
    switch (code) {
      LibraryError.invalidName => l10n.libraryErrorInvalidName,
      LibraryError.nameTooLong => l10n.libraryErrorNameTooLong,
      LibraryError.rootUnavailable => l10n.libraryErrorRootUnavailable,
      LibraryError.folderUnavailable => l10n.libraryErrorFolderUnavailable,
      LibraryError.outsideLibrary => l10n.libraryErrorOutsideLibrary,
      LibraryError.entryUnavailable => l10n.libraryErrorEntryUnavailable,
      LibraryError.duplicateName => l10n.libraryErrorDuplicateName,
      LibraryError.movingFolderAndChild =>
        l10n.libraryErrorMovingFolderAndChild,
      LibraryError.movingIntoSelection => l10n.libraryErrorMovingIntoSelection,
      LibraryError.partialMove => l10n.libraryErrorPartialMove,
      LibraryError.cannotDelete => l10n.libraryErrorCannotDelete,
      LibraryError.deletionContentsChanged =>
        l10n.libraryErrorDeletionContentsChanged,
      LibraryError.partialDelete => l10n.libraryErrorPartialDelete,
      LibraryError.pdfRequired => l10n.libraryErrorPdfRequired,
      LibraryError.unsavedEdits => l10n.libraryErrorUnsavedEdits,
    };
