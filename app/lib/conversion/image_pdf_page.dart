import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../editor/page_edit_files.dart';
import '../library/library_store.dart';
import '../platform/file_access.dart';
import '../src/rust/api/convert_api.dart';

Future<Directory> conversionLibraryRoot() async {
  final documents = await getApplicationDocumentsDirectory();
  return Directory('${documents.path}/ライブラリ').create(recursive: true);
}

class ImagePdfOptions {
  const ImagePdfOptions(this.size, this.orientation, this.margin, this.fit);

  final String size;
  final String orientation;
  final double margin;
  final String fit;
}

typedef ImagePdfBuilder = Future<PickedDocument?> Function(
  List<PickedImage> images,
  Uint8List turns,
  ImagePdfOptions options,
  bool Function() cancelled,
  ValueChanged<int> progress,
);

Future<PickedDocument?> pickAndCreateImagePdf(
  BuildContext context,
  ImagePickerApi picker, {
  ImagePdfBuilder build = buildImagePdf,
}) async {
  final scanner = picker is DocumentScannerApi
      ? picker as DocumentScannerApi
      : null;
  var scan = false;
  if (scanner != null) {
    final choice = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('画像を選択'),
              onTap: () => Navigator.of(sheetContext).pop(false),
            ),
            ListTile(
              leading: const Icon(Icons.document_scanner_outlined),
              title: const Text('スキャン'),
              onTap: () => Navigator.of(sheetContext).pop(true),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return null;
    scan = choice;
  }
  final List<PickedImage> images;
  try {
    images = scan ? await scanner!.scanImages() : await picker.pickImages();
  } on PlatformException catch (error) {
    if (!context.mounted) return null;
    if (scan) {
      final message = switch (error.code) {
        'cancelled' => 'スキャンをキャンセルしました。',
        'scan_permission' => 'スキャンするには、設定でカメラへのアクセスを許可してください。',
        _ => error.message ?? 'スキャンできませんでした。',
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          action: error.code == 'scan_permission'
              ? SnackBarAction(
                  label: '設定を開く',
                  onPressed: () async {
                    try {
                      await scanner!.openCameraSettings();
                    } on PlatformException {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('設定を開けませんでした。')),
                        );
                      }
                    }
                  },
                )
              : null,
        ),
      );
    } else if (error.code != 'cancelled') {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error.code.startsWith('image_')
                ? error.message ?? '画像を読み込めませんでした。'
                : '画像を読み込めませんでした。',
          ),
        ),
      );
    }
    return null;
  }
  if (images.isEmpty || !context.mounted) return null;
  return Navigator.of(context).push<PickedDocument>(
    MaterialPageRoute(
      builder: (_) => ImagePdfPage(images: images, create: build),
    ),
  );
}

typedef ImagePdfSessionActions = ({
  Future<void> Function(Uint8List, int) add,
  Future<Uint8List> Function() finish,
  void Function() dispose,
});

Future<ImagePdfSessionActions> _beginSession(ImagePdfOptions options) async {
  final session = await beginImagePdf(
    pageSize: options.size,
    orientation: options.orientation,
    marginPt: options.margin,
    fit: options.fit,
  );
  return (
    add: (bytes, turns) => session.addImage(bytes: bytes, quarterTurns: turns),
    finish: session.finish,
    dispose: session.dispose,
  );
}

Future<Uint8List?> encodeImagePdf(
  List<PickedImage> images,
  Uint8List turns,
  ImagePdfOptions options,
  bool Function() cancelled,
  ValueChanged<int> progress, {
  Future<ImagePdfSessionActions> Function(ImagePdfOptions) begin =
      _beginSession,
}) async {
  if (cancelled()) return null;
  if (images.length != turns.length) {
    throw ArgumentError('画像と回転の件数が一致しません。');
  }
  final session = await begin(options);
  try {
    for (var index = 0; index < images.length; index++) {
      if (cancelled()) return null;
      await session.add(images[index].bytes, turns[index]);
      progress(index + 1);
    }
    if (cancelled()) return null;
    return await session.finish();
  } finally {
    session.dispose();
  }
}

Future<PickedDocument?> buildImagePdf(
  List<PickedImage> images,
  Uint8List turns,
  ImagePdfOptions options,
  bool Function() cancelled,
  ValueChanged<int> progress,
) async {
  final bytes = await encodeImagePdf(
    images,
    turns,
    options,
    cancelled,
    progress,
  );
  if (bytes == null || cancelled()) return null;
  final library = await conversionLibraryRoot();
  final stage = await library.createTemp('.image-pdf-');
  try {
    final file = await File('${stage.path}/document.pdf')
        .writeAsBytes(bytes, flush: true);
    await requireValidSavedPdf(file.path, images.length, validateSavedPdf);
    if (cancelled()) return null;
    final store = LibraryStore(IoLibraryFileSystem(library));
    final relative = await store.importPdf(file.path, '', '画像から作成.pdf');
    if (cancelled()) {
      await store.delete([relative], confirmedCount: 1);
      return null;
    }
    return PickedDocument(
      documentKey: File('${library.path}/$relative').uri.toString(),
      displayName: relative,
    );
  } finally {
    await stage.delete(recursive: true);
  }
}

class ImagePdfPage extends StatefulWidget {
  const ImagePdfPage({super.key, required this.images, required this.create});

  final List<PickedImage> images;
  final ImagePdfBuilder create;

  @override
  State<ImagePdfPage> createState() => _ImagePdfPageState();
}

class _ImageRow {
  _ImageRow(this.image);

  final PickedImage image;
  int turns = 0;
}

class _ImagePdfPageState extends State<ImagePdfPage> {
  late final _rows = widget.images.map(_ImageRow.new).toList();
  final _margin = TextEditingController(text: '12');
  String _size = 'fit';
  String _orientation = 'auto';
  String _fit = 'contain';
  bool _busy = false;
  bool _cancelled = false;
  int _completed = 0;

  @override
  void dispose() {
    _cancelled = true;
    _margin.dispose();
    super.dispose();
  }

  void _notice(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  Future<void> _create() async {
    if (_busy || _rows.isEmpty) return;
    final margin = double.tryParse(_margin.text);
    if (margin == null || !margin.isFinite || margin < 0 || margin > 200) {
      _notice('余白は0〜200 ptで指定してください。');
      return;
    }
    setState(() {
      _busy = true;
      _cancelled = false;
      _completed = 0;
    });
    try {
      final result = await widget.create(
        _rows.map((row) => row.image).toList(),
        Uint8List.fromList(_rows.map((row) => row.turns).toList()),
        ImagePdfOptions(_size, _orientation, margin, _fit),
        () => _cancelled,
        (completed) {
          if (mounted) setState(() => _completed = completed);
        },
      );
      if (mounted && !_cancelled && result != null) {
        Navigator.of(context).pop(result);
      }
    } catch (error) {
      if (mounted && !_cancelled) {
        debugPrint('画像からPDFを作成: $error');
        _notice('PDFを作成できませんでした。画像の形式、サイズ、枚数を確認してください。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _setting(
    String label,
    String value,
    Map<String, String> choices,
    ValueChanged<String> change,
  ) => DropdownButtonFormField<String>(
    initialValue: value,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final entry in choices.entries)
        DropdownMenuItem(value: entry.key, child: Text(entry.value)),
    ],
    onChanged: _busy ? null : (value) => setState(() => change(value!)),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('画像から PDF を作成')),
      body: SafeArea(
        child: Column(
          children: [
            if (_busy) ...[
              LinearProgressIndicator(value: _completed / _rows.length),
              Text('$_completed / ${_rows.length} 枚'),
            ],
            Expanded(
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                itemCount: _rows.length,
                onReorderItem: (oldIndex, newIndex) {
                  if (_busy) return;
                  setState(() {
                    _rows.insert(newIndex, _rows.removeAt(oldIndex));
                  });
                },
                itemBuilder: (context, index) {
                  final row = _rows[index];
                  return ListTile(
                    key: ObjectKey(row),
                    leading: _busy
                        ? null
                        : ReorderableDragStartListener(
                            index: index,
                            child: const Icon(Icons.drag_handle),
                          ),
                    title: Text(
                      row.image.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text('${row.turns * 90}°'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '右に90°回転',
                          onPressed: _busy
                              ? null
                              : () => setState(
                                  () => row.turns = (row.turns + 1) % 4,
                                ),
                          icon: const Icon(Icons.rotate_right),
                        ),
                        IconButton(
                          tooltip: '削除',
                          onPressed: _busy
                              ? null
                              : () => setState(() => _rows.removeAt(index)),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.all(16),
                children: [
                  _setting('用紙サイズ', _size, {
                    'fit': '画像に合わせる',
                    'a4': 'A4',
                    'letter': 'Letter',
                  }, (value) => _size = value),
                  _setting('向き', _orientation, {
                    'auto': '自動',
                    'portrait': '縦',
                    'landscape': '横',
                  }, (value) => _orientation = value),
                  _setting('配置', _fit, {
                    'contain': '全体を収める',
                    'cover': '用紙を埋める',
                  }, (value) => _fit = value),
                  TextField(
                    controller: _margin,
                    enabled: !_busy,
                    decoration: const InputDecoration(labelText: '余白（pt）'),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                  ),
                ],
              ),
            ),
            if (_busy)
              TextButton(
                onPressed: _cancelled
                    ? null
                    : () => setState(() => _cancelled = true),
                child: Text(_cancelled ? 'キャンセル処理中…' : 'キャンセル'),
              )
            else
              FilledButton(
                onPressed: _rows.isEmpty ? null : _create,
                child: const Text('作成'),
              ),
          ],
        ),
      ),
    ),
  );
}
