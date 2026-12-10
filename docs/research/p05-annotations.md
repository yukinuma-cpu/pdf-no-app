# P05: 注釈コア設計と他ビューア互換性確認手順

作成: 2026-12-09 / 対象: `core/crates/annotations`（タスク A3 / M3 注釈・手書き基盤）

## 1. 目的と P05 合格基準

`docs/POC_PLAN.md` の P05（注釈・フォーム互換性）では、以下を合格基準としている。

1. **全対応種別で `/AP /N`（外観ストリーム）が付与されており**、主要ビューア（Adobe Acrobat Reader / Apple プレビュー / Google Chrome（PDFium）/ pdf.js）で同等の見た目になること。
2. **既存注釈・フォーム（AcroForm）・しおり（Outlines）・リンクを壊さない**こと（往復で既存構造に差分が生じないこと）。
3. 削除時にページの `/Annots` および `/Popup`・`/IRT` 参照が整理され、未解決参照を残さないこと。

本ドキュメントは、純 Rust クレート `core/crates/annotations` の設計と、生成スクリプトを用いた他ビューア目視・自動検証手順を記録する。

> 注意: CI および本タスクの自動テストは Rust 単体・結合テスト（構造・`/AP /N` 生成・往復・耐障害・性能）までを検証済みであり、**実ビューア（Acrobat Reader / Apple プレビュー / Chrome / pdf.js）での目視・画素比較は未検証**。下記 §6 の手順に従って実施し、結果を記録すること。

---

## 2. クレート構成と設計

### 2.1 配置と依存

- パス: `core/crates/annotations/`（`core/Cargo.toml` の `members = ["crates/*"]` に自動参加）
- 依存:
  - `lopdf = { version = "=0.48.0", default-features = false }`（`engine_lopdf` と完全一致）
  - `engine_lopdf`（保存後検証 `engine_lopdf::validate` を再利用）
  - `pdfapp_core`（安全保存ジャーナル `pdfapp_core::recovery::{read_working_copy, save}` を再利用）
  - `thiserror = "2"`（既存ワークスペース依存）
  - 新規外部クレートの追加なし（ライセンス・`cargo-deny`・モバイルクロスビルドへの影響ゼロ）
- Lints: ワークスペース共通（`unsafe_code = "forbid"`, `clippy::unwrap_used = "deny"`, `clippy::expect_used = "deny"`）。テストコードを含め `unsafe` / `unwrap` / `expect` を使わない。

### 2.2 モジュール構成

| ファイル | 役割 |
|---|---|
| `src/lib.rs` | 公開 API（`AnnotationDocument`、安全読込・安全保存、`list`/`add`/`update`/`delete`） |
| `src/model.rs` | データモデル（`Annotation`, `AnnotationKind`, `Rect`, `Point`, `QuadPoints`, `RgbColor`, `TextIcon`, `LineEnding`, `AnnotationError`）と入力検証 |
| `src/encoding.rs` | PDF テキスト文字列エンコード/デコード（PDFDocEncoding / UTF-16BE BOM / PDF 2.0 UTF-8 BOM）、UTF-16BE Hex 変換、`/DA`・`/DS` 生成およびパース |
| `src/read.rs` | 循環参照・破損 `/Annots` 耐性のあるページ走査・注釈一覧読み取り（未対応種別は `Unsupported { subtype }` として返却） |
| `src/write.rs` | 注釈辞書の構築・`/NM` 一意 ID 管理・`/NM` 特定更新・`/Annots` / `/Popup` / `/IRT` クリーンアップ付き削除 |
| `src/appearance.rs` | 全 9 種別の `/AP /N` Form XObject 生成（Highlight の Multiply ブレンド、ExtGState 不透明度、FreeText の Adobe-Japan1 CID フォント） |
| `examples/generate_p05_sample.rs` | P05 表示確認用サンプル PDF 生成スクリプト |
| `tests/annotations.rs` | 全種別往復・既存保持・削除参照整理・破損 `/Annots` 耐性・1 万点 Ink 性能・暗号/署名拒否・`LopdfEditor` 連携テスト |

---

## 3. 注釈データモデルと PDF 1.7（ISO 32000-1）マッピング

### 3.1 共通プロパティ

| Rust フィールド | PDF キー | 仕様・備考 |
|---|---|---|
| `id: String` | `/NM` | 文書内一意 ID。`add` 時に空文字なら `pdfapp-annot-XXXXXX` を自動採番。重複はエラー |
| `page: usize` | `/P` + ページ `/Annots` | 0 始まりページ番号（`engine_lopdf::LopdfEditor` と統一） |
| `rect: Rect` | `/Rect` | PDF ユーザー空間（左下原点、pt）。書き込み時に `x1 <= x2, y1 <= y2` へ正規化 |
| `color: Option<RgbColor>` | `/C` | RGB `[0.0, 1.0]`。読み取り時は Gray(1) / RGB(3) / CMYK(4) を RGB に変換。`FreeText` では背景塗り色（`None` = 透過） |
| `opacity: f32` | `/CA` + ExtGState `/ca`,`/CA` | 不透明度 `[0.0, 1.0]` |
| `author: Option<String>` | `/T` | 作成者。日本語を含む場合は UTF-16BE BOM (`FE FF`) Hex 文字列 |
| `modified: Option<String>` | `/M` | 更新日時文字列（例: `D:20261209120000Z`） |
| `contents: Option<String>` | `/Contents` | 注釈本文・コメント。非 ASCII は UTF-16BE BOM |
| （固定） | `/F` | `4`（Print ビット ON）を設定し、画面表示・印刷の両方で描画されるようにする |

### 3.2 種別ごとのマッピング

| `AnnotationKind` | `/Subtype` | 固有 PDF キー | 備考 |
|---|---|---|---|
| `Highlight` | `/Highlight` | `/QuadPoints` | 4 頂点×N 個。`QuadPoints::from_rect` は Acrobat/PDFium/Preview/pdf.js 準拠の `[TL, TR, BL, BR]` 順 |
| `Underline` | `/Underline` | `/QuadPoints` | 同上 |
| `StrikeOut` | `/StrikeOut` | `/QuadPoints` | 同上 |
| `Ink` | `/Ink` | `/InkList`, `/BS` | 複数ストローク（点列の配列）＋線幅 `/BS /W` |
| `Text` | `/Text` | `/Name`, `/Open` | 付箋アイコン（`/Note`, `/Comment` 等） |
| `FreeText` | `/FreeText` | `/Contents`, `/DA`, `/DS`, `/BS`, `/Border`, `/IT /FreeText` | 日本語は Adobe-Japan1 CID フォント。`/DA` にフォント・サイズ・文字色 `rg`・枠線色 `RG`、`/DS` に CSS 形式スタイルを設定 |
| `Square` | `/Square` | `/BS`, `/IC` | `/C` が枠線色、`/IC` が塗り色 |
| `Circle` | `/Circle` | `/BS`, `/IC` | `/C` が枠線色、`/IC` が塗り色 |
| `Line` | `/Line` | `/L`, `/LE`, `/BS`, `/IC` | 始点・終点 `/L`、矢印種別 `/LE`（`OpenArrow`, `ClosedArrow` 等 10 種） |
| `Unsupported` | （元の値） | — | 読み取り専用で種別名と `/Rect` を返却。`add`/`update` は拒否 |

---

## 4. 外観ストリーム（`/AP /N`）と安全性の設計要点

### 4.1 Form XObject の座標系

すべての `/AP /N` Form XObject はローカル座標系 `/BBox [0 0 w h]`、`/Matrix [1 0 0 1 0 0]` で生成し、ストリーム内の各座標を `(x - rect.x1, y - rect.y1)` に平行移動する。

- 利点: ビューアが `/BBox` を `/Rect` に 1:1 写像するため拡大縮小歪みが起きず、別ビューアで注釈をドラッグ移動（`/Rect` の平行移動）しても外観が追従する。
- ストリーム長が 512 バイト以上（特に大量点の Ink）の場合は FlateDecode 圧縮を行う。

### 4.2 Highlight の Multiply ブレンド

- `/Resources /ExtGState /GS0` に `/BM /Multiply /ca <opacity> /CA <opacity> /AIS false` を設定する。
- **重要**: Form XObject に `/Group << /S /Transparency /I true >>`（isolated group）を付けない。isolated にするとページ本文との Multiply 合成が効かなくなり、下の黒文字が薄く塗り潰されるためである。
- 各 QuadPoints は重心周りの偏角ソートで凸四角形として描画するため、入力 PDF の頂点順が Z-order・反時計回りのどちらでも蝶ネクタイ（自己交差）にならない。

### 4.3 FreeText の日本語対応

[ADR-0009](../adr/0009-freetext-japanese-font.md) で、アプリの FreeText を Noto Sans JP のサブセット埋め込み方式に変更した。英数字も同じ経路を使う。フォントに収録されていない文字は外観とそのテキスト抽出では「？」になり、注釈の `/Contents` は元の文字を保持する。渡されたフォントに代替グリフもない場合は `invalid_property` を返す。

以下はフォント未設定時に使う従来方式。

日本語を含む `FreeText` では、フォント埋め込みを行わずに以下の PDF 1.7 標準 Type0 CIDFont を `/AP /N /Resources /Font` に構成する。

- Type0 フォント: `/BaseFont /KozMinPr6N-Regular`、`/Encoding /UniJIS-UTF16-H`
- 子孫フォント: `/Subtype /CIDFontType0`、`/CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >>`、`/DW 1000`、半角幅 `/W [1 95 500 231 632 500]`
- `FontDescriptor`: `/FontFile*` なし（ビューア同梱/システム代替の明朝・ゴシックへ自動マッピング）
- ストリーム内のテキストは BOM なしの UTF-16BE Hex 文字列（`<XXXX...> Tj`）で出力し、`/Rect` 内にクリッピング（`re W n`）と簡易行折り返しを行う。
- `/DA`（例: `/KozMinPr6N-Regular 13 Tf 0.1 0.1 0.35 rg`）と `/DS`（例: `font: 13pt KozMinPr6N-Regular; color: #1A1A59`）を併記し、他ビューアで編集を開始した際にもスタイルを引き継げるようにする。
- 純 ASCII テキストの `FreeText` は Type1 `/Helvetica`（`/WinAnsiEncoding`）を使用する。

### 4.4 安全保存と削除時の参照整合性

- **安全保存**: `AnnotationDocument::open` / `save` は `engine_lopdf::LopdfEditor` と同じ `pdfapp_core::recovery`（作業コピー読込・ジャーナル付き原子的置換）と `engine_lopdf::validate`（保存後の一時ファイルに対する厳密な再パース・xref・ページツリー・しおり・リンク・AcroForm 検証）を通る。暗号化 PDF および `/ByteRange` を持つデジタル署名付き PDF は編集用に開く段階で拒否する。
- **削除クリーンアップ**: `/NM` で特定した注釈を削除する際、
  1. 対象注釈の `/Popup` および `/Subtype /Popup` かつ `/Parent` が対象注釈を指すポップアップを連鎖的に収集して削除対象に含める。
  2. 全ページの `/Annots`（直接配列・間接配列の両方に対応）から削除対象を外し、空になれば `/Annots` キーを削除する。
  3. 残存オブジェクト内の `/Popup`、`/IRT`（併せて `/RT`）、`/Parent` が削除対象を指していれば除去する。
  4. `document.prune_objects()` で孤立した `/AP /N`・ExtGState・フォント辞書を回収し、未解決参照 0 を保つ。
- **破損 `/Annots` 耐性**: `safe_deref` で最大深度制限＋訪問済み `ObjectId` 集合を管理し、非配列 `/Annots`・自己参照・相互循環参照・欠損オブジェクト参照が含まれてもパニックや無限ループを起こさず安全にスキップする。
- **巨大 Ink 性能**: 1 ページ 1 万点（10 ストローク×1,000 点）の Ink でも `String::with_capacity` による一括ストリーム構築・FlateDecode 圧縮・`BufWriter` による保存により、デバッグビルドでも 1 秒未満で追加＋安全保存＋検証を完了する。

---

## 5. 確認用サンプル PDF の生成手順

リポジトリにはサンプル PDF バイナリをコミットせず、生成スクリプトのみを管理する。以下のコマンドで全 9 種別入りの確認用 PDF を生成できる。

```bash
# 既定出力先: core/crates/annotations/tests/fixtures/p05_annotations_sample.pdf
cargo run --manifest-path core/Cargo.toml -p annotations --example generate_p05_sample

# 出力先を明示する場合
cargo run --manifest-path core/Cargo.toml -p annotations --example generate_p05_sample -- /path/to/p05_annotations_sample.pdf
```

テスト経由で出力する場合:

```bash
P05_SAMPLE_OUT=/tmp/p05_sample.pdf \
  cargo test --manifest-path core/Cargo.toml -p annotations p05_sample_pdf_generation_and_validation
```

> 生成した `.pdf` を `tests/fixtures/` に置いた場合は、コミットしないよう作業後に削除すること。

---

## 6. 他ビューアでの表示確認手順（P05 検証チェックリスト）

§5 で生成した `p05_annotations_sample.pdf` を以下の 4 ビューアで開き、全項目を確認する。

### 6.1 対象ビューア

- [ ] **Adobe Acrobat Reader**（Windows / macOS、日本語フォントパックあり）
- [ ] **Apple プレビュー**（macOS / iOS QuickLook）
- [ ] **Google Chrome**（内蔵 PDFium ビューア）
- [ ] **pdf.js**（Firefox 内蔵 または pdf.js viewer デモ）

### 6.2 種別ごとの目視確認項目

| # | 対象注釈 | 確認項目 | Acrobat | Preview | Chrome | pdf.js |
|---|---|---|---|---|---|---|
| 1 | `p05-highlight` | 黄色蛍光ペンが Multiply 合成され、下の黒文字が鮮明に読める（白っぽく濁らない） | [ ] | [ ] | [ ] | [ ] |
| 2 | `p05-underline` | テキスト直下に緑の下線が正しい位置・太さで表示される | [ ] | [ ] | [ ] | [ ] |
| 3 | `p05-strikeout` | テキスト中央に赤の取り消し線が引かれる | [ ] | [ ] | [ ] | [ ] |
| 4 | `p05-ink` | 青い 2 本の波線ストロークが丸端・滑らかに描画され、透明度 0.85 が反映される | [ ] | [ ] | [ ] | [ ] |
| 5 | `p05-text-note` | 折り返し角付き黄色付箋アイコンが表示され、クリックで日本語コメント「付箋コメント：日本語の表示確認」と作成者「テスト作成者」が読める | [ ] | [ ] | [ ] | [ ] |
| 6 | `p05-freetext-jp` | 日本語（漢字・ひらがな・カタカナ・数字）と改行が枠内に文字化けなく表示され、背景色・青枠線が見える | [ ] | [ ] | [ ] | [ ] |
| 7 | `p05-freetext-ascii` | ASCII 2 行テキストが Helvetica で枠内に表示される | [ ] | [ ] | [ ] | [ ] |
| 8 | `p05-square` | 赤枠・薄赤塗り（透明度 0.75）の矩形がクリップされずに表示される | [ ] | [ ] | [ ] | [ ] |
| 9 | `p05-circle` | 青枠・薄青塗り（透明度 0.75）の楕円が滑らかに表示される | [ ] | [ ] | [ ] | [ ] |
| 10 | `p05-line-arrow` | 始点丸・終点塗りつぶし矢印付きの緑斜線が正しい角度・位置で表示される | [ ] | [ ] | [ ] | [ ] |

### 6.3 互換性・非破壊の確認（自動テスト＋外部ビューア）

1. **既存 PDF 往復テスト**: Acrobat または Apple プレビューで作成した注釈・フォーム入力値・しおり・ページ内リンクを含む PDF に対し、`annotations` で 1 件注釈を追加・保存し、元ビューアで開き直して既存の注釈・フォーム値・しおり・リンクが変化していないことを確認する。
2. **削除テスト**: 追加した注釈を `delete` で削除して保存し、Acrobat のプリフライト（または `qpdf --check`）で構文エラー・未解決参照エラーが 0 件であることを確認する。
3. **pdf.js 画素比較（任意・自動化）**: pdf.js でレンダリングした PNG と PDFium（pdfrx / Chrome）でレンダリングした PNG を比較し、全 9 種別の位置・色・不透明度に大きな乖離がないことを確認する。

### 6.4 P05 合格判定基準

- 上記 4 ビューアすべてで 10 項目の視覚表示が一致し、日本語 FreeText の文字化け・Highlight の本文潰れ・線端クリップがないこと。
- 既存注釈・フォーム・しおり・リンクの往復で差分がないこと。
- 全項目を確認した時点で、`docs/POC_PLAN.md` の P05 状態欄および本ドキュメントの結果節を更新する。

---

## 7. 既知の制限・今後の検討事項（M3 後続）

- **埋め込みなし Adobe-Japan1 フォントの環境依存**: `KozMinPr6N-Regular` は Acrobat（CJK パック）・macOS/iOS Preview・Chrome（PDFium + OS フォント）・pdf.js（標準 CMap）で表示可能だが、CJK フォントを持たない最小 Linux 環境では豆腐（□）になる場合がある。**FreeText の日本語フォント埋め込み・`/DA` 解決・再編集互換性は未検証・検討中（再配布可能フォントのサブセット埋め込みが必要）**。将来の P07（日本語フォントサブセット埋め込み）導入後に埋め込みオプションを追加できる設計としている。
- **QuadPoints の頂点順序**: 書き出し時は Acrobat / PDFium / Chrome / Apple Preview / pdf.js で広く採用されている Z 順（`[TL, TR, BL, BR]`）を使用する（`/AP` 外観ストリームにより全ビューアで一貫表示するため）。読み取り時は Z 順および ISO 32000-1 §12.5.6.10 の反時計回り順の双方に対応する。
- **ページ回転（`/Rotate`）との座標変換**: 本クレートは PDF デフォルトユーザー空間座標をそのまま扱う。回転ページの UI 座標 ⇔ PDF ユーザー空間座標の変換は Flutter / FRB 統合層（または表示座標変換ヘルパー）側で担う。
- **スタンプ（`/Stamp`）注釈**: 既存スタンプの読み取り（`Unsupported { subtype: "Stamp" }`）および非破壊保持は対応済み。新規スタンプ生成は画像/ベクター外観の仕様確定後に追加予定。

## 注釈の Undo / Redo（A7）

`AnnotationDocument` は、追加・更新・削除の成功をそれぞれ 1 段として、Undo / Redo 合計で最大 100 段、概算 64 MiB まで保持する。履歴には操作で変更・追加・削除された PDF オブジェクトの差分を保持し、Undo / Redo で差分とオブジェクト番号の上限を入れ替える。`/NM`、ページ、`/Annots` 内の順序、元の外観を復元でき、削除前の Popup と返信の `/IRT`・`/RT` も元の参照とともに復元する。

概算にはストリームの内容バイト数と配列・辞書などの構成要素を含める。上限に達した場合は古い Undo から除き、必要なら現在の状態から最も遠い Redo も除く。新規編集の差分が 1 段で上限を超えるときは、編集を適用したうえで Undo 履歴をクリアする。Undo / Redo で差分を入れ替えた後も、保持する側のサイズに基づいて上限を適用する。

新しい編集が成功すると Redo 履歴を破棄する。保存しても履歴は残り、Undo / Redo 後の状態がファイルに反映されるのは次の保存時。PDF の再読込時は空の履歴で始まり、`document_mut()` で直接編集する場合も履歴をクリアする。
