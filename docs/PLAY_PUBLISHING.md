# Google Play Developer API による配信

GitHub Actions から Google Play の**内部テスト**へ AAB を配信し、ストア掲載情報（説明文・画像）を更新する仕組み。鍵ファイルを使わない（Workload Identity Federation）。別の Android アプリでも同じ手順で使える。

## 安全上の約束

- 書き込むトラックは `internal` だけ（`tool/play/publish.mjs` の `ALLOWED_TRACK`）。製品版・オープン/クローズドテストには触れない。広げるのはコード変更とレビューを経た場合だけ。
- 掲載情報の変更は `changesNotSentForReview=true` で保存する。審査への送信と一般公開は Play Console で人が行う。変更が自動で審査に送られる設定のアプリ（管理公開がオフ）では API がこの指定を拒否するので、掲載情報の更新は失敗のまま止める。オーナーが審査送信を承認した場合に限り、`send_for_review: true` で指定なしの保存（= 審査送信）を行う。
- 内部テストのリリースは、同じ理由で拒否されたときだけ指定なしでコミットする。その編集に含まれるのは内部テストのリリースだけで、Play Console の「内部テストとして公開」と同じ操作になる。
- 認証は短命のアクセストークン（30 分）だけ。JSON 鍵は発行しない。組織ポリシーで鍵作成を禁止してもよい。
- 配信用サービスアカウントは Test Lab 用と別にし、Play Console では対象アプリだけに最小限の権限を与える。
- 費用: Play Developer API・IAM・Workload Identity Federation は無料。Cloud の課金を有効にする必要はない。

## 構成

| 要素 | 値（このリポジトリ） |
| --- | --- |
| Google Cloud プロジェクト | `pdf-app-testing`（番号 273459635638。Test Lab と共用。課金なし） |
| WIF プール / プロバイダ | `github-actions` / `github`（Test Lab と共用。リポジトリを CEL 条件で制限） |
| 配信用サービスアカウント | `play-publisher@pdf-app-testing.iam.gserviceaccount.com`（Cloud の IAM ロールなし） |
| 信頼する主体 | OIDC subject `repo:yukinuma-cpu@288662866/pdf-no-app@1488866578:environment:play-publish` だけ（このリポジトリは GitHub の immutable subject を使う） |
| GitHub environment | `play-publish`（デプロイ元は `main` だけ） |
| Play Console の権限 | このアプリだけ: 「テスト版トラックとしてのアプリのリリース」「ストアでの表示の管理」（閲覧系は自動付与） |
| 設定ファイル | `docs/store/play/config.json`（パッケージ名・言語・画像の並び順） |

Test Lab 用の `github-test-lab@` は Play Console に登録しない。配信用の `play-publisher@` は Test Lab の権限を持たない。

## 使い方

すべて `main` から実行する（environment の制限）。

### 1. ビルドから内部テストまで

`release-candidate` を `release_play_internal: true` で実行する。署名付き AAB を作り、同じ実行の中で `play-publish` が内部テストへ配信する。リリースノートは `docs/store/play/release-notes/<言語>.txt`（各 500 文字以内）。

### 2. 作成済みの AAB を配信する

`play-publish` を `mode: internal`、`aab_run_id: <release-candidate の run id>` で実行する。`main` の `release-candidate` 以外の成果物は拒否する。versionCode は Play 上の既存のものより大きい必要がある。

### 3. 掲載情報の更新

1. `mode: pull` で現在の掲載文を取得し、成果物 `play-listing` を `docs/store/play/listings/<言語>/` に置いてコミットする（`title.txt`、`short_description.txt`、`full_description.txt`）。
2. 文面を編集して PR でレビューする。
3. `mode: listing` を `update_text: true` で実行する。`screenshots_run_id` に `flutter` のストア画像実行（`store_screenshots: true`）の run id を入れると、スマホ・7 インチ・10 インチの画像も差し替える。
4. まず `commit: false` で検証だけ行い、ログを確認してから `commit: true` で保存する。保存しても審査には送られない（自動送信のアプリでは `send_for_review` を付けない限り保存されない）。

## 初期設定（新しいアプリで使うとき）

前提: Google Cloud プロジェクトと、GitHub 用の WIF プール・プロバイダ（[FIREBASE_TEST_LAB.md](FIREBASE_TEST_LAB.md) と同じ手順。属性マッピングは `google.subject=assertion.sub`、`attribute.repository=assertion.repository`、条件で対象リポジトリに限定）。

1. **API を有効化**: Cloud Console で「Google Play Android Developer API」（`androidpublisher.googleapis.com`）を有効にする。
2. **サービスアカウント作成**: IAM → サービスアカウント → 作成。名前 `play-publisher`。プロジェクトのロールは付けない。鍵は作らない。
3. **WIF からの借用を許可**: そのサービスアカウントの「アクセス権を持つプリンシパル」に、次のプリンシパルへ「Workload Identity ユーザー」（`roles/iam.workloadIdentityUser`）を付ける。
   ```
   principal://iam.googleapis.com/projects/<プロジェクト番号>/locations/global/workloadIdentityPools/<プール>/subject/repo:<owner>/<repo>:environment:play-publish
   ```
   `<owner>/<repo>` の部分は実際の OIDC subject に合わせる。immutable subject を使うリポジトリでは `<owner>@<owner_id>/<repo>@<repo_id>` になる。`gh api repos/<owner>/<repo>/actions/oidc/customization/sub` の `sub_claim_prefix` で確認できる。

   gcloud の場合:
   ```
   gcloud iam service-accounts add-iam-policy-binding play-publisher@<プロジェクト>.iam.gserviceaccount.com \
     --role=roles/iam.workloadIdentityUser \
     --member="principal://iam.googleapis.com/projects/<番号>/locations/global/workloadIdentityPools/<プール>/subject/repo:<owner>/<repo>:environment:play-publish"
   ```
   `roles/iam.workloadIdentityUser` にアクセストークン発行の権限が含まれるので、トークン作成者ロールは付けない。プロジェクト単位で「サービス アカウント トークン作成者」や「編集者」を持つ別のアカウントは、このサービスアカウントも借用できる。分離を保つため、プロジェクトの IAM にそうした広いロールを増やさない。
4. **Play Console で招待**: ユーザーと権限 → 新しいユーザーを招待 → メールアドレスにサービスアカウントのアドレス。アカウント管理者にせず、「アカウント全体に対する権限」も付けない。「アプリの権限」で対象アプリだけを追加し、次の 2 つだけにチェックする（「アプリ情報の閲覧」「アプリの品質情報の閲覧」「ポリシーに関する申告」は自動で付く）。
   - リリース: 「テスト版トラックとしてのアプリのリリース」（「製品版としてのリリース」と「テスト版トラックの管理、テスターリストの編集」は付けない）
   - ストアでの表示: 「ストアでの表示の管理」
5. **GitHub environment**: Settings → Environments → `play-publish` を作り、Deployment branches を `main` だけにする。シークレットは不要。
6. **ワークフロー**: `.github/workflows/play-publish.yml` と `tool/play/publish.mjs` をコピーし、`env` の `WIF_PROVIDER`・`WIF_SERVICE_ACCOUNT` と `docs/store/play/config.json` を書き換える。
7. **確認**: `mode: pull` を実行し、掲載文が取れれば認証と権限は正しい。

最初の AAB だけは Play Console から手動でアップロードする必要がある（API はアプリが Play 上に存在することを前提とする）。

## トラブルシューティング

| 症状 | 原因と対処 |
| --- | --- |
| `auth` で `Permission 'iam.serviceAccounts.getAccessToken' denied` | 手順 3 のバインディングがない、または subject が違う（environment 名・リポジトリ名の綴り）。 |
| API が 403 `The caller does not have permission` | Play Console の招待が未承認・権限不足、または別アプリに付けた。反映に最大 24 時間かかることがある。 |
| API が 403 `has not been used in project` | 手順 1 の API 有効化がない。 |
| 400 `APK specifies a version code that has already been used` | versionCode を上げて再ビルドする。 |
| `changesNotSentForReview` に関する 400（掲載情報） | このアプリは変更が自動で審査に送られる設定。自動送信を避けるため、掲載情報の更新は失敗のまま止める。審査送信をオーナーが承認していれば `send_for_review: true` で再実行する。 |
| `auth` が `getAccessToken denied` で subject は合っているように見える | リポジトリが immutable subject を使っている。上記のコマンドで実際の prefix を確認し、プリンシパルを作り直す。 |
