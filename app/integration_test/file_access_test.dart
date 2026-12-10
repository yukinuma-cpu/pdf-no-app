import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/platform/file_access.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // System picker, grant revocation, and restart are manual device tests.
  testWidgets('app-local original can be reopened and replaced', (
    tester,
  ) async {
    const access = FileAccess();
    final directory = await Directory.systemTemp.createTemp('p11');
    addTearDown(() async => directory.delete(recursive: true));
    final original = File('${directory.path}/original file.pdf');
    final source = File('${directory.path}/working.pdf');
    final snapshot = File('${directory.path}/snapshot.pdf');
    final key = original.uri.toString();

    await original.writeAsBytes([1, 2, 3, 4]);
    await source.writeAsBytes([9, 8]);
    await original.copy(snapshot.path);
    expect(await access.isAccessible(key), isTrue);

    final opened = await access.openForRead(key);
    try {
      expect(await File(opened.path).readAsBytes(), [1, 2, 3, 4]);
    } finally {
      await access.close(opened.handleId);
    }

    // A same-length update still differs from the edit's snapshot.
    await original.writeAsBytes([4, 3, 2, 1]);
    await expectLater(
      access.writeBack(key, source.path, expectedOriginal: snapshot.path),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'original_changed',
        ),
      ),
    );
    expect(await original.readAsBytes(), [4, 3, 2, 1]);
    await original.copy(snapshot.path);

    await access.writeBack(key, source.path, expectedOriginal: snapshot.path);
    expect(
      await access.recoverWriteBack(key),
      WriteBackRecoveryResult.resolved,
    );
    final reopened = await access.openForRead(key);
    try {
      expect(reopened.handleId, isNot(opened.handleId));
      expect(await File(reopened.path).readAsBytes(), [9, 8]);
      expect(await original.readAsBytes(), [9, 8]);
      expect(await source.readAsBytes(), [9, 8]);
    } finally {
      await access.close(reopened.handleId);
    }

    await access.forget(key);
    expect(await access.persistedDocumentKeys(), isNot(contains(key)));
    await original.delete();
    expect(await access.isAccessible(key), isFalse);
    await expectLater(
      access.openForRead(key),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'not_found'),
      ),
    );
  }, skip: !Platform.isAndroid && !Platform.isIOS);
}
