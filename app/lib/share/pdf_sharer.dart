import 'dart:io';

import 'package:flutter/services.dart';
import 'package:printing/printing.dart';

import '../editor/pdf_action_messages.dart';
import '../l10n/app_localizations.dart';
import '../platform/file_access.dart';
import '../print/pdf_print_validator.dart';
import '../print/pdf_printer.dart';

/// OS 共有シートの結果。
enum PdfShareStatus { shared, cancelled }

/// 共有できない理由の分類。
enum PdfShareFailureReason {
  empty,
  unreadable,
  fileAccessDenied,
  fileNotFound,
  fileReadFailed,
  fileTooLarge,
  unavailable,
  failed,
}

/// 共有失敗時の例外。UI は [userMessage] を SnackBar 等に表示する。
class PdfShareException implements Exception {
  const PdfShareException(this.reason, [this.cause]);

  final PdfShareFailureReason reason;
  final Object? cause;

  String userMessage(AppLocalizations l10n) {
    final error = cause;
    if (error is PlatformException &&
        (reason == PdfShareFailureReason.fileReadFailed ||
            reason == PdfShareFailureReason.fileAccessDenied ||
            reason == PdfShareFailureReason.fileNotFound)) {
      final message = pdfReadMessage(l10n, error.code);
      if (message != null) return message;
    }
    return switch (reason) {
      PdfShareFailureReason.empty => l10n.shareEmptyPdf,
      PdfShareFailureReason.unreadable => l10n.shareUnreadablePdf,
      PdfShareFailureReason.fileAccessDenied => l10n.sharePdfAccessDenied,
      PdfShareFailureReason.fileNotFound => l10n.sharePdfNotFound,
      PdfShareFailureReason.fileReadFailed => l10n.sharePdfReadFailed,
      PdfShareFailureReason.fileTooLarge => l10n.sharePdfTooLarge,
      PdfShareFailureReason.unavailable => l10n.shareUnavailable,
      PdfShareFailureReason.failed => l10n.sharePdfFailed,
    };
  }

  @override
  String toString() => 'PdfShareException($reason, cause: $cause)';
}

/// OS の共有シートへ渡す PDF ファイル名を正規化する。
///
/// パス区切り文字（`/`、`\`）と制御文字を除去し、拡張子 `.pdf` を保証する。
/// 有効なファイル名が残らない場合は `document.pdf` を返す。
String normalizeShareFilename(
  String displayName, {
  String fallback = 'document.pdf',
}) {
  final cleaned = displayName
      .replaceAll(RegExp(r'[/\\\x00-\x1f\x7f-\x9f]'), '')
      .trim();
  final stem = cleaned
      .replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '')
      .trim();
  if (stem.isEmpty || RegExp(r'^\.+$').hasMatch(stem)) {
    return fallback;
  }
  return '$stem.pdf';
}

/// 共有対象ドキュメントの取得元。
class ShareDocumentSource {
  const ShareDocumentSource({
    required this.name,
    required this.loadBytes,
    this.isPasswordProtected = false,
  });

  /// [FileAccessApi] から独立した読み取りハンドルを開いて PDF バイト列を読み込む。
  factory ShareDocumentSource.fromFileAccess({
    required FileAccessApi fileAccess,
    required String documentKey,
    required String name,
    bool isPasswordProtected = false,
    int maxUnknownSizeBytes = defaultMaxUnknownSizePrintBytes,
  }) {
    return ShareDocumentSource(
      name: name,
      isPasswordProtected: isPasswordProtected,
      loadBytes: () => readDocumentBytes(
        fileAccess,
        documentKey,
        maxUnknownSizeBytes: maxUnknownSizeBytes,
        maxKnownSizeBytes: maxUnknownSizeBytes,
      ),
    );
  }

  final String name;
  final Future<Uint8List> Function() loadBytes;
  final bool isPasswordProtected;
}

/// 読み込み・検証済みの共有用 PDF データ。
class PreparedSharePdf {
  const PreparedSharePdf({
    required this.bytes,
    required this.filename,
    required this.isPasswordProtected,
  });

  final Uint8List bytes;
  final String filename;
  final bool isPasswordProtected;
}

/// 外部共有パッケージを隔離するアダプター境界。
abstract interface class PdfSharer {
  /// PDF バイト列を OS の共有シートへ渡す。
  /// 共有完了時は `true`、キャンセル時は `false` を返す。
  Future<bool> sharePdf({
    required Uint8List bytes,
    required String filename,
    Rect? bounds,
  });
}

/// `printing` パッケージ（Android: 共有インテント / iOS: UIActivityViewController）
/// を使う既定実装。
class PrintingPdfSharer implements PdfSharer {
  const PrintingPdfSharer();

  @override
  Future<bool> sharePdf({
    required Uint8List bytes,
    required String filename,
    Rect? bounds,
  }) {
    return Printing.sharePdf(
      bytes: bytes,
      filename: normalizeShareFilename(filename),
      bounds: bounds,
    );
  }
}

/// 表示中の PDF を読み込み・検証し、OS の共有シートで共有するサービス。
class PdfShareService {
  const PdfShareService({this.sharer = const PrintingPdfSharer()});

  final PdfSharer sharer;

  /// [source] から PDF バイト列を読み込み、共有用に検証・正規化する。
  /// パスワード付き PDF は暗号化された元のファイルのまま共有できる。
  Future<PreparedSharePdf> loadAndValidate(ShareDocumentSource source) async {
    final Uint8List bytes;
    try {
      bytes = await source.loadBytes();
    } on PdfShareException {
      rethrow;
    } on PdfPrintException catch (error) {
      throw PdfShareException(_mapPrintExceptionReason(error.reason), error);
    } on PlatformException catch (error) {
      throw PdfShareException(_classifyFileAccessError(error), error);
    } on FileSystemException catch (error) {
      throw PdfShareException(_classifyFileSystemError(error), error);
    } catch (error) {
      throw PdfShareException(PdfShareFailureReason.fileReadFailed, error);
    }

    final issue = validatePdfForPrint(bytes);
    if (issue == PdfPrintIssue.empty) {
      throw const PdfShareException(PdfShareFailureReason.empty);
    }
    if (issue == PdfPrintIssue.unreadable) {
      throw const PdfShareException(PdfShareFailureReason.unreadable);
    }

    return PreparedSharePdf(
      bytes: bytes,
      filename: normalizeShareFilename(source.name),
      isPasswordProtected:
          source.isPasswordProtected ||
          issue == PdfPrintIssue.passwordProtected,
    );
  }

  /// [source] の PDF を OS の共有シートで共有する。
  /// パスワード付き PDF の場合は [confirmPasswordProtected] で事前確認する。
  Future<PdfShareStatus> shareDocument(
    ShareDocumentSource source, {
    Future<bool> Function()? confirmPasswordProtected,
    Rect? bounds,
  }) async {
    var confirmed = false;
    if (source.isPasswordProtected && confirmPasswordProtected != null) {
      confirmed = await confirmPasswordProtected();
      if (!confirmed) {
        return PdfShareStatus.cancelled;
      }
    }

    final prepared = await loadAndValidate(source);

    if (prepared.isPasswordProtected &&
        !confirmed &&
        confirmPasswordProtected != null) {
      final proceed = await confirmPasswordProtected();
      if (!proceed) {
        return PdfShareStatus.cancelled;
      }
    }

    return shareBytes(
      bytes: prepared.bytes,
      filename: prepared.filename,
      bounds: bounds,
    );
  }

  /// PDF バイト列を検証したうえで OS の共有シートへ渡す。
  Future<PdfShareStatus> shareBytes({
    required Uint8List bytes,
    required String filename,
    Rect? bounds,
  }) async {
    final issue = validatePdfForPrint(bytes);
    if (issue == PdfPrintIssue.empty) {
      throw const PdfShareException(PdfShareFailureReason.empty);
    }
    if (issue == PdfPrintIssue.unreadable) {
      throw const PdfShareException(PdfShareFailureReason.unreadable);
    }

    try {
      final shared = await sharer.sharePdf(
        bytes: bytes,
        filename: normalizeShareFilename(filename),
        bounds: bounds,
      );
      return shared ? PdfShareStatus.shared : PdfShareStatus.cancelled;
    } on PdfShareException {
      rethrow;
    } on MissingPluginException catch (error) {
      throw PdfShareException(PdfShareFailureReason.unavailable, error);
    } on PlatformException catch (error) {
      throw PdfShareException(_classifyPlatformShareError(error), error);
    } catch (error) {
      throw PdfShareException(_classifyNativeShareError(error), error);
    }
  }
}

PdfShareFailureReason _mapPrintExceptionReason(PdfPrintFailureReason reason) =>
    switch (reason) {
      PdfPrintFailureReason.empty => PdfShareFailureReason.empty,
      PdfPrintFailureReason.unreadable => PdfShareFailureReason.unreadable,
      PdfPrintFailureReason.fileAccessDenied =>
        PdfShareFailureReason.fileAccessDenied,
      PdfPrintFailureReason.fileNotFound => PdfShareFailureReason.fileNotFound,
      PdfPrintFailureReason.fileReadFailed =>
        PdfShareFailureReason.fileReadFailed,
      PdfPrintFailureReason.fileTooLarge => PdfShareFailureReason.fileTooLarge,
      PdfPrintFailureReason.unavailable => PdfShareFailureReason.unavailable,
      PdfPrintFailureReason.passwordProtected ||
      PdfPrintFailureReason.failed => PdfShareFailureReason.failed,
    };

PdfShareFailureReason _classifyFileAccessError(PlatformException error) =>
    switch (error.code) {
      'permission_lost' => PdfShareFailureReason.fileAccessDenied,
      'not_found' => PdfShareFailureReason.fileNotFound,
      _ => PdfShareFailureReason.fileReadFailed,
    };

PdfShareFailureReason _classifyFileSystemError(FileSystemException error) {
  final code = error.osError?.errorCode;
  // POSIX ENOENT (2) / EACCES (13) / EPERM (1)
  if (code == 2) {
    return PdfShareFailureReason.fileNotFound;
  }
  if (code == 1 || code == 13) {
    return PdfShareFailureReason.fileAccessDenied;
  }
  return PdfShareFailureReason.fileReadFailed;
}

PdfShareFailureReason _classifyPlatformShareError(PlatformException error) {
  final combined = '${error.code} ${error.message ?? ''}'.toLowerCase();
  return _classifyShareMessage(combined);
}

PdfShareFailureReason _classifyNativeShareError(Object error) =>
    _classifyShareMessage(error.toString().toLowerCase());

PdfShareFailureReason _classifyShareMessage(String message) {
  if (message.contains('not available') ||
      message.contains('unavailable') ||
      message.contains('not supported') ||
      message.contains('unsupported')) {
    return PdfShareFailureReason.unavailable;
  }
  return PdfShareFailureReason.failed;
}
