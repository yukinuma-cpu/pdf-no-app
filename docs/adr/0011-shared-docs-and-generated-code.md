# ADR-0011: 共有ドキュメントはマージ後に一括反映、FRB 生成コードは CI で生成してコミットしない

- 状態: 承認（2026-12-11、オーナー指示「競合が頻発する共有ドキュメントはマージ後の一括更新方式を検討」「自動生成コードも競合や CI の再実行を減らす運用を検討」を受けて Claude が決定）
- 関連: [ADR-0010](0010-ci-and-parallel-development.md)、[ADR-0005](0005-flutter-rust-bridge.md)、[DELEGATION](../DELEGATION.md)

## 背景

2026-12-11 の並行開発（PR 3 本の CI を同時に回し、他 AI が次の実装を進める）で、次の衝突が繰り返し起きた。

| ファイル | 種類 | 起きたこと |
|---|---|---|
| `app/lib/src/rust/frb_generated*.dart`、`app/rust/src/frb_generated.rs` | FRB 生成コード | develop を取り込むたびに衝突。「ours を採ってクラウドで再生成 → 生成コミットは GITHUB_TOKEN なので CI が走らない → 空コミットで再実行」の手作業が毎回発生（#49・#57・#60） |
| `docs/ARCHITECTURE.md`・`docs/REAL_DEVICE_CHECKLIST.md` | 共有 docs | 機能 PR ごとに同じ節の末尾へ追記して衝突（#45・#46・#49・#57・Z1）。RD 番号の重複（E2 が I1 と同じ RD-22 を採った） |
| `core/deny.toml` の許可理由コメント、`app/assets/licenses/rust.txt` | 共有設定・生成物 | 依存を足す PR 同士で衝突 |
| `app/rust/src/api/mod.rs`・`app/rust/Cargo.toml`・`Cargo.lock` | 登録リスト | 新しい API/crate を足す PR 同士で衝突 |

衝突のたびに CI（iOS 統合テストを含め 30〜40 分）が最初からやり直しになり、CI 枠（同時 3 本）を圧迫していた。

## 決定

### 1. FRB 生成コードはコミットしない（CI とビルドで生成）

- `app/lib/src/rust/**` と `app/rust/src/frb_generated.rs` を `.gitignore` に入れ、リポジトリから外す。
- Dart をビルド・解析・テストするすべてのジョブ（analyze-test、android、ios、統合テスト、Test Lab、BrowserStack、互換検査で Dart を使うもの、リリースビルド）は、最初に共通の composite action（`.github/actions/frb-generate`）で `flutter_rust_bridge_codegen 2.13.0` を実行する。codegen のバイナリはキャッシュする。
- `frb-codegen.yml`（作業ブランチへの生成コミット）は廃止する。生成物の差分による衝突・空コミットでの再実行がなくなる。
- 生成結果は CI の artifact に残し、レビューで必要なら参照する。生成器のバージョンは `=2.13.0` に固定のまま（ADR-0005）。
- ローカルで Flutter を動かさない運用（ADR-0007、RAM 8GB）なので、AI 実装者が生成コードを手元で読む必要があるときは CI の artifact を使う。

### 2. 第三者ライセンス一覧（`app/assets/licenses/rust.txt` 等）もビルド時に生成

- 生成スクリプト（`tool/gen_third_party_licenses.py`）を CI とリリースビルドで実行し、アプリに同梱する。リポジトリには置かない（`NOTICE` とポリシー文書は従来どおりコミット）。
- 依存の許可は従来どおり `cargo-deny` で検査する。

### 3. 共有 docs は「断片ファイル」で出し、マージ後にまとめて反映する

- 機能 PR は `docs/ARCHITECTURE.md`・`docs/REAL_DEVICE_CHECKLIST.md`・`docs/FEATURES.md`・`docs/PROGRESS.md`・`docs/OSS_RESEARCH.md` を直接編集しない。代わりに `docs/changes/<ブランチ名の最後の部分>.md` を 1 つ追加し、次の見出しの下に書く（該当がなければ省略）。
  - `## ARCHITECTURE`（追記する文と、入れる節の名前）
  - `## REAL_DEVICE`（実機で確認する項目。**RD 番号は書かない**）
  - `## FEATURES`（状態を変える機能 ID）
  - `## OSS`（追加した依存とライセンス、`deny.toml` に書いていた許可理由）
- マージ後、Claude（または委譲先）が docs 一括 PR で断片を各文書へ反映し、RD 番号をその時点で連番で振り、断片ファイルを削除する。docs だけの PR は CI 対象外なので即マージできる（ADR-0010）。
- `core/deny.toml` の許可理由コメントは断片の `## OSS` に書き、一括 PR で `docs/OSS_RESEARCH.md` に集約する（`deny.toml` 自体は許可ライセンスの一覧だけを持つ）。

### 4. 登録リストは衝突しにくい書き方にし、ロックファイルは再生成で解く

- `app/rust/src/api/mod.rs`・`Cargo.toml` の依存は 1 行 1 項目・アルファベット順を保つ（隣接行の衝突を減らす）。
- `Cargo.lock` が衝突したら develop 側を採って `cargo update --offline -w` で再生成する（手で混ぜない）。

## 結果

- 生成コード・ライセンス一覧・共有 docs による衝突と、それに伴う CI の再実行がなくなる。
- 代わりに各 CI ジョブに codegen の時間（キャッシュ時 1〜2 分見込み）が加わる。パブリックリポジトリのため GitHub Actions の追加費用はない。
- 必須チェックの名前は変えない（スキップしない）。
- 移行は 1 本の PR で行い、移行 PR のマージ後に開く機能 PR から新ルールに従う。移行時点で開いている PR は develop を取り込み、生成ファイルの削除を受け入れる。
