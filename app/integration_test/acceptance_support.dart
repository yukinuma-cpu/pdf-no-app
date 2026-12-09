import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

const stepTimeout = Duration(seconds: 10);

void logTimeout(String step) {
  final labels = find
      .byType(Text)
      .evaluate()
      .map((element) => (element.widget as Text).data)
      .whereType<String>();
  final pages = labels.where(RegExp(r'^\d+ / \d+$').hasMatch).toList();
  final snackBars = find
      .descendant(of: find.byType(SnackBar), matching: find.byType(Text))
      .evaluate()
      .map((element) => (element.widget as Text).data)
      .toList();
  final viewers = find.byType(PdfViewer).evaluate().map((element) {
    final controller = (element.widget as PdfViewer).controller;
    return controller != null && controller.isReady
        ? '${controller.pageNumber} / ${controller.pageCount}, zoom=${controller.currentZoom}'
        : 'loading';
  }).toList();
  final tabs = find.byType(InputChip).evaluate().map((element) {
    final chip = element.widget as InputChip;
    return '${(chip.label as Text).data} (selected=${chip.selected})';
  }).toList();
  debugPrint(
    'Viewer timeout ($step): page labels=$pages, controllers=$viewers, '
    'tabs=$tabs, SnackBars=$snackBars, labels=${labels.toList()}',
  );
}

Future<T> bounded<T>(Future<T> future, String step) => future.timeout(
  stepTimeout,
  onTimeout: () {
    logTimeout(step);
    throw TimeoutException(step, stepTimeout);
  },
);

Future<bool> pumpUntil(
  WidgetTester tester,
  String step,
  FutureOr<bool> Function() done, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final elapsed = Stopwatch()..start();
  do {
    final remaining = timeout - elapsed.elapsed;
    if (remaining <= Duration.zero) break;
    try {
      // pump 自体には timeout を掛けない。打ち切ると pump が裏で走り続け、
      // 後続の expect と「Guarded function conflict」になる。
      await tester.pump(const Duration(milliseconds: 100));
      final remainingAfterPump = timeout - elapsed.elapsed;
      if (remainingAfterPump <= Duration.zero) break;
      if (await Future.sync(done).timeout(remainingAfterPump)) return true;
    } on TimeoutException {
      break;
    }
  } while (elapsed.elapsed < timeout);
  logTimeout(step);
  return false;
}

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  await pumpUntil(
    tester,
    finder.describeMatch(Plurality.one),
    () => finder.evaluate().isNotEmpty,
  );
  expect(finder, findsOneWidget);
}

Future<void> tap(WidgetTester tester, Finder target) =>
    bounded(tester.tap(target), 'tap ${target.describeMatch(Plurality.one)}');

Future<void> settle(WidgetTester tester) async {
  expect(
    await pumpUntil(
      tester,
      'scheduled frames to settle',
      () => !tester.binding.hasScheduledFrame,
      timeout: stepTimeout,
    ),
    isTrue,
    reason: 'Scheduled frames did not settle within $stepTimeout',
  );
}

/// Save images in the app cache so CI can collect them after flutter test.
Future<Future<void> Function(String)> screenshots(WidgetTester tester) async {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  try {
    final cache = await bounded(
      getTemporaryDirectory(),
      'locate screenshot cache',
    );
    final folder = Directory('${cache.path}/m1-screenshots');
    await bounded(
      folder.create(recursive: true),
      'create screenshot directory',
    );
    if (Platform.isAndroid) {
      await bounded(
        binding.convertFlutterSurfaceToImage(),
        'convert screenshot surface',
      );
      await bounded(tester.pump(), 'draw screenshot surface');
    }
    return (name) async {
      try {
        final bytes = await bounded(
          binding.takeScreenshot(name),
          'take screenshot $name',
        );
        await bounded(
          File('${folder.path}/$name.png').writeAsBytes(bytes),
          'save screenshot $name',
        );
      } catch (error) {
        debugPrint('スクリーンショット $name: $error');
      }
    };
  } catch (error) {
    debugPrint('スクリーンショットの初期化: $error');
    return (_) async {};
  }
}
