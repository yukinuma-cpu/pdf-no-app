import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../print/pdf_printer.dart';

enum _ReaderMenuAction { print }

/// Viewer actions expose only data and callbacks to the toolbar.
abstract interface class ReaderActions implements Listenable {
  int get page;
  int get pageCount;
  Future<void> goToPage(int page);
  String get matchCount;
  bool get hasMatches;
  void search(String query);
  Future<void> moveMatch({required bool forward});
  Future<List<ReaderOutlineEntry>> loadOutline();
  Widget thumbnail(int page);
}

class ReaderOutlineEntry {
  const ReaderOutlineEntry(this.title, this.children, {this.navigate});

  final String title;
  final List<ReaderOutlineEntry> children;
  final VoidCallback? navigate;
}

class ReaderToolbar extends StatefulWidget {
  const ReaderToolbar({
    super.key,
    required this.reader,
    this.printDocument,
    this.printService = const PdfPrintService(),
  });

  final ReaderActions reader;
  final PrintDocumentSource? printDocument;
  final PdfPrintService printService;

  @override
  State<ReaderToolbar> createState() => _ReaderToolbarState();
}

class _ReaderToolbarState extends State<ReaderToolbar> {
  bool _searchOpen = false;
  bool _printing = false;

  ReaderActions get _reader => widget.reader;

  @override
  void dispose() {
    final reader = _reader;
    if (_searchOpen) scheduleMicrotask(() => reader.search(''));
    super.dispose();
  }

  Future<void> _print() async {
    final source = widget.printDocument;
    if (source == null || _printing) return;
    setState(() => _printing = true);
    try {
      await widget.printService.printDocument(source);
    } on PdfPrintException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(error.userMessage)));
    } catch (error) {
      debugPrint('PDFの印刷: $error');
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('PDFを印刷できませんでした。')));
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  Future<void> _jump() async {
    final page = await showDialog<int>(
      context: context,
      builder: (_) =>
          _PageJumpDialog(current: _reader.page, count: _reader.pageCount),
    );
    if (mounted && page != null) await _reader.goToPage(page);
  }

  void _outline() {
    final outline = _reader.loadOutline();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.65,
        child: SafeArea(
          child: FutureBuilder(
            future: outline,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('目次を読み込めませんでした'));
              }
              final entries = snapshot.data;
              if (entries == null) {
                return const Center(child: CircularProgressIndicator());
              }
              if (entries.isEmpty) {
                return const Center(child: Text('目次はありません'));
              }
              final rows = <(ReaderOutlineEntry, int)>[];
              void add(List<ReaderOutlineEntry> nodes, int depth) {
                for (final node in nodes) {
                  rows.add((node, depth));
                  add(node.children, depth + 1);
                }
              }

              add(entries, 0);
              return ListView.builder(
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final (node, depth) = rows[index];
                  return ListTile(
                    contentPadding: EdgeInsetsDirectional.only(
                      start: 16 + depth.clamp(0, 8) * 16.0,
                      end: 16,
                    ),
                    title: Text(node.title),
                    onTap: node.navigate == null
                        ? null
                        : () {
                            Navigator.pop(context);
                            node.navigate!();
                          },
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  void _thumbnails() {
    final current = _reader.page;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.75,
        child: SafeArea(
          child: GridView.builder(
            key: const Key('reader-thumbnails'),
            padding: const EdgeInsets.all(12),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0),
            addAutomaticKeepAlives: false,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 144,
              mainAxisExtent: 152,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: _reader.pageCount,
            itemBuilder: (context, index) {
              final page = index + 1;
              final selected = page == current;
              return Semantics(
                selected: selected,
                button: true,
                label: '$pageページ',
                child: Material(
                  color: selected
                      ? Theme.of(context).colorScheme.primaryContainer
                      : Theme.of(context).colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    onTap: () {
                      Navigator.pop(context);
                      _reader.goToPage(page);
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Column(
                        children: [
                          Expanded(child: _reader.thumbnail(page)),
                          Text('$page'),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _reader,
      builder: (context, _) {
        if (_reader.pageCount == 0) return const SizedBox.shrink();
        return Column(
          children: [
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  TextButton(
                    onPressed: _jump,
                    child: Text('${_reader.page} / ${_reader.pageCount}'),
                  ),
                  IconButton(
                    tooltip: _searchOpen ? '検索を閉じる' : 'テキスト検索',
                    icon: Icon(_searchOpen ? Icons.close : Icons.search),
                    onPressed: () {
                      setState(() => _searchOpen = !_searchOpen);
                      if (!_searchOpen) _reader.search('');
                    },
                  ),
                  IconButton(
                    tooltip: '目次',
                    onPressed: _outline,
                    icon: const Icon(Icons.list),
                  ),
                  IconButton(
                    tooltip: 'サムネイル',
                    onPressed: _thumbnails,
                    icon: const Icon(Icons.grid_view),
                  ),
                  if (widget.printDocument != null)
                    PopupMenuButton<_ReaderMenuAction>(
                      enabled: !_printing,
                      tooltip: 'リーダーメニュー',
                      onSelected: (action) {
                        switch (action) {
                          case _ReaderMenuAction.print:
                            unawaited(_print());
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: _ReaderMenuAction.print,
                          child: Text('印刷'),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (_searchOpen)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  children: [
                    TextField(
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'PDF内を検索',
                      ),
                      onChanged: _reader.search,
                      onSubmitted: _reader.search,
                    ),
                    SizedBox(
                      height: 40,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Center(child: Text(_reader.matchCount)),
                          IconButton(
                            tooltip: '前の一致',
                            onPressed: !_reader.hasMatches
                                ? null
                                : () => _reader.moveMatch(forward: false),
                            icon: const Icon(Icons.keyboard_arrow_up),
                          ),
                          IconButton(
                            tooltip: '次の一致',
                            onPressed: !_reader.hasMatches
                                ? null
                                : () => _reader.moveMatch(forward: true),
                            icon: const Icon(Icons.keyboard_arrow_down),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _PageJumpDialog extends StatefulWidget {
  const _PageJumpDialog({required this.current, required this.count});

  final int current;
  final int count;

  @override
  State<_PageJumpDialog> createState() => _PageJumpDialogState();
}

class _PageJumpDialogState extends State<_PageJumpDialog> {
  final _form = GlobalKey<FormState>();
  int? _page;

  void _submit() {
    if (_form.currentState!.validate()) Navigator.pop(context, _page);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('ページに移動'),
      content: Form(
        key: _form,
        child: TextFormField(
          autofocus: true,
          initialValue: '${widget.current}',
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(labelText: 'ページ番号（1〜${widget.count}）'),
          validator: (value) {
            final page = int.tryParse(value ?? '');
            if (page == null || page < 1 || page > widget.count) {
              return 'ページ番号が範囲外です';
            }
            _page = page;
            return null;
          },
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('キャンセル'),
        ),
        FilledButton(onPressed: _submit, child: const Text('移動')),
      ],
    );
  }
}
