import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/platform/file_access.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The Android system picker is covered by SystemPickerTest (androidTest, #257).
  // Grant revocation and restart are manual device tests.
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
    final keys = [key];
    if (Platform.isIOS) {
      if (original.path.startsWith('/private/var/')) {
        keys.add(
          Uri.file(original.path.substring('/private'.length)).toString(),
        );
      } else if (original.path.startsWith('/var/')) {
        keys.add(Uri.file('/private${original.path}').toString());
      }
    }

    await original.writeAsBytes([1, 2, 3, 4]);
    await source.writeAsBytes([9, 8]);
    await original.copy(snapshot.path);
    expect(await access.isAccessible(key), isTrue);

    final closedHandles = <String>{};
    for (final candidate in keys) {
      final opened = await access.openForRead(candidate);
      try {
        expect(await File(opened.path).readAsBytes(), [1, 2, 3, 4]);
      } finally {
        await access.close(opened.handleId);
        closedHandles.add(opened.handleId);
      }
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
      expect(closedHandles, isNot(contains(reopened.handleId)));
      expect(await File(reopened.path).readAsBytes(), [9, 8]);
      expect(await original.readAsBytes(), [9, 8]);
      expect(await source.readAsBytes(), [9, 8]);
    } finally {
      await access.close(reopened.handleId);
    }

    await access.forget(key);
    expect(await access.persistedDocumentKeys(), isNot(contains(key)));
    await original.delete();
    for (final candidate in keys) {
      expect(await access.isAccessible(candidate), isFalse);
      await expectLater(
        access.openForRead(candidate),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'not_found'),
        ),
      );
    }
  }, skip: !Platform.isAndroid && !Platform.isIOS);
}
