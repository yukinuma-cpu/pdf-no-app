import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../library/library_store.dart';

Future<void> showImageExport(
  BuildContext context, {
  required PdfDocument document,
  required int currentPage,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ImageExportDialog(
      pageCount: document.pages.length,
      currentPage: currentPage,
      export: (pages, dpi, job) => _exportPng(document, pages, dpi, job),
    ),
  );
}

class ImageExportJob extends ChangeNotifier {
  bool cancelled = false;
  PdfPageRenderCancellationToken? token;
  int completed = 0;

  void cancel() {
    cancelled = true;
    token?.cancel();
    notifyListeners();
  }

  void pageSaved() {
    completed++;
    notifyListeners();
  }
}

class ImageExportException implements Exception {
  const ImageExportException(this.message);
  final String message;
}

class ImageExportCleanupException implements Exception {
  const ImageExportCleanupException(this.path);

  final String path;
}

Future<void> deleteCancelledImageExport(
  String path,
  Future<void> Function() delete,
) async {
  try {
    await delete();
  } on FileSystemException {
    throw ImageExportCleanupException(path);
  }
}

Future<String?> _exportPng(
  PdfDocument document,
  List<int> pages,
  int dpi,
  ImageExportJob job,
) async {
  var totalPixels = 0;
  final sizes = [
    for (final number in pages)
      (
        (document.pages[number - 1].width * dpi / 72).ceil(),
        (document.pages[number - 1].height * dpi / 72).ceil(),
      ),
  ];
  for (final (width, height) in sizes) {
    final pixels = width * height;
    totalPixels += pixels;
    if (math.min(width, height) < 1 ||
        math.max(width, height) > 8192 ||
        pixels > 16 * 1024 * 1024 ||
        totalPixels > 96 * 1024 * 1024) {
      throw const ImageExportException('画像が大きすぎます。DPIを下げるか、ページを分けて書き出してください。');
    }
  }
  final root = await conversionLibraryRoot();
  const stagePrefix = '.images-';
  final stage = await root.createTemp(stagePrefix);
  var published = false;
  try {
    for (var i = 0; i < pages.length; i++) {
      if (job.cancelled) return null;
      final number = pages[i];
      final page = document.pages[number - 1];
      final (width, height) = sizes[i];
      final token = page.createCancellationToken();
      job.token = token;
      final bitmap = await page.render(
        width: width,
        height: height,
        fullWidth: width.toDouble(),
        fullHeight: height.toDouble(),
        cancellationToken: token,
      );
      job.token = null;
      if (bitmap == null) {
        if (job.cancelled) return null;
        throw const ImageExportException('ページを描画できませんでした。');
      }
      try {
        if (job.cancelled) return null;
        final image = await bitmap.createImage();
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          if (job.cancelled) return null;
          if (bytes == null) {
            throw const ImageExportException('PNGに変換できませんでした。');
          }
          await File('${stage.path}/ページ-$number.png').writeAsBytes(
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
            flush: true,
          );
        } finally {
          image.dispose();
        }
      } finally {
        bitmap.dispose();
      }
      job.pageSaved();
    }
    if (job.cancelled) return null;
    final suffix = stage.uri.pathSegments
        .where((segment) => segment.isNotEmpty)
        .last;
    final output = await stage.rename(
      '${root.path}/画像の書き出し-${suffix.substring(stagePrefix.length)}',
    );
    published = true;
    if (job.cancelled) {
      await deleteCancelledImageExport(output.path, () async {
        await output.delete(recursive: true);
      });
      return null;
    }
    return output.path;
  } finally {
    job.token = null;
    if (!published) await stage.delete(recursive: true);
  }
}

typedef ImageExportWriter = Future<String?> Function(
  List<int> pages,
  int dpi,
  ImageExportJob job,
);

class ImageExportDialog extends StatefulWidget {
  const ImageExportDialog({
    super.key,
    required this.pageCount,
    required this.currentPage,
    required this.export,
  });

  final int pageCount;
  final int currentPage;
  final ImageExportWriter export;

  @override
  State<ImageExportDialog> createState() => _ImageExportDialogState();
}

class _ImageExportDialogState extends State<ImageExportDialog> {
  late final Set<int> _pages = {widget.currentPage};
  int _dpi = 150;
  ImageExportJob? _job;
  String? _path;
  String? _remainingPath;

  Future<void> _export() async {
    if (_job != null || _pages.isEmpty) return;
    final pages = _pages.toList()..sort();
    final job = ImageExportJob();
    setState(() => _job = job);
    try {
      final path = await widget.export(pages, _dpi, job);
      if (mounted && !job.cancelled) setState(() => _path = path);
    } on ImageExportCleanupException catch (error) {
      if (mounted) setState(() => _remainingPath = error.path);
    } catch (error) {
      if (mounted && !job.cancelled) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is ImageExportException ? error.message : '画像を書き出せませんでした。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _job = null);
      job.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = _job;
    final path = _path;
    final remainingPath = _remainingPath;
    return PopScope(
      canPop: job == null,
      child: AlertDialog(
        title: const Text('画像として書き出し'),
        content: remainingPath != null
            ? SelectableText('キャンセル後に書き出し先を削除できませんでした。\n$remainingPath')
            : path != null
            ? SelectableText('保存先\n$path')
            : job != null
            ? ListenableBuilder(
                listenable: job,
                builder: (_, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(
                      value: job.completed / _pages.length,
                    ),
                    Text(
                      job.cancelled
                          ? 'キャンセル処理中…'
                          : '${job.completed} / ${_pages.length} ページ',
                    ),
                  ],
                ),
              )
            : SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const ListTile(title: Text('形式'), trailing: Text('PNG')),
                    DropdownButtonFormField<int>(
                      decoration: const InputDecoration(labelText: '解像度（DPI）'),
                      initialValue: _dpi,
                      items: [
                        for (final dpi in [72, 150, 300])
                          DropdownMenuItem(value: dpi, child: Text('$dpi')),
                      ],
                      onChanged: (value) => setState(() => _dpi = value!),
                    ),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: widget.pageCount,
                        itemBuilder: (_, index) => CheckboxListTile(
                          title: Text('ページ ${index + 1}'),
                          value: _pages.contains(index + 1),
                          onChanged: (value) => setState(() {
                            if (value == true) {
                              _pages.add(index + 1);
                            } else {
                              _pages.remove(index + 1);
                            }
                          }),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
        actions: [
          if (job case final running?)
            TextButton(onPressed: running.cancel, child: const Text('キャンセル'))
          else
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(
                path == null && remainingPath == null ? 'キャンセル' : '閉じる',
              ),
            ),
          if (job == null && path == null && remainingPath == null)
            FilledButton(
              onPressed: _pages.isEmpty ? null : _export,
              child: const Text('書き出す'),
            ),
        ],
      ),
    );
  }
}
