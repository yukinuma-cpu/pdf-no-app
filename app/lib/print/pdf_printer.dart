import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';

import '../editor/pdf_action_messages.dart';
import '../platform/file_access.dart';
import 'pdf_print_validator.dart';

/// OS 印刷ダイアログの結果。
enum PdfPrintStatus { printed, cancelled }

/// ファイルサイズを取得できない入力（パイプや仮想ストリーム等）を印刷用に読み込む際の上限（64 MiB）。
/// チャンク蓄積と結合による一時的な 2 倍のメモリ消費で OOM になるのを防ぐ。
const int defaultMaxUnknownSizePrintBytes = 64 * 1024 * 1024;
const int _unknownSizeReadChunkBytes = 64 * 1024;

/// 印刷できない理由の分類。
enum PdfPrintFailureReason {
  empty,
  unreadable,
  passwordProtected,
  fileAccessDenied,
  fileNotFound,
  fileReadFailed,
  fileTooLarge,
  unavailable,
  failed,
}

/// 印刷失敗時の例外。UI は [userMessage] を SnackBar 等に表示する。
class PdfPrintException implements Exception {
  const PdfPrintException(this.reason, [this.cause]);

  final PdfPrintFailureReason reason;
  final Object? cause;

  String get userMessage => switch (reason) {
    PdfPrintFailureReason.empty => 'PDFデータが空のため印刷できません。',
    PdfPrintFailureReason.unreadable => 'PDFを読み込めないため印刷できません。',
    PdfPrintFailureReason.passwordProtected => protectedPdfMessage,
    PdfPrintFailureReason.fileAccessDenied =>
      'ファイルへのアクセス権限がないため印刷できません。PDFを選び直してください。',
    PdfPrintFailureReason.fileNotFound => 'PDFファイルが見つからないため印刷できません。',
    PdfPrintFailureReason.fileReadFailed => 'PDFファイルを読み込めないため印刷できません。',
    PdfPrintFailureReason.fileTooLarge => 'PDFのサイズが大きすぎるため印刷できません。',
    PdfPrintFailureReason.unavailable => 'この端末では印刷機能を利用できません。',
    PdfPrintFailureReason.failed => 'PDFを印刷できませんでした。',
  };

  @override
  String toString() => 'PdfPrintException($reason, cause: $cause)';
}

/// 印刷対象ドキュメントの取得元。
class PrintDocumentSource {
  const PrintDocumentSource({required this.name, required this.loadBytes});

  /// [FileAccessApi] から独立した読み取りハンドルを開いて PDF バイト列を読み込む。
  factory PrintDocumentSource.fromFileAccess({
    required FileAccessApi fileAccess,
    required String documentKey,
    required String name,
    int maxUnknownSizeBytes = defaultMaxUnknownSizePrintBytes,
  }) {
    return PrintDocumentSource(
      name: name,
      loadBytes: () => readDocumentBytes(
        fileAccess,
        documentKey,
        maxUnknownSizeBytes: maxUnknownSizeBytes,
      ),
    );
  }

  final String name;
  final Future<Uint8List> Function() loadBytes;
}

/// [FileAccessApi] 経由で PDF ファイルを全バイト読み込む。
///
/// 通常ファイルでサイズを取得できる場合は、その大きさの単一バッファへ直接読み込み、
/// チャンク保持＋結合による約 2 倍のメモリ使用を避ける。
/// Android SAF のパイプ等、サイズを取得できない入力では [maxUnknownSizeBytes]
/// を上限としてストリーム読み取りし、超過時は [PdfPrintFailureReason.fileTooLarge] を送出する。
Future<Uint8List> readDocumentBytes(
  FileAccessApi fileAccess,
  String documentKey, {
  int maxUnknownSizeBytes = defaultMaxUnknownSizePrintBytes,
  int? maxKnownSizeBytes,
}) async {
  final opened = await fileAccess.openForRead(documentKey);
  try {
    return await readFileBytesForPrint(
      File(opened.path),
      maxUnknownSizeBytes: maxUnknownSizeBytes,
      maxKnownSizeBytes: maxKnownSizeBytes,
    );
  } finally {
    try {
      await fileAccess.close(opened.handleId);
    } catch (error) {
      debugPrint('印刷用ファイルハンドルの解放: $error');
    }
  }
}

/// [file] から印刷用 PDF バイト列を読み込む。
///
/// サイズを取得できる通常ファイルは単一 [Uint8List] へ直接読み込み、
/// サイズを取得できない入力（パイプ・デバイス・サイズ 0 の仮想ファイル等）は
/// [maxUnknownSizeBytes] を上限として読み込む。
Future<Uint8List> readFileBytesForPrint(
  File file, {
  int maxUnknownSizeBytes = defaultMaxUnknownSizePrintBytes,
  int? maxKnownSizeBytes,
}) async {
  RangeError.checkNotNegative(maxUnknownSizeBytes, 'maxUnknownSizeBytes');
  final stat = await file.stat();
  if (stat.type == FileSystemEntityType.file && stat.size > 0) {
    return _readKnownSizeFile(
      file,
      maxUnknownSizeBytes: maxUnknownSizeBytes,
      maxKnownSizeBytes: maxKnownSizeBytes,
    );
  }
  return readBoundedStreamBytes(file.openRead(), maxBytes: maxUnknownSizeBytes);
}

/// サイズ不明の入力ストリームを [maxBytes] を上限として読み込む。
/// 上限を超えるチャンクを検出した時点で読み込みを打ち切り、[PdfPrintFailureReason.fileTooLarge] を送出する。
Future<Uint8List> readBoundedStreamBytes(
  Stream<List<int>> stream, {
  int maxBytes = defaultMaxUnknownSizePrintBytes,
}) async {
  RangeError.checkNotNegative(maxBytes, 'maxBytes');
  final builder = BytesBuilder(copy: false);
  var totalBytes = 0;
  await for (final chunk in stream) {
    if (chunk.isEmpty) continue;
    if (chunk.length > maxBytes - totalBytes) {
      throw PdfPrintException(
        PdfPrintFailureReason.fileTooLarge,
        'Input stream exceeded print size limit ($maxBytes bytes)',
      );
    }
    builder.add(chunk);
    totalBytes += chunk.length;
  }
  return builder.takeBytes();
}

Future<Uint8List> _readKnownSizeFile(
  File file, {
  required int maxUnknownSizeBytes,
  required int? maxKnownSizeBytes,
}) async {
  final raf = await file.open();
  try {
    final int length;
    try {
      length = await raf.length();
    } on FileSystemException {
      return await _readRandomAccessFileBounded(
        raf,
        maxBytes: maxUnknownSizeBytes,
      );
    }
    if (length <= 0) {
      return await _readRandomAccessFileBounded(
        raf,
        maxBytes: maxUnknownSizeBytes,
      );
    }

    if (maxKnownSizeBytes != null && length > maxKnownSizeBytes) {
      throw const PdfPrintException(PdfPrintFailureReason.fileTooLarge);
    }
    final buffer = Uint8List(length);
    var offset = 0;
    while (offset < length) {
      final read = await raf.readInto(buffer, offset, length);
      if (read == 0) {
        return Uint8List.sublistView(buffer, 0, offset);
      }
      offset += read;
    }

    // 読み込み中にファイルが伸長していないか確認する。
    final extraByte = await raf.readByte();
    if (extraByte == -1) {
      return buffer;
    }
    if (length >= maxUnknownSizeBytes) {
      throw PdfPrintException(
        PdfPrintFailureReason.fileTooLarge,
        'PDF file grew beyond known size ($length bytes) while reading',
      );
    }
    final builder = BytesBuilder(copy: false)
      ..add(buffer)
      ..addByte(extraByte);
    return await _appendRandomAccessFileBounded(
      raf,
      builder,
      initialBytes: length + 1,
      maxBytes: maxUnknownSizeBytes,
    );
  } finally {
    await raf.close();
  }
}

Future<Uint8List> _readRandomAccessFileBounded(
  RandomAccessFile raf, {
  required int maxBytes,
}) => _appendRandomAccessFileBounded(
  raf,
  BytesBuilder(copy: false),
  initialBytes: 0,
  maxBytes: maxBytes,
);

Future<Uint8List> _appendRandomAccessFileBounded(
  RandomAccessFile raf,
  BytesBuilder builder, {
  required int initialBytes,
  required int maxBytes,
}) async {
  var totalBytes = initialBytes;
  while (true) {
    final remaining = maxBytes - totalBytes;
    final toRead = remaining < _unknownSizeReadChunkBytes
        ? remaining + 1
        : _unknownSizeReadChunkBytes;
    final chunk = await raf.read(toRead);
    if (chunk.isEmpty) {
      return builder.takeBytes();
    }
    if (chunk.length > remaining) {
      throw PdfPrintException(
        PdfPrintFailureReason.fileTooLarge,
        'Input exceeded print size limit ($maxBytes bytes)',
      );
    }
    builder.add(chunk);
    totalBytes += chunk.length;
  }
}

/// 外部印刷パッケージを隔離するアダプター境界。
abstract interface class PdfPrintAdapter {
  /// 検証済み PDF バイト列を OS の印刷ダイアログへ渡す。
  /// 印刷完了時は `true`、利用者によるキャンセル時は `false` を返す。
  Future<bool> printBytes({
    required Uint8List bytes,
    required String documentName,
  });
}

/// `printing` パッケージ（Android: PrintManager / iOS: UIPrintInteractionController）
/// を使う既定アダプター。
class PrintingPdfAdapter implements PdfPrintAdapter {
  const PrintingPdfAdapter();

  @override
  Future<bool> printBytes({
    required Uint8List bytes,
    required String documentName,
  }) {
    final jobName = documentName.trim().isEmpty ? 'PDF' : documentName.trim();
    return Printing.layoutPdf(
      name: jobName,
      dynamicLayout: false,
      onLayout: (_) => bytes,
    );
  }
}

/// 表示中の PDF を検証し、OS の印刷ダイアログで印刷するサービス。
class PdfPrintService {
  const PdfPrintService({this.adapter = const PrintingPdfAdapter()});

  final PdfPrintAdapter adapter;

  /// [source] から PDF バイト列を読み込み、検証したうえで印刷する。
  Future<PdfPrintStatus> printDocument(PrintDocumentSource source) async {
    final Uint8List bytes;
    try {
      bytes = await source.loadBytes();
    } on PdfPrintException {
      rethrow;
    } on PlatformException catch (error) {
      throw PdfPrintException(_classifyFileAccessError(error), error);
    } on FileSystemException catch (error) {
      throw PdfPrintException(_classifyFileSystemError(error), error);
    } catch (error) {
      throw PdfPrintException(PdfPrintFailureReason.fileReadFailed, error);
    }

    return printBytes(bytes: bytes, documentName: source.name);
  }

  /// PDF バイト列を検証したうえで OS の印刷ダイアログへ渡す。
  Future<PdfPrintStatus> printBytes({
    required Uint8List bytes,
    required String documentName,
  }) async {
    final issue = validatePdfForPrint(bytes);
    if (issue != null) {
      throw PdfPrintException(switch (issue) {
        PdfPrintIssue.empty => PdfPrintFailureReason.empty,
        PdfPrintIssue.unreadable => PdfPrintFailureReason.unreadable,
        PdfPrintIssue.passwordProtected =>
          PdfPrintFailureReason.passwordProtected,
      });
    }

    try {
      final printed = await adapter.printBytes(
        bytes: bytes,
        documentName: documentName,
      );
      return printed ? PdfPrintStatus.printed : PdfPrintStatus.cancelled;
    } on PdfPrintException {
      rethrow;
    } on MissingPluginException catch (error) {
      throw PdfPrintException(PdfPrintFailureReason.unavailable, error);
    } on PlatformException catch (error) {
      throw PdfPrintException(_classifyPlatformPrintError(error), error);
    } catch (error) {
      throw PdfPrintException(_classifyNativePrintError(error), error);
    }
  }
}

PdfPrintFailureReason _classifyFileAccessError(PlatformException error) =>
    switch (error.code) {
      'permission_lost' => PdfPrintFailureReason.fileAccessDenied,
      'not_found' => PdfPrintFailureReason.fileNotFound,
      _ => PdfPrintFailureReason.fileReadFailed,
    };

PdfPrintFailureReason _classifyFileSystemError(FileSystemException error) {
  final code = error.osError?.errorCode;
  // POSIX ENOENT (2) / EACCES (13) / EPERM (1)
  if (code == 2) return PdfPrintFailureReason.fileNotFound;
  if (code == 1 || code == 13) return PdfPrintFailureReason.fileAccessDenied;
  return PdfPrintFailureReason.fileReadFailed;
}

PdfPrintFailureReason _classifyPlatformPrintError(PlatformException error) {
  final combined = '${error.code} ${error.message ?? ''}'.toLowerCase();
  return _classifyPrintMessage(combined);
}

PdfPrintFailureReason _classifyNativePrintError(Object error) =>
    _classifyPrintMessage(error.toString().toLowerCase());

PdfPrintFailureReason _classifyPrintMessage(String message) {
  if (message.contains('password') ||
      message.contains('encrypt') ||
      message.contains('locked')) {
    return PdfPrintFailureReason.passwordProtected;
  }
  if (message.contains('unable to load') ||
      message.contains('invalid pdf') ||
      message.contains('corrupt') ||
      message.contains('damaged') ||
      message.contains('malformed')) {
    return PdfPrintFailureReason.unreadable;
  }
  if (message.contains('not available') ||
      message.contains('unavailable') ||
      message.contains('not supported') ||
      message.contains('unsupported')) {
    return PdfPrintFailureReason.unavailable;
  }
  return PdfPrintFailureReason.failed;
}
