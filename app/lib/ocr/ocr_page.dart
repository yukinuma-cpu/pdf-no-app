import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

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
  return adapter.recognize(
    png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
  );
}

class OcrPage extends StatefulWidget {
  const OcrPage({
    super.key,
    required this.pageCount,
    required this.currentPage,
    required this.recognizePage,
    this.adapter = const PlatformOcrAdapter(),
  });

  final int pageCount;
  final int currentPage;
  final OcrAdapter adapter;
  final Future<OcrResult> Function(int page, OcrAdapter adapter) recognizePage;

  @override
  State<OcrPage> createState() => _OcrPageState();
}

class _OcrPageState extends State<OcrPage> {
  OcrAvailability? _availability;
  StreamSubscription<OcrAvailability>? _download;
  bool _busy = false;
  int? _recognizing;
  String? _error;
  final _results = <int, String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_checkAvailability());
  }

  @override
  void dispose() {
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
    final first = allPages ? 1 : widget.currentPage;
    final last = allPages ? widget.pageCount : widget.currentPage;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      for (var page = first; page <= last && mounted; page++) {
        if (allPages && _results.containsKey(page)) continue;
        setState(() => _recognizing = page);
        final result = await widget.recognizePage(page, widget.adapter);
        if (mounted) setState(() => _results[page] = result.text);
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      if (error.code == ocrModelDownloadRequired ||
          error.code == 'unavailable') {
        await _checkAvailability();
      } else {
        setState(() => _error = '${_recognizing} ページを認識できませんでした。');
      }
    } catch (_) {
      if (mounted) setState(() => _error = '${_recognizing} ページを認識できませんでした。');
    } finally {
      if (mounted) {
        setState(() {
          _recognizing = null;
          _busy = false;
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

  @override
  Widget build(BuildContext context) {
    final availability = _availability;
    final pages = _results.keys.toList()..sort();
    final hasText = _results.values.any((text) => text.isNotEmpty);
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
    return Scaffold(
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
            ],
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
                    onPressed: _busy ? null : () => _recognize(allPages: false),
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
                                .map((page) => _results[page]!)
                                .where((text) => text.isNotEmpty)
                                .join('\n\n'),
                          ),
                    child: const Text('全文をコピー'),
                  ),
              ],
            ),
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
                    onPressed: _results[page]!.isEmpty
                        ? null
                        : () => _copy(_results[page]!),
                    child: const Text('ページをコピー'),
                  ),
                ],
              ),
              SelectableText(
                _results[page]!.isEmpty ? '文字が見つかりませんでした。' : _results[page]!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
