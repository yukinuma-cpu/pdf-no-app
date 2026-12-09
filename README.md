# PDFのアプリ（pdf-no-app）

初心者でも簡単に使え、上級者にも十分な自由度を提供する、**多機能かつ無料**の PDF アプリ（Android・iOS、タブレット対応。将来 Windows・macOS）。

> **状態: 開発初期（M0: 基盤・技術検証）**。まだ利用可能なアプリはありません。進捗は [docs/PROGRESS.md](docs/PROGRESS.md)。

## 特徴（目標）
- 全機能無料。広告はホーム画面のバナーのみ（閲覧・編集画面には出さない）。課金は広告削除のみ
- ブラウザのようなタブ、左右・上下の分割表示、複数のアプリ内フローティングウィンドウ。同じPDFの別ページを同時に表示
- 閲覧履歴をカレンダーと時系列で確認し、すぐ再オープン
- ホーム画面を自由にカスタマイズ
- オフライン動作・アカウント不要・PDF の内容を外部送信しない

## 技術構成（候補・検証中）
Flutter（UI）＋ Rust（PDF処理エンジン・キャッシュ・ジョブ管理・安全な保存）＋ Kotlin/Swift（OS固有機能）＋ SQLite。詳細は [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## ドキュメント
| 文書 | 内容 |
|---|---|
| [REQUIREMENTS](docs/REQUIREMENTS.md) | 要件・確定事項・未決定事項 |
| [FEATURES](docs/FEATURES.md) | 機能一覧と優先度 |
| [ROADMAP](docs/ROADMAP.md) | マイルストーン |
| [ARCHITECTURE](docs/ARCHITECTURE.md) | 設計 |
| [OSS_RESEARCH](docs/OSS_RESEARCH.md) | OSS 調査・再利用台帳 |
| [LICENSE_POLICY](docs/LICENSE_POLICY.md) | 依存ライセンス方針 |
| [POC_PLAN](docs/POC_PLAN.md) | 技術検証計画 |
| [DECISIONS](docs/DECISIONS.md) / [adr](docs/adr/) | 決定記録 |
| [PROGRESS](docs/PROGRESS.md) | 進捗・再開情報 |

## ライセンス
[Apache License 2.0](LICENSE)。同梱するサードパーティソフトウェアはそれぞれのライセンスに従います（[NOTICE](NOTICE)、アプリ内「ライセンス」画面）。「PDFのアプリ」の名称・ロゴ・アイコンは Apache-2.0 の対象外です（[TRADEMARKS.md](TRADEMARKS.md)）。

## 開発参加
[CONTRIBUTING.md](CONTRIBUTING.md) と [AGENTS.md](AGENTS.md)（AI 向けルール）を参照。脆弱性の報告は [SECURITY.md](SECURITY.md)。
