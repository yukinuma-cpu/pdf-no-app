import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';

import '../platform/file_access.dart';
import 'pdf_print_validator.dart';

/// OS 印刷ダイアログの結果。
enum PdfPrintStatus { printed, cancelled }

/// 印刷できない理由の分類。
enum PdfPrintFailureReason {
  empty,
  unreadable,
  passwordProtected,
  fileAccessDenied,
  fileNotFound,
  fileReadFailed,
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
    PdfPrintFailureReason.passwordProtected => 'パスワードで保護されたPDFは印刷できません。',
    PdfPrintFailureReason.fileAccessDenied =>
      'ファイルへのアクセス権限がないため印刷できません。PDFを選び直してください。',
    PdfPrintFailureReason.fileNotFound => 'PDFファイルが見つからないため印刷できません。',
    PdfPrintFailureReason.fileReadFailed => 'PDFファイルを読み込めないため印刷できません。',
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
  }) {
    return PrintDocumentSource(
      name: name,
      loadBytes: () => readDocumentBytes(fileAccess, documentKey),
    );
  }

  final String name;
  final Future<Uint8List> Function() loadBytes;
}

/// [FileAccessApi] 経由で PDF ファイルを全バイト読み込む。
/// Android SAF の `/proc/self/fd/N` でも安全に読めるようストリーム読み取りを使う。
Future<Uint8List> readDocumentBytes(
  FileAccessApi fileAccess,
  String documentKey,
) async {
  final opened = await fileAccess.openForRead(documentKey);
  try {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in File(opened.path).openRead()) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  } finally {
    try {
      await fileAccess.close(opened.handleId);
    } catch (error) {
      debugPrint('印刷用ファイルハンドルの解放: $error');
    }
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
