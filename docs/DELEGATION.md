# クラウド委譲の台帳

ローカル PC（RAM 8GB）の負荷を避けるため、実装はクラウドのエージェントへ委譲する（オーナー指示 2026-12-09）。
Claude は設計判断・タスク分配・進捗管理・PR レビュー・CI 確認・統合を担当する。

## 委譲先

| 委譲先 | 実行場所 | 主な担当 |
|---|---|---|
| Codex Cloud（chatgpt.com/codex、ChatGPT プラン枠） | OpenAI のクラウド環境 | ファイル入出力・保存安全性・Dart UI の統合 |
| Antigravity Remote Agents（antigravity.google.com、Google AI Pro 枠） | Google のクラウド環境 | Rust コアの構造処理・新機能の追加 |

追加費用が発生する設定（有料プランへの変更、従量課金）は使わない。発生しそうな場合はオーナーに確認する。

## 運用ルール

- 1 タスク = 1 ブランチ = 1 PR。ベースは `develop`。`main` へは Claude が受入判定後にだけマージする。
- 同じファイルを複数のエージェントに同時に割り当てない。下の「所有範囲」に載ったファイルは、PR がマージされるまで他タスクで変更しない。
- 相互レビュー: Codex の PR は Antigravity が、Antigravity の PR は Codex がレビューする。最後に Claude が全 diff をレビューしてからマージする。
- CI（rust-core / flutter-app）が緑であることがマージ条件。`flutter build`・エミュレータは GitHub Actions に任せる。
- 秘密鍵・API キー・署名証明書・個人情報・実利用者の PDF をコミットしない。テスト用 PDF はコードで生成する。
- 実機でしか確認できない項目は [変更断片](changes/README.md) に記録し、シミュレータ成功を実機確認済みと扱わない。

## PR レビューの運用（オーナー指示 2026-12-11）

- 機能実装・不具合修正の PR では、利用枠の範囲内で **GitHub Copilot Code Review** を使う。利用可能なら低い思考レベルで実施する。
- 利用枠が不足している場合（例: #75 で「insufficient remaining quota」により失敗）は、Claude・Codex・Antigravity（agy）のレビューで代替する。
- Copilot の指摘は妥当性を確認し、重大な問題は修正してからマージする。軽微な指摘は判断のうえ対応または後続に回し、理由を PR に残す。
- Copilot CLI によるレビューとの過度な重複は避ける（同じ観点を二重に回さない）。
- ドキュメントのみの軽微な変更では省略してよい。
- 追加課金（追加クレジット・上位プラン）は行わない。
- レビューの失敗や利用上限を理由に開発を停止しない（代替レビューで進める）。
- 最終的な統合判断は Claude が行う。

## 並行開発のルール（ADR-0010、2026-12-11）

- 1 タスク = 1 worktree（`../wt-<id>`）= 1 ブランチ。変更範囲（ファイル）が重ならないタスクだけを同時に動かす。
- Codex は複数を並行してよい。Antigravity は 1 本ずつ（同時に動かすと出力が混ざる）。
- PR を出したら CI の完了を待たずに、次の独立タスクを割り当てる。待ち時間はレビュー・設計・テスト追加・実機確認の準備に使う。
- CI は PR の最新コミットの結果だけで判断する。必要なチェックがすべて成功するまで統合しない。基盤起因（ネットワーク・シミュレータ）の失敗は再実行、コード起因は修正。
- Rust API の変更を含む PR でも各 CI ジョブが FRB を生成する。生成結果は `analyze-test` の `frb-generated` artifact に保存する。
- **CI の同時実行の上限（試行中、オーナー指示 2026-12-12）**: CI を走らせる PR は同時に 5 本まで（以前は 3 本。2026-12-11 のオーナー指示）。費用はかからない。公開リポジトリの標準ランナーは無料で、上限を上げても待ち行列が伸びるだけである。
  - 無料枠の同時実行上限は、全体 20 ジョブ・macOS 5 ジョブ。1 PR あたり、flutter-app は macOS 3 本（ios・ios-integration×2）と Linux 4 本、rust-core は core を変えたときだけ macOS が増える。待ち行列の主因は macOS。
  - 品質基準とマージ条件は変えない。最新コミットで必要なチェックがすべて成功してから統合する。
  - 基盤起因の失敗（ネットワーク、シミュレータのログ読み取り #128 など）は、失敗したジョブだけ再実行する（`gh run rerun --failed`）。
  - **push 前のチェック**: `../prepush.sh <worktree>` を通してから push する。develop からの変更ファイルについて、次を確認する。flutter test・ビルドは RAM の制約でローカルでは行わず、CI に任せる。
    - `git diff --check`
    - `dart format`
    - `flutter analyze --fatal-infos`
    - core を変えたときは、該当クレートの `cargo fmt`・`clippy -D warnings`・`cargo test`
  - **PR 間の依存と競合**: `../pr-matrix.sh` で、開いている PR ごとに develop との競合と、PR どうしで重なるファイルを確認する。重なる PR は 1 本ずつ統合し、後続の PR を develop に追従させる。
  - **効果の測定**: `../ci-metrics/collect.py <開始日> <終了日>` で、次の 3 つを変更前後で比べ、#98 に記録する。問題が増えたら上限を下げる。
    - CI 待ち時間（ジョブの待ち行列と、run の作成から完了まで）
    - 再実行の回数
    - 競合の発生率
  - 変更前（3 本、2026-12-09〜12）の値:
    - macOS ジョブの待ち: 中央値 3.7 分、p90 24.8 分
    - Linux ジョブの待ち: ほぼ 0
    - run の作成から完了まで: 中央値 40 分、p90 75 分
    - 再実行: 16 回（PR の run 173 本中）
- **CI の監視は 1 本に集約**: `../ci-watch.sh`（開いている PR を毎回取り直し、新しい結果が出たら報告して終了。報告済みの結果は記録して二重に報告しない）。終了のたびに 1 本だけ起動し直す。
- **統合時の回帰に注意**: 同じ領域（同じディレクトリ）を触る PR は 1 本ずつ統合し、先に統合した PR で develop が進んだ後は、後続 PR を develop に追従させて（merge）CI を通し直してから統合する。統合後は develop の push CI の結果を確認する。
- **共有 docs と生成コード（[ADR-0011](adr/0011-shared-docs-and-generated-code.md)、2026-12-11）**: 機能 PR は共有 docs（ARCHITECTURE・REAL_DEVICE_CHECKLIST・FEATURES・PROGRESS・OSS_RESEARCH）を直接編集せず `docs/changes/<ブランチ名>.md` の断片で出し、マージ後に一括反映する（RD 番号は一括反映時に採番）。FRB 生成コードとライセンス一覧は CI で生成しコミットしない（移行 PR のマージ後から適用）。`Cargo.lock` の衝突は develop 側を採って再生成。
- **AI の利用上限と担当の切り替え**: 上限に達したら追加購入はせず（費用はオーナー承認事項）、解除まで実装は Antigravity、軽い修正は Copilot に振り、レビューは Claude が全 diff で行う。2026-12-11 に Codex が上限に達したが、同日オーナーがリセットし利用可能に戻った。同日 15 時台に再び上限に達し、16:21 まで利用不可（その間は Antigravity・Copilot に振り替え）。解除後に N1・Z1/Z2 の UI（PR #68）と OCR 評価の拡張を実装したが、19:20 ごろ 3 回目の上限に達し 21:22 まで利用不可。以後も各 AI の利用状況に応じて担当を柔軟に変える。
- **効果測定**: `python tool/ci_metrics.py 2026-12-11T00:00:00Z` で改善前後の所要時間・失敗率・再実行・消費時間を比較し、1 週間後に ADR-0010 に追記する。

### タスクの依存関係と変更範囲（並行の判断に使う）

| ID | 内容 | 主な変更範囲 | 依存 |
|---|---|---|---|
| C10 | 注釈座標の CropBox・回転対応（#27） | app/lib/annotations/、core/crates/annotations/、app/rust/src/api/ | なし |
| C11 | 右綴じ見開き（#29） | app/lib/ui/、app/lib/home/settings_store.dart | なし |
| CI | CI 改善（ADR-0010） | .github/workflows/ | なし |
| C12 | PDF の /ViewerPreferences /Direction から綴じ方向を自動判定 | app/lib/ui/、app/rust/src/api/ | C11 |
| C13 | 注釈画面の拡大・スクロール（細かい位置合わせ） | app/lib/annotations/ | C10 |
| R1a | PDFium ライセンス照合（Android/iOS アーカイブ） | third_party/、docs/ | なし |
| T1 | Firebase Test Lab での統合テスト実行 | .github/workflows/firebase-test-lab.yml、docs/ | CI（同じディレクトリ） |

## 進行中のタスク

> 2026-12-12 から、進行中のタスクは Issue の「状態: 実装中」「状態: レビュー中」ラベルと担当ラベルで管理する（[ADR-0012](adr/0012-github-issues-task-management.md)）。下の表は移行時点の記録。

なし（2026-12-10 時点で C1・C3・C4・C5・C6・A1・A2・A3 は統合済み）。

2026-12-11 21:22 に Codex の利用上限が解除され、現在利用中。

| ブランチ | 担当 | 内容・状態 |
|---|---|---|
| `lab/ocr-paddle` | Codex | PaddleOCR の採点・傾き補正 |
| `poc/ocr-unbundled` | Codex | OCR モデルの取得ゲートを実装。CI の検査結果待ち |
| `fix/ios-device-password` | Codex | iPhone 実機でのパスワード付き PDF 誤拒否の診断（`testlab/ios-pwdiag` で実機検証） |
| `feat/pen-presets` | Codex | ペン・ハイライトのプリセット（#75、CI 実行中） |

## 完了したタスク

| ID | 委譲先 | PR | 相互レビュー | 備考 |
|---|---|---|---|---|
| A1 | Antigravity | #1 印刷 | Codex | 実機の印刷は未検証 |
| C1 | Codex | #2 書き戻しの復旧 | Antigravity | Claude が CI にネイティブ単体テストを追加 |
| A2 | Antigravity | #3 リンク引き継ぎ | Codex | |
| C4 | Claude | #4 Firebase Test Lab | — | |
| C5 | Codex | #5 しおり | Antigravity | 閲覧画面の追加ボタンは次タスク |
| C3 | Codex | #8 BrowserStack | Claude | Secrets 登録後に初回実行 |
| C6 | Codex | #9 フォルダ管理 | Antigravity | 指摘 5 件を Codex が修正 |
| A3 | Antigravity | #10 注釈 Rust コア | Codex | 指摘 6 件を Antigravity が修正 |
| C7 | Codex | #15 閲覧画面のしおり | Claude | |
| C2 | Codex | #16 保存安全策 | Claude | テストのハングを Codex が修正 |
| A4 | Antigravity | #17 注釈 FRB API | Claude | FRB の freezed 依存を避けるため Claude が DTO を平坦化 |
| A5 | Codex | #20 注釈 UI 最小版 | Claude | 署名付き PDF は開かない方針に Claude が変更 |
| C8 | Codex | #21 見開き表示 | Claude | |
| A6 | Codex | #24 FreeText の Noto Sans JP 埋め込み | Claude | 調査は Antigravity。CI で ttf-parser が RUSTSEC-2026-0192（保守終了）→ skrifa に置換 |
| C9 | Codex | #25 注釈 UI: テキスト・ハイライト | Claude | テストのフェイクを Claude が修正 |

## 次に委譲するタスク

| ID | 委譲先 | 内容 | 前提 |
|---|---|---|---|
| C10 | Codex | 注釈の座標を CropBox 原点ずれ・回転ページに対応 | なし |

## テスト環境の方針（オーナー指示 2026-12-10）

- GitHub Actions: 通常のビルド・単体テスト・統合テスト（エミュレータ/シミュレータ）
- Firebase Test Lab: Android・iOS の実機自動テストを優先（Spark・課金なし）
- BrowserStack: Firebase で検証できない項目（手動 UI 確認など）に使う
- 無料枠・既存契約を優先し、ローカル PC で重い処理をしない
- iOS 実機向けのビルド・署名・XCTest の要件を確認して記録する

## 実機テスト（BrowserStack・Firebase Test Lab）

- 通常の変更は既存 CI（エミュレータ・シミュレータ）で確認する。BrowserStack の実機テストは、主要機能の完成時とマイルストーン受入時に手動起動（workflow_dispatch）で実行する。
- 認証情報（ユーザー名・アクセスキー）は GitHub Actions Secrets の `BROWSERSTACK_USERNAME` / `BROWSERSTACK_ACCESS_KEY` にだけ置く。リポジトリ・Notion・ログに出さない。
- BrowserStack の状況（2026-12-09 確認）: 学生特典は Live（Desktop & Mobile）と Automate（Desktop & Mobile、並列 1）の Extended Trial のみ。ネイティブアプリ用はフリープランで、App Automate は合計 100 分、App Live は 1 端末 2 分。受入時の最終確認にだけ使う。
- Firebase Test Lab を併用する（オーナー提案 2026-12-09）。Android の実機・仮想端末テストは主に Test Lab で回し、BrowserStack の 100 分は iPhone・iPad と節目の確認に残す。無料の Spark プランの範囲だけを使い、課金（Blaze）を有効にしない。GitHub Actions からの認証は Workload Identity Federation を優先し、鍵ファイルを使う場合も Secrets にだけ置く。Spark の 1 日あたりの実行回数と、iOS テストに署名が要るかは未検証。
- iOS 実機用のテストパッケージは署名済みビルドが必要な可能性があり、Apple Developer Program（有料）が前提になるかは未検証。
