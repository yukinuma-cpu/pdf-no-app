// On iOS 18 and later, the first PDF that needs a Chinese system font makes
// the app rebuild PingFang as TrueType (AppDelegate.swift, OutlineFontBuilder),
// which takes seconds. The build runs off the main thread; this checks that the
// app keeps drawing frames and handling taps meanwhile, and records how long
// the build takes and how much memory the process uses.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('UI keeps responding while a CJK system font is rebuilt', (
    tester,
  ) async {
    if (!Platform.isIOS) {
      markTestSkipped('iOS only');
      return;
    }
    final caches = await getApplicationCacheDirectory();
    final cache = Directory('${caches.path}/system-cjk-fonts');
    if (cache.existsSync()) cache.deleteSync(recursive: true);

    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                StatefulBuilder(
                  builder: (context, setState) => ElevatedButton(
                    key: const Key('tap'),
                    onPressed: () => setState(() => taps++),
                    child: Text('taps $taps'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final timings = <FrameTiming>[];
    void onTimings(List<FrameTiming> list) => timings.addAll(list);
    SchedulerBinding.instance.addTimingsCallback(onTimings);

    final rssBefore = ProcessInfo.currentRss;
    var rssPeak = rssBefore;
    final watch = Stopwatch()..start();
    String? path;
    var done = false;
    Duration? buildTime;
    const channel = MethodChannel('pdfnoapp/system_fonts');
    final call = channel
        .invokeMethod<String>('fontFile', {'name': 'PingFangSC-Regular'})
        .then((value) {
          path = value;
          buildTime = watch.elapsed;
          done = true;
        });

    // Tap and wait for the next frame until the font is ready. If the main
    // thread were busy with the build, frames (and so these rounds) would stall.
    final rounds = <int>[];
    var missed = 0;
    while (!done && watch.elapsed < const Duration(seconds: 60)) {
      final before = taps;
      final round = Stopwatch()..start();
      await tester.tap(find.byKey(const Key('tap')));
      await tester.pump(const Duration(milliseconds: 16));
      rounds.add(round.elapsedMilliseconds);
      if (taps != before + 1) missed++;
      final rss = ProcessInfo.currentRss;
      if (rss > rssPeak) rssPeak = rss;
    }
    await call;
    await tester.pump(const Duration(milliseconds: 100));
    SchedulerBinding.instance.removeTimingsCallback(onTimings);

    final rebuilt =
        cache.existsSync() &&
        cache.listSync().any((f) => f.path.endsWith('.ttf'));
    final sorted = [...rounds]..sort();
    int pct(double p) =>
        sorted.isEmpty ? 0 : sorted[((sorted.length - 1) * p).round()];
    final worstFrame = timings.isEmpty
        ? 0
        : timings
              .map((t) => t.totalSpan.inMilliseconds)
              .reduce((a, b) => a > b ? a : b);
    const mb = 1024 * 1024;
    // ignore: avoid_print
    print(
      '[font-build] rebuilt=$rebuilt time=${buildTime?.inMilliseconds}ms '
      'rounds=${rounds.length} taps=$taps missed=$missed '
      'round p50=${pct(0.5)}ms p95=${pct(0.95)}ms max=${pct(1)}ms '
      'frames=${timings.length} worstFrame=${worstFrame}ms '
      'rss=${rssBefore ~/ mb}MB peak=${rssPeak ~/ mb}MB '
      '(+${(rssPeak - rssBefore) ~/ mb}MB) path=$path',
    );

    expect(path, isNotNull);
    expect(missed, 0, reason: 'every tap during the build must be handled');
    if (rebuilt) {
      expect(rounds, isNotEmpty);
      // Debug build on a simulator: a frame normally takes well under 100 ms.
      // A main thread blocked by the build would stall for seconds.
      expect(pct(1), lessThan(1000), reason: 'a tap waited too long');
      expect(worstFrame, lessThan(1000), reason: 'a frame took too long');
    }
  });
}
