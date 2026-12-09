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
| D-005 | Public リポジトリで管理。プロジェクトライセンスは未決定 |
| D-006 | （2026-12-09 オーナー方針）ライセンスは Source-Available を検討。閲覧・学習研究・個人利用目的のビルド/改変/広告削除・GitHub 規約内のフォーク・PR 協力は許可。アプリ/改変版/APK・IPA の無断再配布、ストアへの無断公開、独自コードの無断商用利用・無断転載、公式を装う配布は禁止。MIT/Apache 等の再配布許可ライセンスは全体に適用しない。**正式文面はオーナー最終確認待ち**（[調査](research/2026-12-09-project-license.md)） |
| D-007 | （2026-12-09）applicationId / Bundle Identifier の第一候補 `jp.pdfnoapp.app`（両OS統一）。正式確定ではないため変更可能な形で管理（[ADR-0006](adr/0006-app-identifier.md)） |
| D-008 | （2026-12-09）共有メモリは Notion「PDFアプリ開発構想」（https://app.notion.com/p/42ff14f0c9a281c18b55fd2b6d4dd8fa）。詳細な進捗・コードの正本は GitHub。Notion には重要事項のみ、確定/検討中/未検証を区別して追記し、他AIの記録を上書きしない |
| D-009 | （2026-12-09）当面の検証はエミュレータ/シミュレータ中心、ビルド・テストはクラウド（GitHub Actions）優先。ローカルPC（RAM 8GB）で重いビルドやエミュレータを同時に動かさない。有料サービス・追加費用は事前承認。実機でしか確認できない項目は別管理し、シミュレータ成功を実機検証済みとしない（[ADR-0007](adr/0007-test-environment.md)） |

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
