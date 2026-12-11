import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/ocr/ocr_adapter.dart';

const _enabled = bool.fromEnvironment('OCR_POC');
const _expectUnavailable = bool.fromEnvironment('OCR_EXPECT_UNAVAILABLE');
const _installModel = bool.fromEnvironment('OCR_INSTALL_MODEL');
const _availabilityOnly = bool.fromEnvironment('OCR_AVAILABILITY_ONLY');
const _triggerVariant = String.fromEnvironment('OCR_TRIGGER_VARIANT');
const _allowDeferredModel = bool.fromEnvironment('OCR_ALLOW_DEFERRED_MODEL');
const _baseline = bool.fromEnvironment('OCR_BASELINE');
const _longText = bool.fromEnvironment('OCR_LONG_TEXT');
const _width = 1200;
const _height = 240;
const _longWidth = 1440;
const _maxLogChunkChars = 600;

typedef _OcrFixture = ({
  String id,
  String scenario,
  String text,
  String family,
  FontWeight weight,
  double size,
  int width,
  int? height,
  double? lineHeight,
});

const List<_OcrFixture> _fixtures = [
  (
    id: 'regular',
    scenario: 'short',
    text: '日本語の文字認識を確認します。',
    family: 'sans-serif',
    weight: FontWeight.normal,
    size: 54.0,
    width: _width,
    height: _height,
    lineHeight: null,
  ),
  (
    id: 'bold',
    scenario: 'short',
    text: '東京駅で新幹線に乗ります。',
    family: 'serif',
    weight: FontWeight.bold,
    size: 66.0,
    width: _width,
    height: _height,
    lineHeight: null,
  ),
  (
    id: 'small',
    scenario: 'short',
    text: 'これは画像から読み取る練習です。',
    family: 'monospace',
    weight: FontWeight.normal,
    size: 36.0,
    width: _width,
    height: _height,
    lineHeight: null,
  ),
];

const List<_OcrFixture> _longFixtures = [
  (
    id: 'long_1',
    scenario: 'long',
    text:
        '四月から始まった地域図書館の電子資料整理計画について、これまでの調査結果と今後の課題をまとめます。'
        '館内に保管されている郷土史の冊子や広報誌は、発行年代が昭和三十年代から現在まで幅広く、紙の変色や綴じ目の劣化が進んでいる資料が少なくありません。'
        'そこで、来館者が端末上で快適に閲覧できるよう、高解像度スキャナで一冊ずつ取り込み、目次と見出しを付与した保存用ファイルを作成する方針を決めました。'
        '作業の優先順位は、閲覧請求の多い地域の地図集と戦前の学校沿革誌から着手することになっています。\n'
        '試験運用では、白黒二値化よりもグレースケールで保存した方が細かなルビや古い明朝体の判読性が保たれることが分かりました。'
        'また、見開きページを自動で左右に分割する処理を加えると、小型画面でも拡大操作の回数が減り、高齢の利用者からも読みやすいとの感想が多く寄せられました。'
        '文字検索の精度を高めるためには、傾き補正と余白のトリミングを事前に行い、段組みの順序を崩さないように抽出することが重要です。\n'
        '運用面では、館内ネットワークから外部へ資料データが送信されない設計を必須条件としています。'
        '寄贈資料には個人の住所や連絡先が記された冊子も含まれるため、端末内で完結する文字認識と検索索引の生成を徹底し、作業完了後の一時ファイルは確実に消去する手順を定めました。'
        '秋までに三百冊の試験公開を目指し、職員向けの手順書と点検表を今月中に改訂する予定です。'
        '併せて、閲覧端末の画面輝度や文字サイズの初期設定を見直し、視覚に不安のある方でも迷わず操作できる案内表示を入口付近に設置します。',
    family: 'sans-serif',
    weight: FontWeight.normal,
    size: 34.0,
    width: _longWidth,
    height: null,
    lineHeight: 1.45,
  ),
  (
    id: 'long_2',
    scenario: 'long',
    text:
        '秋の連休を利用して、長野県から北陸方面へ普通列車と特急を乗り継ぐ三日間の旅に出かけました。'
        '初日の朝は霧が立ち込める松本駅を出発し、車窓から色づき始めたカラマツ林と北アルプスの稜線を眺めながら大糸線を北上しました。'
        '途中の小さな無人駅で下車し、湧き水で打った手打ち蕎麦と山菜の天ぷらを味わったあと、川沿いの遊歩道をゆっくり散策しました。'
        '澄んだ空気の中で聞く瀬音は心地よく、普段の慌ただしさを忘れさせてくれます。'
        '夕方には山の温泉宿に到着し、檜の湯船に浸かりながら赤い紅葉に染まる渓谷を静かに見下ろしました。\n'
        '二日目は日本海側へ抜けて金沢の古い茶屋街と工芸博物館を訪ねました。'
        '展示室には加賀友禅の繊細な染色技法や、漆を幾重にも塗り重ねた器が並び、職人たちが季節の草花をどのように意匠へ落とし込んできたのかを間近に学ぶことができました。'
        '昼過ぎににわか雨が降ったため、格子戸の残る町家を改装した喫茶店に入り、焙じ茶と栗蒸し羊羹をいただきながら旅の記録をノートに書き留めました。\n'
        '最終日は早朝の近江町市場で甘えびや喉黒の干物を眺め、土産に棒茶と和紙の栞を選びました。'
        '帰りの新幹線では窓際の席を確保でき、富山湾の穏やかな水面から雪化粧を始めた立山連峰まで一望できたのが何よりの思い出です。'
        '次は春の雪解けの時期に、能登半島の棚田や海沿いのローカル線にも足を延ばしてみたいと考えています。'
        '季節ごとに表情を変える風景を写真と文章で丁寧に残すことが、旅を重ねる楽しみになっています。'
        '帰宅後に整理した切符や入場券を台紙へ貼り付けると、道中で出会った人々の笑顔まで鮮やかに蘇ってきます。',
    family: 'sans-serif',
    weight: FontWeight.normal,
    size: 34.0,
    width: _longWidth,
    height: null,
    lineHeight: 1.45,
  ),
  (
    id: 'long_3',
    scenario: 'long',
    text:
        '週末の台所で時間をかけて出汁を引く習慣を始めてから、毎日の食卓がぐっと穏やかなものになりました。'
        '前日の夜に利尻昆布を鍋の水に浸しておき、翌朝弱火でじっくり温めて沸騰直前に取り出します。'
        'そこへ削りたての鰹節をひと握り加え、火を止めて静かに沈むのを待つと、台所いっぱいに澄んだ香りが広がります。'
        '一番出汁は吸い物や茶碗蒸しに使い、残った昆布と鰹節は醤油とみりんで甘辛く煮詰めて自家製の佃煮にすると無駄がありません。'
        '小さな保存瓶に詰めて冷蔵庫へ入れておけば、忙しい平日の朝ごはんにも重宝します。\n'
        '午後は近所の商店街にある小さな古書店を巡るのが楽しみです。'
        '棚の奥から背表紙の焼けた植物図鑑や昔の建築雑誌を見つけ出すと、当時の印刷の風合いや手書きの挿絵に思わず見入ってしまいます。'
        '店主と最近の入荷について少し言葉を交わし、文庫本を二冊だけ鞄に入れて帰路につきます。'
        '帰宅後は鉄瓶で湯を沸かし、深煎りの珈琲をゆっくり落としながら最初の数十ページをめくるのが至福のひとときです。\n'
        '暮らしの中で長く使う道具は、手入れを怠らないことで愛着が深まります。'
        '木のまな板は使い終えたらすぐに水で流して風通しのよい場所で乾かし、包丁は月に一度砥石で刃先を整えます。'
        '派手な流行を追いかけるよりも、自分の手に馴染む器や布巾を少しずつ選び、季節の移ろいに合わせて献立を工夫する方が、心にも時間にもゆとりが生まれると感じています。'
        '来週は旬の蓮根と里芋を買い求め、根菜たっぷりの筑前煮を仕込むつもりです。'
        '湯気の立つ大鉢を囲んで家族と今日あった出来事を語り合う時間を、これからも大切にしていきたいと思います。',
    family: 'sans-serif',
    weight: FontWeight.normal,
    size: 34.0,
    width: _longWidth,
    height: null,
    lineHeight: 1.45,
  ),
];

Future<({int width, int height})> _writeImage(
  File file, {
  required String text,
  required String family,
  required FontWeight weight,
  required double size,
  int width = _width,
  int? height,
  double? lineHeight,
}) async {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        color: Colors.black,
        fontFamily: family,
        fontWeight: weight,
        fontSize: size,
        height: lineHeight,
      ),
    ),
    locale: const Locale('ja', 'JP'),
    textDirection: TextDirection.ltr,
  );
  final int imageHeight;
  final ui.Picture picture;
  try {
    painter.layout(maxWidth: (width - 96).toDouble());
    imageHeight = height ?? (painter.height.ceil() + 96);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
    painter.paint(canvas, const Offset(48, 48));
    picture = recorder.endRecording();
  } finally {
    painter.dispose();
  }
  try {
    final image = await picture.toImage(width, imageHeight);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await file.writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
  return (width: width, height: imageHeight);
}

void _emitSample(String tag, String id, Map<String, Object?> payload) {
  final encoded = base64Encode(utf8.encode(jsonEncode(payload)));
  if (encoded.length <= _maxLogChunkChars) {
    // The CI reporter computes raw and NFKC-normalized CER from this record.
    // ignore: avoid_print
    print('$tag $encoded');
    return;
  }
  final total = (encoded.length + _maxLogChunkChars - 1) ~/ _maxLogChunkChars;
  for (var i = 0; i < total; i++) {
    final start = i * _maxLogChunkChars;
    final end = start + _maxLogChunkChars > encoded.length
        ? encoded.length
        : start + _maxLogChunkChars;
    final chunk = encoded.substring(start, end);
    // ignore: avoid_print
    print('${tag}_CHUNK $id $i $total $chunk');
  }
}

Future<void> _runOcrFixture(
  PlatformOcrAdapter adapter,
  _OcrFixture fixture,
) async {
  expect((await adapter.availability()).state, OcrState.ready);
  final dir = await Directory.systemTemp.createTemp('ocr-poc-');
  try {
    final image = File('${dir.path}/sample.png');
    final dims = await _writeImage(
      image,
      text: fixture.text,
      family: fixture.family,
      weight: fixture.weight,
      size: fixture.size,
      width: fixture.width,
      height: fixture.height,
      lineHeight: fixture.lineHeight,
    );
    final imageBytes = await image.length();
    final result = await adapter.recognize(image.path);
    final actual = result.blocks.map((block) => block.text).join('\n');
    _emitSample('OCR_POC_SAMPLE', fixture.id, {
      'id': fixture.id,
      'scenario': fixture.scenario,
      'expected': fixture.text,
      'actual': actual,
      'imageBytes': imageBytes,
      'imageWidth': dims.width,
      'imageHeight': dims.height,
      'rawRgbaBytes': dims.width * dims.height * 4,
      'expectedChars': fixture.text.length,
      'actualChars': actual.length,
      'expectedUtf8Bytes': utf8.encode(fixture.text).length,
      'actualUtf8Bytes': utf8.encode(actual).length,
    });
    expect(result.blocks, isNotEmpty);
    for (final block in result.blocks) {
      expect(block.confidence, inInclusiveRange(0.0, 1.0));
      expect(block.corners, hasLength(4));
      for (final point in block.corners) {
        expect(point.dx, inInclusiveRange(0, dims.width));
        expect(point.dy, inInclusiveRange(0, dims.height));
      }
    }
  } finally {
    await dir.delete(recursive: true);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const adapter = PlatformOcrAdapter();

  if (_triggerVariant.isNotEmpty) {
    testWidgets('Android OCR download trigger: $_triggerVariant', (
      tester,
    ) async {
      await tester.pumpWidget(const SizedBox.shrink());
      switch (_triggerVariant) {
        case 'trigger-none':
          break;
        case 'trigger-client-only':
        case 'trigger-available-check':
          const channel = MethodChannel('pdfnoapp/ocr');
          await channel.invokeMethod<void>(_triggerVariant);
        default:
          fail('Unknown OCR trigger variant: $_triggerVariant');
      }
      await Future<void>.delayed(const Duration(minutes: 3));
    }, timeout: const Timeout(Duration(minutes: 5)));
    return;
  }

  if (_availabilityOnly) {
    testWidgets(
      'Android OCR availability without a download request',
      (tester) async {
        for (var sample = 0; sample <= 18; sample++) {
          if (sample > 0) {
            await Future<void>.delayed(const Duration(seconds: 10));
          }
          final status = await adapter.availability();
          expect(status.state, anyOf(OcrState.notDownloaded, OcrState.ready));
          expect(status.reason, isNull);
          debugPrintSynchronously(
            'OCR_POC_AVAILABILITY_ONLY_STATE ${status.state.name}',
          );
        }
      },
      skip: !_enabled,
      timeout: const Timeout(Duration(minutes: 5)),
    );
    return;
  }

  testWidgets(
    'iOS 15 hides the OCR action and shows the reason',
    (tester) async {
      final status = await adapter.availability();
      expect(status.reason, OcrUnavailableReason.unsupportedOs);
      await tester.pumpWidget(_verificationScreen(adapter, status));
      expect(find.byType(FilledButton), findsNothing);
      expect(find.text(iosJapaneseOcrUnavailable), findsOneWidget);
      await expectLater(
        adapter.recognize('/unused.png'),
        throwsA(
          isA<PlatformException>()
              .having((e) => e.code, 'code', 'unavailable')
              .having((e) => e.message, 'message', iosJapaneseOcrUnavailable),
        ),
      );
    },
    skip:
        !_enabled ||
        !_expectUnavailable ||
        _baseline ||
        _longText ||
        _installModel,
  );

  testWidgets(
    'Android OCR model setup',
    (tester) async {
      final initial = await adapter.availability();
      await tester.pumpWidget(_verificationScreen(adapter, initial));

      if (_allowDeferredModel && initial.state == OcrState.ready) {
        expect(find.text('文字認識を利用できます'), findsOneWidget);
        debugPrintSynchronously('OCR_POC_MODEL_DEFERRED_READY');
        debugPrintSynchronously('OCR_POC_MODEL_READY');
        return;
      }

      if (initial.reason == OcrUnavailableReason.noPlayServices) {
        expect(find.text('この端末では文字認識を利用できません'), findsOneWidget);
        expect(find.byType(FilledButton), findsNothing);
        expect((await adapter.ensureModel().single).reason, initial.reason);
        await expectLater(
          adapter.recognize('/unused.png'),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'unavailable',
            ),
          ),
        );
        debugPrintSynchronously('OCR_POC_NO_PLAY_SERVICES');
        return;
      }

      expect(
        initial.state,
        OcrState.notDownloaded,
        reason:
            'The model must start absent on a fresh AVD '
            '(reason=${initial.reason}, errorCode=${initial.errorCode})',
      );
      if (initial.reason == OcrUnavailableReason.offline) {
        expect(find.text('インターネットに接続してから再度お試しください'), findsOneWidget);
        debugPrintSynchronously('OCR_POC_MODEL_OFFLINE_REQUEST');
        expect((await adapter.ensureModel().last).reason, initial.reason);
        debugPrintSynchronously('OCR_POC_MODEL_OFFLINE');
        return;
      }
      expect(initial.reason, isNull);
      await tester.tap(find.text('ダウンロード'));
      await tester.pump();
      final setup = tester.state<_OcrModelSetupState>(
        find.byType(_OcrModelSetup),
      );
      final timer = Stopwatch()..start();
      while (find.text('文字認識を利用できます').evaluate().isEmpty &&
          timer.elapsed < const Duration(minutes: 6)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await tester.pump();
        final status = setup._status;
        if (status.state != OcrState.downloading &&
            status.state != OcrState.ready) {
          fail(
            'Model installation ended without reaching ready '
            '(state=${status.state}, reason=${status.reason}, '
            'errorCode=${status.errorCode})',
          );
        }
      }
      expect(
        find.text('文字認識を利用できます'),
        findsOneWidget,
        reason:
            'Timed out waiting for the model '
            '(errorCode=${setup._status.errorCode})',
      );
      final installed = await adapter.availability();
      expect(
        installed.state,
        OcrState.ready,
        reason:
            'Final availability check failed (errorCode=${installed.errorCode})',
      );
      debugPrintSynchronously('OCR_POC_MODEL_READY');
    },
    skip: !_enabled || !_installModel,
    timeout: const Timeout(Duration(minutes: 7)),
  );

  for (final fixture in _fixtures) {
    testWidgets(
      'Japanese OCR: ${fixture.id}',
      (tester) async {
        await _runOcrFixture(adapter, fixture);
      },
      skip:
          !_enabled ||
          _expectUnavailable ||
          _baseline ||
          _longText ||
          _installModel,
    );

    testWidgets('Japanese OCR baseline (ML Kit disabled): ${fixture.id}', (
      tester,
    ) async {
      expect(
        (await adapter.availability()).reason,
        OcrUnavailableReason.disabled,
      );
      final dir = await Directory.systemTemp.createTemp('ocr-poc-baseline-');
      try {
        final image = File('${dir.path}/sample.png');
        final dims = await _writeImage(
          image,
          text: fixture.text,
          family: fixture.family,
          weight: fixture.weight,
          size: fixture.size,
          width: fixture.width,
          height: fixture.height,
          lineHeight: fixture.lineHeight,
        );
        final imageBytes = await image.length();
        await expectLater(
          adapter.recognize(image.path),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'unavailable',
            ),
          ),
        );
        _emitSample('OCR_POC_BASELINE_SAMPLE', fixture.id, {
          'id': fixture.id,
          'scenario': fixture.scenario,
          'expected': fixture.text,
          'imageBytes': imageBytes,
          'imageWidth': dims.width,
          'imageHeight': dims.height,
          'rawRgbaBytes': dims.width * dims.height * 4,
          'expectedChars': fixture.text.length,
          'expectedUtf8Bytes': utf8.encode(fixture.text).length,
        });
      } finally {
        await dir.delete(recursive: true);
      }
    }, skip: !_enabled || !_baseline);
  }

  for (final fixture in _longFixtures) {
    testWidgets(
      'Japanese OCR long text: ${fixture.id}',
      (tester) async {
        await _runOcrFixture(adapter, fixture);
      },
      skip:
          !_enabled ||
          _expectUnavailable ||
          _baseline ||
          !_longText ||
          _installModel,
    );
  }
}

Widget _verificationScreen(OcrAdapter adapter, OcrAvailability initial) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: _OcrModelSetup(adapter: adapter, initial: initial),
      ),
    ),
  );
}

class _OcrModelSetup extends StatefulWidget {
  const _OcrModelSetup({required this.adapter, required this.initial});

  final OcrAdapter adapter;
  final OcrAvailability initial;

  @override
  State<_OcrModelSetup> createState() => _OcrModelSetupState();
}

class _OcrModelSetupState extends State<_OcrModelSetup> {
  late OcrAvailability _status = widget.initial;
  StreamSubscription<OcrAvailability>? _download;
  bool _cancelling = false;

  void _start() {
    setState(() => _status = const OcrAvailability(OcrState.downloading));
    _download = widget.adapter.ensureModel().listen(
      (status) {
        if (status.totalBytes case final bytes?) {
          debugPrintSynchronously(
            'OCR_POC_MODEL_PROGRESS ${status.bytesDownloaded}/$bytes',
          );
        }
        setState(() => _status = status);
      },
      onError: (Object error) {
        final errorCode = switch (error) {
          PlatformException(details: {'errorCode': final int code}) => code,
          _ => null,
        };
        setState(
          () => _status = OcrAvailability(
            OcrState.unavailable,
            reason: OcrUnavailableReason.downloadFailed,
            errorCode: errorCode,
          ),
        );
      },
      onDone: () => _download = null,
    );
  }

  Future<void> _cancel() async {
    setState(() => _cancelling = true);
    await _download?.cancel();
    _download = null;
    if (!mounted) {
      return;
    }
    final status = await widget.adapter.availability();
    if (mounted) {
      setState(() {
        _status = status;
        _cancelling = false;
      });
    }
  }

  @override
  void dispose() {
    unawaited(_download?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_status.state == OcrState.ready) {
      return const Text('文字認識を利用できます');
    }
    if (_status.state == OcrState.downloading) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LinearProgressIndicator(value: _status.progress),
          if (_status.progress case final progress?)
            Text('${(progress * 100).round()}%'),
          TextButton(
            onPressed: _cancelling ? null : _cancel,
            child: const Text('キャンセル'),
          ),
        ],
      );
    }
    if (_status.reason == OcrUnavailableReason.unsupportedOs) {
      return const Text(iosJapaneseOcrUnavailable);
    }
    if (_status.reason == OcrUnavailableReason.noPlayServices ||
        _status.reason == OcrUnavailableReason.disabled) {
      return const Text('この端末では文字認識を利用できません');
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'OCR を使うには文字認識データ（数 MB〜十数 MB の見込み、Wi-Fi 推奨）を一度だけダウンロードします。'
          'ダウンロード後はオフラインで使えます。',
        ),
        if (_status.reason == OcrUnavailableReason.offline)
          const Text('インターネットに接続してから再度お試しください'),
        if (_status.reason == OcrUnavailableReason.downloadFailed)
          const Text('ダウンロードに失敗しました。再度お試しください。'),
        FilledButton(onPressed: _start, child: const Text('ダウンロード')),
      ],
    );
  }
}
