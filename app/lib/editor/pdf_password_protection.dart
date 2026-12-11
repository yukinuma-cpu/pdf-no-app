import 'dart:io';
import 'dart:typed_data';

import '../src/rust/api/password_api.dart';
import 'pdf_save_options.dart';

typedef PdfEncryptor = Future<Uint8List> Function({
  required List<int> input,
  required String userPassword,
  String? ownerPassword,
  required bool print,
  required bool copy,
  required bool modify,
  required bool annotate,
  required bool fillForms,
  required bool extractAccessibility,
  required bool assemble,
  required bool printHigh,
});

Future<void> protectSavedPdf(
  String path,
  PdfProtection protection, {
  PdfEncryptor encrypt = encryptPdf,
}) async {
  final file = File(path);
  final encrypted = await encrypt(
    input: await file.readAsBytes(),
    userPassword: protection.password,
    print: protection.print,
    copy: protection.copy,
    modify: protection.modify,
    annotate: protection.modify,
    fillForms: protection.modify,
    extractAccessibility: true,
    assemble: protection.modify,
    printHigh: protection.print,
  );
  // The caller owns a temporary file and publishes it after encryption succeeds.
  await file.writeAsBytes(encrypted, flush: true);
}
