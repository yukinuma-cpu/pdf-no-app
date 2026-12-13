# P08 OCR 後処理の設計

> **範囲の決定（D-014、2026-12-11）**: 初期実装は本書のうち「基本的な読み順（横書き単段・段組み）」と「文字座標の補正」、および横書きの検索可能 PDF（§2f）に限定する。表（§2d）、項目と値（§2e）、高度な縦書き、歴史的文書向けの調整は初期対象外とし、本書は将来の拡張のために保存する。PaddleOCR は採用保留。

状態は調査・提案。対象は Android ML Kit、iOS Vision、比較中の PaddleOCR。認識器の出力を共通化し、読み順、文書構造、検索用テキスト層を端末上で生成する。

[P08 比較調査 §4B](p08-ocr-ondemand.md) と `lab/ocr-eval`（`52ee411`）を基準にする。依頼時に共有された現代の表・申込書・領収書の集計は CER 約 37–66%、順序を除く bag_f1 は 96.6–100%。この差から、評価した合成文書では読み順と構造の再構築が主な改善余地と推定する。文字の脱落、誤認識、縦書きの空結果は別に計測する。PaddleOCR 側は `lab/ocr-paddle` の比較結果を採用判定に用いる。

## 1. エンジン出力と中間表現

### Android ML Kit Text Recognition v2

| Java API | 軸平行矩形 / 四隅 | 角度・信頼度 | 言語 / 子要素 |
|---|---|---|---|
| [Text.TextBlock](https://developers.google.com/android/reference/com/google/mlkit/vision/text/Text.TextBlock) | 両方 | 公開 getter なし | BCP 47 / Line |
| [Text.Line](https://developers.google.com/android/reference/com/google/mlkit/vision/text/Text.Line) | 両方 | 両方 | BCP 47 / Element |
| [Text.Element](https://developers.google.com/android/reference/com/google/mlkit/vision/text/Text.Element) | 両方 | 両方 | BCP 47 / Symbol。空白区切り単位で、日本語の形態素境界は保証されない |
| [Text.Symbol](https://developers.google.com/android/reference/com/google/mlkit/vision/text/Text.Symbol) | 両方 | 両方 | BCP 47 / なし |

四隅は左上から時計回りで、透視歪みや画像外へのはみ出しがあり得る。矩形・四隅は null 可。角度は度、時計回り正、−180～180。言語の `und` は未判定。信頼度は 0–1 で、非バンドル版は Google Play 開発者サービス 22.30.XX 未満で欠測時に 0 を返すため、既知の欠測条件を区別する。非バンドル版の `getSymbols()` は公式 API 上で未提供。初期設計は Line/Element で動かし、SDK の更新時に実取得率を測る。OCR に渡した画像の回転指定も記録する。[Android ガイド](https://developers.google.com/ml-kit/vision/text-recognition/v2/android)

### iOS Apple Vision

`VNRecognizedTextObservation` の `boundingBox` は正規化された軸平行矩形。継承した四隅も取得できる。入力画像の向きを確定してから左下原点の点を `(x*W, (1-y)*H)` に変換する。候補の `confidence` は候補全体の値。選んだ言語やリクエストの言語設定を個別範囲の検出言語として扱わない。[観測 API](https://developer.apple.com/documentation/vision/vnrecognizedtextobservation) · [矩形観測 API](https://developer.apple.com/documentation/vision/vnrectangleobservation) · [候補 API](https://developer.apple.com/documentation/vision/vnrecognizedtext)

`VNRecognizedText.boundingBox(for: Range<String.Index>)` は throw または nil があり得る。`.fast` は文字精度、`.accurate` は単語精度で、後者に一文字の範囲を渡しても文字固有の位置は保証されない。現行評価の iOS 16 以上・Revision 3・`.accurate`・`ja-JP` では観測を行相当として保持し、単語相当の範囲矩形を必要時に取得する。日本語の区切り粒度と `.fast` の日本語可否は認識レベル・revision ごとに `supportedRecognitionLanguages()` と実出力で確認する。[範囲 API](https://developer.apple.com/documentation/vision/vnrecognizedtext/boundingbox%28for%3A%29) · [リクエスト API](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)

公開リクエストに縦書きを指定する設定は確認できず、上記の合成縦書き評価では空を返した。評価条件付きの観測として扱い、空結果時は `NoText` と記録する。縦書きと推定できる入力向きやエンジンの能力情報が別途ある場合だけ、対応エンジンへの再試行を提案する。

### PaddleOCR

公式パイプラインの `dt_polys` は検出ポリゴン、`rec_polys` は保持された認識項目に対応する座標、`rec_texts` と `rec_scores` は認識文字列とスコア。四点を返すモデル・設定では行の四角形に取り込む。多角形の場合は元座標を診断用に保持し、近似四角形には由来を付ける。検出スコアと認識スコアは別扱いとする。[PaddleOCR パイプライン](https://www.paddleocr.ai/main/en/version3.x/pipeline_usage/OCR.html)

文字位置の推定案。CTC head にアクセスできる場合、argmax の連続区間を記録し、重複を畳んで blank を除く。同字が blank を挟んで再出現した場合は別文字にする。区間中心または隣接中心の中点を、リサイズ・ストライド・入力パディングを考慮した有効幅に対応付け、クロップの回転・透視変換を逆にたどってページへ戻す。PaddleOCR の `CTCLabelDecode` にも `return_word_box` 用の時系列位置と幅比補正がある。CTC の位置は出力時刻の手掛かりであり、字形の境界を直接計測した値ではない。受容野、傾き、連続同字、詰め組み、縦列クロップの回転で誤差を測り、精度が低ければ行単位へ戻す。最終文字列のみを返すランタイムでは CTC 由来の推定は利用できない。[公式デコーダ実装](https://github.com/PaddlePaddle/PaddleOCR/blob/main/ppocr/postprocess/rec_postprocess.py)

### Rust 型案

OCR に渡す正立画像の左上を原点とし、x は右、y は下、単位はピクセル。四点はページ上の左上相当から時計回りに正規化し、文字の進行方向は別に持つ。解析で傾き補正した座標は別の作業座標とし、保存に使う元クワッドは保持する。PDF からレンダーしたときは CropBox・Rotate・実際の描画スケールを含む PDF ユーザー座標への逆写像、タイル OCR のときはオフセットも記録する。外れ値は元値を追跡できるようにし、非有限値・退化図形は座標欠損として扱う。

```rust
struct Point { x: f32, y: f32 }
struct Quad([Point; 4]);
enum GeometrySource { EngineQuad, EngineRect, CtcEstimate, Interpolated, Derived }
struct Geometry { quad: Quad, source: GeometrySource }

enum Level { Block, Line, Word, Char }
enum WritingMode { HorizontalLtr, HorizontalRtl, VerticalRl, VerticalLr }
enum DirectionSource { EngineHint, Geometry, User }
struct Direction { mode: WritingMode, source: DirectionSource, score: Option<f32> }
struct Confidence { recognition: Option<f32>, detection: Option<f32> }

struct Node {
    id: u32,
    parent: Option<u32>,
    level: Level,
    source_index: u32,
    text_utf8: std::ops::Range<u32>,
    geometry: Option<Geometry>,
    confidence: Confidence,
    language_bcp47: Option<String>,
    angle_deg_cw: Option<f32>,
    direction: Option<Direction>,
}

struct OcrPage {
    width_px: u32,
    height_px: u32,
    image_to_pdf: Option<[f64; 6]>,
    raw_text: String,
    nodes: Vec<Node>,
}
```

範囲は UTF-8 の半開区間。境界と包含関係を検証し、元の全文と元順序を再現する。Swift の `String.Index` 等はアダプターで変換する。Block/Word/Char は欠けてもよく、観測された最も近い祖先に結ぶ。Char は OCR symbol または書記素範囲で複数スカラーを許す。推定分割は由来を付ける。エンジン名・OS/SDK・モデル/revision・画像ハッシュは入力メタデータに付け、エンジン間で認識信頼度を直接比較しない。出力は元ノードへの参照で、領域、読み順、表セル（行・列・行列 span・空セル）、項目と値（根拠範囲・正規化値・曖昧状態）を表す。検索層と構造化エクスポートは同じノードから組み立てる。

## 2. 後処理パイプライン

入力検証・座標統一 → 傾きと方向推定 → 領域候補（本文・段・表・フォーム） → 領域内のセルや項目を構築 → 領域間の順序を決定 → テキスト・PDF 配置計画を生成。境界の確からしさを記録する。表候補は段切りの前に保護し、判定が弱ければ段を強制せず元の行を残す。

| 段階 | 初期案と後続候補 | 一次資料 / OSS |
|---|---|---|
| a. 読み順 | 横書き単段は y の重なりと基線近傍で行をまとめ、行内 x 順。複数領域は recursive XY-cut で OCR 箱の投影区間を併合し、空白帯で再帰分割。複雑なページは Docstrum の近傍距離・角度から行内間隔と行間を推定し、局所グループ化。Breuel 型の順序は領域の x 重なりがあれば上→下、別段なら段の先後などを有向辺にし、罫や見出しで辺を制限してトポロジカルソート。同順位は幾何と元 ID で安定化し、循環は弱い辺から解除して診断に残す | [Ha らの XY-cut 論文](https://haralick.org/conferences/71280952.pdf) · [Breuel のレイアウト解析](https://www.dfki.de/fileadmin/user_upload/import/2000_HighPerfDocLayoutAna.pdf) · [Liang らの順序規則の記述](https://people.csail.mit.edu/pliang/papers/geometric-parsing-icdar2005.pdf) · [PdfPig の XY-cut/Docstrum 実装](https://github.com/UglyToad/PdfPig/tree/master/src/UglyToad.PdfPig.DocumentLayoutAnalysis/PageSegmenter)（Apache-2.0、C#。比較・部分移植候補） |
| b. 横書き・縦書き | ページの傾きは長い行の辺の角度を外れ値に頑健な中央値で推定。領域ごとに長辺の縦横比、文字/語中心列の x/y 分散と間隔、複数行の列送りを合わせる。漢字・かな・縦用句読点は補助、英数字・単文字・縦中横は方向判定を弱める。回転した横書きは全体回転と近傍の字形/語配置から分ける。証拠不足なら方向欠測。縦書き日本語は同列上→下・列右→左。ルビは小ささと本文側辺への密着から別候補にする | [Unicode 縦書き時の字形向き UAX #50](https://www.unicode.org/reports/tr50/)（文字プロパティの参照。レイアウト方向の判定器ではない） · [PdfPig Docstrum](https://github.com/UglyToad/PdfPig/blob/master/src/UglyToad.PdfPig.DocumentLayoutAnalysis/PageSegmenter/DocstrumBoundingBoxes.cs)（Apache-2.0、角度/距離の参考） |
| c. 複数段組み | 複数行にわたり持続する縦空白帯、左右の十分な本文量、段内行間の一貫性で判定。段抜き見出し・脚注を先に横帯として分離。表らしい反復する x アンカーと行間隔を検出した領域は段候補と競合させ、横書きは見出し→左段全体→右段全体→脚注とする。囲みや段の切替は領域単位で処理 | [PdfPig RecursiveXYCut](https://github.com/UglyToad/PdfPig/blob/master/src/UglyToad.PdfPig.DocumentLayoutAnalysis/PageSegmenter/RecursiveXYCut.cs)（Apache-2.0） |
| d. 表 | 罫線なしは行基線のクラスタ＋左端・右端・中心の反復 x アンカー（数値は右寄せ）から候補グリッド。折返しは隣行の列への連続性で同セルへ。罫線ありは必要な領域だけ二値化し、水平/垂直の形態学的 opening、または傾き補正後の Hough 線分を用いて格子を補強。交点をスナップし、セルに中心と面積重なりで語を割り当てる。途中境界の欠落に加え、外周や見出しの跨ぎが裏付ける場合だけ結合を採用し、欠線一つで結合しない。線のない表で裏付けが薄い span は曖昧扱い。空セルと未認識セルを区別する | [Tabula Java Stream/Lattice 実装](https://github.com/tabulapdf/tabula-java/tree/master/src/main/java/technology/tabula/extractors)（MIT、デジタル PDF 用の設計参照） · [OpenCV 形態学による線抽出](https://docs.opencv.org/4.x/dd/dd7/tutorial_morph_lines_detection.html)（[4.5.0 以降 Apache-2.0](https://opencv.org/LICENSE/)、PoC 参照） · [imageproc](https://github.com/image-rs/imageproc)（MIT、Rust の画像処理候補） |
| e. 項目と値 | 小さな自前辞書（氏名・電話・日付・合計・税込等）でラベル候補。同セルの区切り文字以降、同じ行の右隣、直下の順に評価し、距離・投影重なり・同じ表/枠・値の型を使い採点。候補競合は一対一の割当を基本とし、明細や複数行住所は項目別に許す。低得点・僅差は未確定。比較用文字列に NFKC を適用し、JPY は符号・桁区切りを検証して整数円、日付は暦の妥当性と元号を検証して ISO 日付、電話は先頭 0・国番号・内線を保持。年・通貨・国が不明なら原文を保持。合計と小計・税・預り・釣銭を区別し、算術整合は補助にする | [Rust regex](https://github.com/rust-lang/regex)（MIT OR Apache-2.0、値候補） · [Unicode 正規化 UAX #15](https://www.unicode.org/reports/tr15/)（仕様参照） |

表は行優先のセル順で書き出し、結合セルの内容を一度だけ出す。文字列内の部分セルを切り出すのは対応する語・文字位置が十分な場合に限る。金額等の正規化は構造化フィールドだけに適用し、PDF 文面は元の認識表記を使う。外部 OSS のコードを移植する場合は採用版・対象ファイル・出典・著作権・LICENSE/NOTICE を確認し、推移依存も [ライセンス方針](../LICENSE_POLICY.md) と `cargo deny` で照合する。上記の候補選定に伴う依存追加は今回なし。

### f. 検索可能 PDF

- **座標と描画**　既存ページに `q BT … 3 Tr … ET Q` のストリームを追加する。CropBox の原点・ページ回転・UserUnit を含むレンダー時の写像から PDF の既定ユーザー空間に戻す。四角形の行方向と法線を `Tm` に使い、基線はフォントの ascent/descent と OCR 箱から推定する。透視歪みは一つのアフィン変換で一致しないので語/文字ごとの局所近似にする。
- **字幅と粒度**　横書きでフォントの幅に対し語/行全体を `Tz` で拡縮し、均等間隔補正には `Tc`、個別送りには `TJ` を使う。横書きの `TJ` 数値は千分の一テキスト空間単位で正値が前の送りを縮める。文字位置を観測できた箇所は `Tm` または `TJ` でアンカーに合わせ、語しかない箇所はフォント送り比例で配分する。行しかない箇所も同様に推定と記録。送りと PDFium の文字箱は一致を前提にせず測定する。
- **日本語フォント・縦書き**　Type 0 と埋め込み CIDFont を使い、横書きは `/Identity-H`、縦書きは既定の縦書き CMap `/Identity-V`（独自 CMap が必要なら `WMode 1`）。縦の送りと字形原点は `/W2`・`/DW2` を使い、調整は縦軸の `TJ` または `Tm`。Noto Sans JP の既存サブセット方式を出発点とし、縦メトリクス・縦字形選択とサブセット後の CID 対応は別途検証する。変形・縦中横はランを分ける。全 CID コードから元 Unicode 列への `/ToUnicode` を作り、サロゲート対・結合文字・同じ字形で異なるテキストも扱う。代替字形の場合も元文字列を保持できる符号を割り当て、抽出で確認する。[PDF 32000-1 §9.3–9.7、§9.10](https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/PDF32000_2008.pdf) · [ADR-0009](../adr/0009-freetext-japanese-font.md)
- **検索とコピーの順序**　領域・行・セルの論理順でコンテンツを書き、語間空白は原文とレイアウトに従う。表の TSV は構造化出力で提供する設計とし、PDF の抽出でタブや改行が同じになるかは個別検証する。後続でタグ付き PDF を検討し、`BDC/EMC` ＋ MCID・`StructTreeRoot`・`ParentTree` に段落や `Table/TR/TH/TD` と span を反映する。必要箇所の `ActualText` は抽出互換を確認した上で使う。ビューアは幾何や独自の空白判定で再配列することがあるため、構造ツリーとコンテンツ順を揃えた上で実測する。[PDF 32000-1 §14.6–14.9](https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/PDF32000_2008.pdf)
- **既存構成への接続**　lopdf（MIT）でページごとのリソース名を衝突回避し、継承・共有 Resources をページ専用に複製してフォントを追加。既存 Contents を `q/Q` で隔離して保存する処理は [page_overlays](../../core/crates/page_overlays/src/lib.rs)、日本語のサブセット、`/W`、`ToUnicode` は [annotations](../../core/crates/annotations/src/embedded_font.rs) が再利用候補。既存のタグやフォーム、注釈を保持し、初期は既存本文層があるページを原則スキップする。OCR 再実行ではアプリが識別できる自分の層だけを置換する。署名付き PDF・保存競合は既存方針に従い、出力は一時ファイルで検証して書き戻す。pdfrx が PDFium を所有し、描画・抽出・検索・保存後の再オープンはこの経路を使う。[lopdf](https://github.com/J-F-Liu/lopdf) · [ADR-0003](../adr/0003-render-engine.md) · [ADR-0004](../adr/0004-structure-editing-library.md)

## 3. 評価設計

### OCR 出力を記録して前後を比較

`lab/ocr-eval` の `app/android/app/src/ocrPoc/kotlin/pdfnoapp/ocr/OcrChannel.kt` は現状、ブロックを行へ平坦化し、四隅のない行を除く。`app/ios/Runner/AppDelegate.swift` は候補本文と観測四隅を渡す。両 OS の eval 統合テストは `app/integration_test/ocr_poc_test.dart` の既存サンプル出力と `.github/workflows/ocr-poc.yml` の artifact 経路を拡張する案とする。

1. 同じ呼び出しから従来どおりの `actual` と、座標欠損の行も含む階層付き出力を出す。fixture ID、schema version、era/category、画像ハッシュ・寸法・向き、エンジン設定、元順序、本文、ノード・範囲・quad・由来・信頼度・言語・欠測理由をページごとの JSONL にする。Android は Line/Element と得られる Symbol、iOS は観測と得られる範囲四角形を保存する。既存の Base64 分割ログを使う場合は完全性（重複/欠落/ハッシュ）を照合し、ホスト側で JSONL に復元する。
2. CI artifact は合成と、配布条件を確認した公開評価データに限定し、認識本文・座標は本番のログ、クラッシュ報告、テレメトリに載せない。CI の最終サマリーは集計値と失敗 ID、本文付き artifact は短期保持。Rust の再生評価により、一度のエンジン実行から同一入力で比較する。
3. A は従来出力、B は同じ階層を保持した元順序、C は後処理で並べ替え、D は表・項目推定後を評価する。A→B は座標なし行の保持やシリアライズ差を検出し、B→C で順序改善を測る。C では空白方針を揃えた bag_f1 が不変であることをチェック。空文字を有効な認識結果として記録し、モデル利用不可・missing artifact・正解未作成は別々に数える。パラメータの調整用と評価用を fixture 系列ごとに分け、Paddle の正解レイアウトを与えた実験は auto と別表示する。

`lab/p08-ocr/dataset/score.py` の era 別・era×category 別、画像ごとの raw CER、NFKC・空白除去後 CER、bag_f1、`order_gap = max(0, CER_normalized - (1 - bag_f1))`、縦書き・段組みの行 LCS、表・申込書のセル完全一致と領収書の金額完全一致を前後で維持する。order_gap は近似指標。既存のセル・金額指標は互換性のため残し、構造化評価としてセルの行列位置・span・内容の完全一致、セル検出 precision/recall、ラベル付き金額（合計等）の完全一致と誤割当、方向分類と座標の取得率を追加する。各項目は件数・分母・差分を併記し、歴史/現代を合算しない。正解のセル・行・文字の幾何は合成器から出力し、公開スキャンの位置評価は手動注釈がある範囲に限定する。

### PDF の検証

- 同じページの生成前・生成後を同じ pdfrx/PDFium で開く。抽出全文と正解の CER と行/セル順を測り、配置計画の文字列との一致も別に測る。日本語の検索ヒット数とヒット矩形、複数行の選択コピー、重複層がないことを確認する。PDFium の `FPDFText_GetText`・`FPDFText_GetCharBox` 相当の観測は既存 pdfrx の `loadText()` 経由を優先する。既存 [annotation_flow.dart](../../app/lib/annotations/annotation_flow.dart) のオフセット補正と UTF-16/スカラーの取り扱いを参照し、PDFium が生成する空白・改行や索引差を計測から区別する。[PDFium API](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/public/fpdf_text.h)
- 同じ文字列内で位置対応を取り、挿入・欠落・無対応数を併記する。文字箱を画像座標へ戻し、合成器/手動注釈の箱と中心距離（px および字高比）の中央値・p95、IoU を測る。PDF 出力と予定箱の差、予定箱と画像上の正解の差を分け、観測文字・語内補間・CTC 推定を別集計。IoU は PDF のフォント由来の箱と画像の字形箱の違いもあるため中心距離と併用する。
- pixel diff で透明層追加前後の描画を比較し、原点が 0 以外の CropBox、90/180/270°、傾斜、段組み、混在方向、結合文字・補助平面、縦書き、フォームと既存リソース、再実行を fixture に含める。既存互換 CI の pdf.js 等でコピー・検索の差も採取する。エミュレータ/シミュレータと実機の結果は別記する。

## 4. crate・実行境界・段階導入

- **`core/crates/ocr_postprocess`（新設案）**　型、レイアウト、構造化結果、配置計画。OS、推論、PDF、ネットワークに依存しない。初期の罫線なし処理は幾何だけで動かし、将来の画像処理は切出しグレースケール領域を任意入力にする。
- **PDF 書き込み**　既存 `engine_lopdf` 側のアダプターで配置計画を消費する。注釈・透かしと実際に共用できるフォント埋め込み・ページ Contents 操作が確認できた時点で小さな共通モジュールへ切り出す。アプリには pdfrx の単一 PDFium 経路を維持する。
- **FRB 境界**　Flutter の `OcrService` がページ描画、モデル状態、プラットフォーム OCR アダプターを統括。FRB 2.13.0 の薄い `app/rust/src/api/` へ、ページ単位で UTF-8 本文と平坦なノード表・座標変換を渡す。Rust には画像を通常渡さない。罫線が必要なら縮小した一部領域のみを渡す。Rust 側で文書の書込みジョブとキャンセルを管理し、確定前まで原本を保持。同じ文書への並行保存は既存の revision・原本変更検知を使う。[ADR-0005](../adr/0005-flutter-rust-bridge.md) · [ADR-0011](../adr/0011-shared-docs-and-generated-code.md)
- **性能の仮目標（推測、未計測）**　中位端末、約 2,000 ノードの A4 で、座標整理・順序付けの p95 を 50 ms/頁、Rust の追加作業領域を 8 MiB/頁以下から検証する。画像付き罫線処理は追加 p95 150 ms/頁、フォント生成・PDF シリアライズ・SDK 推論は別タイマー。A4 300 dpi（約 2480×3508）は RGBA で約 33 MiB、8-bit グレースケールでも約 8.3 MiB。画像は一度に原則 1 ページ、罫線用は縮小・ROI 化し、多ページでは描画像を毎ページ解放する。投影区間ソートは O(n log n) を基本とし、再帰の深さ、隣接候補数、ノード数を制限する。大きなページで上限に達したら簡易順序へ落とし診断に記録。計測では段階別 wall time とピーク RSS、文書総サイズによる lopdf の増分を分けて記録する。
- **通信**　後処理・抽出・書き出しは端末内で完結する。モデル取得は D-011/D-012 の範囲で別扱い。取得後のオフライン再起動と処理完走を確認し、ML Kit SDK の利用統計は [Android データ開示](https://developers.google.com/ml-kit/android-data-disclosure) と既存 PoC に従って別途扱う。OCR 本文・画像・抽出フィールドの外部送信経路は設けない。

| 順序 | 導入内容と判断基準 |
|---|---|
| 1 | 座標付き fixture と再生評価を用意し、横書きの行順・段組み・単純な表の行優先整列を比較。bag_f1 を維持し、対象カテゴリの CER と order_gap が改善することを確認 |
| 2 | 罫線なしの構造化セル、領収書の金額・日付と項目の位置対応。セル位置・金額フィールドを対応付きで採点し、誤割当を確認 |
| 3 | 横書きの検索可能 PDF。別名保存で開始し、抽出一致・検索・コピー・文字位置・描画不変を検証 |
| 4 | ROI 罫線検出、結合セルや混在方向、必要なら Docstrum/部分順序。単純な文書の回帰がないことを確認 |
| 5 | 縦書き対応エンジンと PDF 縦書きフォント、タグ付き PDF を個別に検証・導入 |

PaddleOCR の分岐。まず同一 fixture の auto 結果で縦書きの非空率と bag_f1/CER が改善し、横書きの品質、モデル容量、実機の遅延・RSS、ライセンスと配布が許容される場合、縦書き・標準エンジン利用不可の端末向けの任意導入を検討する。横書きでも構造復元後に優位で費用・保守条件が同等なら標準候補へ。hinted 条件だけで良い場合は方向・領域推定か明示的な向き指定を先に検証する。改善が小さい、または端末要件を満たさない場合は標準エンジンで横書きを先行し、縦書きの採用は保留。CTC 文字位置はエンジン選定と分け、実測で語内補間より改善する場合に配置へ採用する。

## 5. 採用前の確認事項

- オーナーには、横書きの初期提供範囲（検索可能 PDF と、表・項目データのユーザー向け書き出しを同時提供するか）と、PaddleOCR を任意提供する場合の追加ダウンロード容量・対象端末の許容範囲を確認する。SDK の利用統計の告知文言は既存の決定に沿って確認する。
- 主担当は、未タグの検索可能 PDF を先行する案、既存テキスト混在ページの扱い、評価合格値を初回の再生評価後に決定する。現時点では Vision の日本語範囲矩形の実粒度、非バンドル ML Kit の端末別出力、Paddle auto の比較と CTC 誤差、PDF 抽出・コピー互換、端末性能は未検証。
