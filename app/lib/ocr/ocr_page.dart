import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../editor/unsaved_edit_dialog.dart';
import 'ocr_adapter.dart';

Future<OcrResult> recognizePdfPage(PdfPage source, OcrAdapter adapter) async {
  final page = await source.ensureLoaded();
  // Aim for 200 DPI, bounding a single raster even for oversized pages.
  final scale = math.min(200 / 72, 2600 / math.max(page.width, page.height));
  final width = math.max(1, (page.width * scale).round());
  final height = math.max(1, (page.height * scale).round());
  final bitmap = await page.render(
    width: width,
    height: height,
    fullWidth: width.toDouble(),
    fullHeight: height.toDouble(),
  );
  if (bitmap == null) throw StateError('Page rendering failed');
  final ByteData? png;
  try {
    final image = await bitmap.createImage();
    try {
      png = await image.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      image.dispose();
    }
  } finally {
    bitmap.dispose();
  }
  if (png == null) throw StateError('Page image encoding failed');
  final result = await adapter.recognize(
    png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
  );
  return OcrResult(
    blocks: result.blocks,
    imageSize: ui.Size(width.toDouble(), height.toDouble()),
  );
}

class OcrJob {
  bool _cancelled = false;
  bool get cancelled => _cancelled;

  void checkCancelled() {
    if (cancelled) throw const OcrCancelled();
  }
}

class OcrCancelled implements Exception {
  const OcrCancelled();
}

class OcrPage extends StatefulWidget {
  const OcrPage({
    super.key,
    required this.pageCount,
    required this.currentPage,
    required this.recognizePage,
    this.saveSearchable,
    this.saveRestriction,
    this.adapter = const PlatformOcrAdapter(),
  });

  final int pageCount;
  final int currentPage;
  final OcrAdapter adapter;
  final String? saveRestriction;
  final Future<OcrResult> Function(int page, OcrAdapter adapter) recognizePage;
  final Future<String?> Function(
    BuildContext context,
    Map<int, OcrResult> results,
    OcrJob job,
    void Function(int page, int total) progress,
  )?
  saveSearchable;

  @override
  State<OcrPage> createState() => _OcrPageState();
}

class _OcrPageState extends State<OcrPage> {
  OcrAvailability? _availability;
  StreamSubscription<OcrAvailability>? _download;
  bool _busy = false;
  bool _confirmingExit = false;
  OcrJob? _job;
  String? _saveProgress;
  int? _recognizing;
  String? _error;
  final _results = <int, OcrResult>{};

  @override
  void initState() {
    super.initState();
    unawaited(_checkAvailability());
  }

  @override
  void dispose() {
    _job?._cancelled = true;
    unawaited(_download?.cancel());
    super.dispose();
  }

  Future<void> _checkAvailability() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final availability = await widget.adapter.availability();
      if (mounted) setState(() => _availability = availability);
    } catch (_) {
      if (mounted) setState(() => _error = 'OCR の状態を確認できませんでした。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _downloadModel() {
    setState(() {
      _busy = true;
      _error = null;
    });
    _download = widget.adapter.ensureModel().listen(
      (availability) {
        if (mounted) setState(() => _availability = availability);
      },
      onError: (Object _) {
        if (mounted) setState(() => _error = 'モデルをダウンロードできませんでした。');
      },
      onDone: () {
        if (!mounted) return;
        _download = null;
        setState(() => _busy = false);
        if (_availability?.state == OcrState.downloading) {
          unawaited(_checkAvailability());
        }
      },
    );
  }

  Future<void> _recognize({required bool allPages}) async {
    final job = OcrJob();
    final first = allPages ? 1 : widget.currentPage;
    final last = allPages ? widget.pageCount : widget.currentPage;
    setState(() {
      _busy = true;
      _job = job;
      _error = null;
    });
    try {
      for (var page = first; page <= last && mounted; page++) {
        if (allPages && _results.containsKey(page)) continue;
        setState(() => _recognizing = page);
        final result = await widget.recognizePage(page, widget.adapter);
        job.checkCancelled();
        if (mounted) setState(() => _results[page] = result);
      }
    } on OcrCancelled {
      if (mounted) setState(() => _error = '認識をキャンセルしました。');
    } on PlatformException catch (error) {
      if (!mounted) return;
      if (error.code == ocrModelDownloadRequired ||
          error.code == 'unavailable') {
        await _checkAvailability();
      } else {
        setState(() => _error = '$_recognizing ページを認識できませんでした。');
      }
    } catch (_) {
      if (mounted) setState(() => _error = '$_recognizing ページを認識できませんでした。');
    } finally {
      if (mounted) {
        setState(() {
          _recognizing = null;
          _job = null;
          _busy = false;
        });
      }
    }
  }

  Future<void> _saveSearchable() async {
    final job = OcrJob();
    setState(() {
      _busy = true;
      _job = job;
      _saveProgress = '検索可能な PDF を保存中';
      _error = null;
    });
    try {
      final message = await widget.saveSearchable!(
        context,
        Map.unmodifiable(_results),
        job,
        (page, total) {
          if (mounted) {
            setState(() => _saveProgress = '$page / $total ページを確認中');
          }
        },
      );
      if (mounted) setState(() => _error = message);
    } on OcrCancelled {
      if (mounted) setState(() => _error = '保存をキャンセルしました。');
    } catch (_) {
      if (mounted) setState(() => _error = '検索可能な PDF を保存できませんでした。');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _job = null;
          _saveProgress = null;
        });
      }
    }
  }

  Future<void> _copy(String text) async {
    String message;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      message = 'テキストをコピーしました。';
    } catch (_) {
      message = 'テキストをコピーできませんでした。';
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _confirmExit() async {
    if (_confirmingExit || _saveProgress != null) return;
    _confirmingExit = true;
    try {
      if (await confirmDiscardPdfResult(context) && mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      _confirmingExit = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final availability = _availability;
    final pages = _results.keys.toList()..sort();
    final texts = _results.map((page, result) => MapEntry(page, result.text));
    final hasText = texts.values.any((text) => text.isNotEmpty);
    final canSave = widget.saveSearchable != null && _results.isNotEmpty;
    final message = switch (availability?.reason) {
      OcrUnavailableReason.noPlayServices =>
        'OCR には利用可能な Google Play 開発者サービスが必要です。',
      OcrUnavailableReason.unsupportedOs => iosJapaneseOcrUnavailable,
      OcrUnavailableReason.offline => '接続してから OCR モデルをダウンロードしてください。',
      OcrUnavailableReason.downloadFailed => 'モデルをダウンロードできませんでした。もう一度お試しください。',
      OcrUnavailableReason.disabled => 'この端末では OCR を利用できません。',
      null when availability?.state == OcrState.notDownloaded =>
        '初回は OCR モデルをダウンロードしてください。',
      _ => null,
    };
    final canDownload =
        availability?.state == OcrState.notDownloaded ||
        availability?.reason == OcrUnavailableReason.downloadFailed;
    return PopScope(
      canPop: _saveProgress == null && _results.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_confirmExit());
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('文字を認識（OCR）')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (message != null) Text(message),
              if (_error case final error?) Text(error),
              if (_busy) ...[
                LinearProgressIndicator(value: availability?.progress),
                if (_recognizing case final page?)
                  Text('$page / ${widget.pageCount} ページを認識中'),
                if (_download != null) const Text('OCR モデルをダウンロード中'),
                if (_saveProgress case final progress?) Text(progress),
                if (_job case final job?)
                  TextButton(
                    onPressed: job.cancelled
                        ? null
                        : () => setState(() => job._cancelled = true),
                    child: Text(job.cancelled ? 'キャンセル中' : 'キャンセル'),
                  ),
              ],
              if (availability?.state == OcrState.ready && widget.pageCount > 1)
                const Text('ページ数が多いPDFでは、表示中のページから認識してください。'),
              Wrap(
                spacing: 8,
                children: [
                  if (canDownload)
                    FilledButton(
                      onPressed: _busy ? null : _downloadModel,
                      child: const Text('OCR モデルをダウンロード'),
                    ),
                  if (availability == null && !_busy)
                    TextButton(
                      onPressed: _checkAvailability,
                      child: const Text('再確認'),
                    ),
                  if (availability?.state == OcrState.ready) ...[
                    FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _recognize(allPages: false),
                      child: const Text('表示中のページを認識'),
                    ),
                    if (widget.pageCount > 1)
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _recognize(allPages: true),
                        child: const Text('全ページを認識'),
                      ),
                  ],
                  if (hasText)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _copy(
                              pages
                                  .map((page) => texts[page]!)
                                  .where((text) => text.isNotEmpty)
                                  .join('\n\n'),
                            ),
                      child: const Text('全文をコピー'),
                    ),
                  if (canSave)
                    OutlinedButton(
                      onPressed: _busy ? null : _saveSearchable,
                      child: const Text('検索可能な PDF として保存'),
                    ),
                ],
              ),
              if (widget.saveRestriction case final message?) Text(message),
              for (final page in pages) ...[
                const Divider(),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Text(
                      '$page ページ',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    TextButton(
                      onPressed: texts[page]!.isEmpty
                          ? null
                          : () => _copy(texts[page]!),
                      child: const Text('ページをコピー'),
                    ),
                  ],
                ),
                SelectableText(
                  texts[page]!.isEmpty ? '文字が見つかりませんでした。' : texts[page]!,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
