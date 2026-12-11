# 決定事項（DECISIONS）

最終更新: 2026-12-09。重要な技術判断は `docs/adr/` に ADR として書き、ここに索引を置く。

## 要相談事項（オーナーの事前承認が必要）
- アプリの基本コンセプト / 無料提供・広告・課金の方針 / 主要機能の削除 / 対象OSの変更
- リポジトリの公開範囲 / プロジェクト自体のライセンス / 有料サービスの契約
- 重大なセキュリティ・プライバシー上の判断 / ストアへの正式公開 / 重大かつ不可逆な操作

それ以外の技術判断は主担当（Claude）が行い、ADR に記録する。

## 確定事項（オーナー指示 2026-12-09）
| ID | 内容 |
|---|---|
| D-001 | Android・iOS 並行、タブレット対応。将来 Windows・macOS |
| D-002 | 全機能無料、課金は広告削除のみ、広告はホーム画面バナーのみ |
| D-003 | タブ・分割・フローティング数に課金制限なし |
| D-004 | 原則オフライン・アカウント不要・バックエンド不要 |
| D-005 | Public リポジトリで管理。**プロジェクトライセンスは Apache-2.0**（2026-12-09 オーナー決定。改変・再配布・商用利用が許可されることを理解のうえ。[ADR-0008](adr/0008-project-license.md)） |
| D-006 | ~~Source-Available の独自ライセンス案~~ → **不採用**（2026-12-09 オーナー判断で Apache-2.0 に変更。調査・草案は記録として [research](research/2026-12-09-project-license.md) に残す） |
| D-010 | 公式アプリ名「PDFのアプリ」・ロゴ・アイコンは Apache-2.0 の対象外とし、[TRADEMARKS.md](../TRADEMARKS.md) で別管理 |
| D-007 | （2026-12-09）applicationId / Bundle Identifier の第一候補 `jp.pdfnoapp.app`（両OS統一）。正式確定ではないため変更可能な形で管理（[ADR-0006](adr/0006-app-identifier.md)） |
| D-008 | （2026-12-09）共有メモリは Notion「PDFアプリ開発構想」（https://app.notion.com/p/42ff14f0c9a281c18b55fd2b6d4dd8fa）。詳細な進捗・コードの正本は GitHub。Notion には重要事項のみ、確定/検討中/未検証を区別して追記し、他AIの記録を上書きしない |
| D-009 | （2026-12-09）当面の検証はエミュレータ/シミュレータ中心、ビルド・テストはクラウド（GitHub Actions）優先。ローカルPC（RAM 8GB）で重いビルドやエミュレータを同時に動かさない。有料サービス・追加費用は事前承認。実機でしか確認できない項目は別管理し、シミュレータ成功を実機検証済みとしない（[ADR-0007](adr/0007-test-environment.md)） |
| D-011 | （2026-12-11）OCR 方針（オーナー決定）: OCR は原則端末内で完結。Android は Google ML Kit（日本語）を第一候補とし、採用前に PDF 本体・画像・認識文章が外部送信されないことを通信確認する。ML Kit の利用統計送信はプライバシーポリシーに明記する。iOS の最低対応は可能な限り 15 のまま維持し、日本語 OCR（Apple Vision）のみ iOS 16 以上に限定する方式を検討。縦書きは段階対応（初期実装の必須条件にしない）。アプリ容量の増加は最小限に抑え、追加モデルが要る場合はオンデマンドダウンロードを検討。ライブラリ採用前にライセンス・通信内容・オフライン動作・対応 OS・容量・認識精度を確認する（[P08 下調べ](research/p08-ocr.md)） |

## ADR 索引
| ADR | 題目 | 状態 |
|---|---|---|
| [0001](adr/0001-record-architecture-decisions.md) | ADR で判断を記録する | 承認 |
| [0002](adr/0002-branching-and-ai-workflow.md) | ブランチ運用と AI 分担 | 承認 |
| [0003](adr/0003-render-engine.md) | PDF描画エンジン: PDFium、pdfrx が所有（A案） | 承認（暫定） |
| [0004](adr/0004-structure-editing-library.md) | PDF構造編集: lopdf | 承認 |
| [0005](adr/0005-flutter-rust-bridge.md) | Flutter↔Rust 連携: flutter_rust_bridge 2.13.0 | 承認 |
| [0006](adr/0006-app-identifier.md) | アプリ識別子 `jp.pdfnoapp.app`（暫定・変更可能に管理） | 承認（暫定） |
| [0007](adr/0007-test-environment.md) | テスト環境: クラウド CI・エミュレータ/シミュレータ中心、実機項目の別管理 | 承認 |
| [0008](adr/0008-project-license.md) | プロジェクトライセンス: Apache-2.0、NOTICE・サードパーティ一覧の生成、商標は別管理 | 承認 |
| [0009](adr/0009-freetext-japanese-font.md) | FreeText の日本語: Noto Sans JP 同梱＋使用文字のサブセット埋め込み（ToUnicode・/AP 必須） | 承認 |
| [0010](adr/0010-ci-and-parallel-development.md) | CI: 作業ブランチは PR だけで検証、PR の古い実行を取り消し、統合テストを並列化、キャッシュは develop/main で保存。CI 待ちで止めない並行開発 | 承認 |
