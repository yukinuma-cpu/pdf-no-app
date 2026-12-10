# pdf-no-app プロジェクトライセンス調査

> 調査: Codex（公式原文を照合）、レビュー: Claude（2026-12-09）。
> **結果: 第4章の独自ライセンス案と CLA は不採用。** オーナーは改変・再配布・商用利用が許可されることを理解したうえで標準の Apache-2.0 を採用した（D-005、[ADR-0008](../adr/0008-project-license.md)）。本書は検討経緯の記録として残す。

**調査・取得日 2026-12-09（JST）**。以下のリンク先は、別記がない限り同日に確認した。評価対象は「PDFのアプリ」の独自コード。第三者コンポーネントには各権利者の条件を適用する。

## 1. 結論

**調査した既存ライセンスに、オーナー要件をすべて満たすものはなかった。** 最も近い設計上の土台は **PolyForm Strict 1.0.0**。非商用利用を認め、一般再配布を許諾しない。ただし、個人改変も許諾の対象外で、非商用利用の範囲は自己所有端末での個人利用より広い。Strict の構造を参考に、個人ビルド・改変・広告削除、GitHub 上のフォークと PR、公式配布に必要な寄稿許諾を明記した独自の source-available ライセンスを推奨する。外部寄稿には、マージ前に明示同意を取得する短い CLA を併用する。 [PolyForm Strict 1.0.0](https://polyformproject.org/licenses/strict/1.0.0)

## 2. 候補の要件別評価

**○＝満たす、×＝満たさない、△＝一部満たすか、追加許諾・解釈に依存する。** 禁止の行では、許諾を留保する場合も○とした。商用利用は業務内利用を含めて評価した。学習・研究は非商用を前提とし、「私的ビルド・改変」には自己所有端末での日常利用も含む。「PR」はパッチの作成・送信までを評価し、オーナーの商用配布権は別途確認した。表中の記号は、直後の原文抜粋と公式 URL を参照する。抜粋は各15語以内。

### PolyForm 系

| オーナー要件 | Strict 1.0.0（S） | Noncommercial 1.0.0（N） | Internal Use 1.0.0（I） | Perimeter 1.0.1（P） | Shield 1.0.0（H） |
|---|---|---|---|---|---|
| ソース閲覧を許可 | ○ G1 | ○ G1 | ○ G1 | ○ G1 | ○ G1 |
| 学習・研究を許可 | ○ S2 | ○ N2 | △ I2、業務内に限る | ○ P2 | ○ H2 |
| 私的ビルド・改変を許可 | × S1、改変除外 | ○ N3 | △ I2・I3、私用の明示なし | ○ P2・P3 | ○ H2・H3 |
| 個人ビルドの広告削除を許可 | × S1、改変除外 | ○ N3 | △ I2・I3、私用の明示なし | ○ P3 | ○ H3 |
| GitHub 規約内のフォークを許可 | ○ G1 | ○ G1 | ○ G1 | ○ G1 | ○ G1 |
| PR を許可 | △ G1・S1、改変許諾が不足 | ○ N1・N3 | △ I1・I2、一般のパッチ送付に追加許諾が必要 | ○ P1・P3 | ○ H1・H3 |
| アプリ・改変版の無断再配布を禁止 | ○ S1 | × N1 | ○ I1 | △ P1・P2、競合する提供を制限 | △ H1・H2、競合する提供を制限 |
| APK・IPA の無断配布を禁止 | ○ S1 | × N1、形式の限定なし | ○ I1 | △ P1・P2、形式の限定なし | △ H1・H2、形式の限定なし |
| 改変版の無断ストア公開を禁止 | ○ S1 | × N1、非商用で許される範囲あり | ○ I1 | △ P1・P2、ストア公開自体の禁止なし | △ H1・H2、ストア公開自体の禁止なし |
| 第三者の無断商用利用を禁止 | △ S2、指定組織の扱いが広い | △ N2、指定組織の扱いが広い | × I2、社内業務を許可 | △ P2、非競合の商用利用可 | △ H2、非競合の商用利用可 |
| GitHub 規約の範囲外での無断転載を禁止 | ○ S1 | × N1 | ○ I1 | × P1、競合しない転載が可能 | × H1、競合しない転載が可能 |
| 公式を装う配布を禁止 | ○ S1、配布自体が対象外 | △ N1、なりすましの明文なし | ○ I1、配布自体が対象外 | △ P2、競合制限はあるがなりすましの明文なし | △ H2、同左 |

- **S** — S1 “other than distributing the software or making changes or new works based on the software”、S2 “Any noncommercial purpose is a permitted purpose”。指定組織は資金源や資金に伴う義務にかかわらず許容されるため、商業性のある境界事例も一律に排除する文言ではない。 [Strict 原文](https://polyformproject.org/licenses/strict/1.0.0)
- **N** — N1 “to distribute copies of the software” と “with changes and new works”、N2 “Any noncommercial purpose is a permitted purpose”、N3 “make changes and new works”。Strict と同じ指定組織条項があり、配布には Notices 条項も適用される。 [Noncommercial 原文](https://polyformproject.org/licenses/noncommercial/1.0.0)
- **I** — I1 “you may not distribute the software”、I2 “internal business operations of you and your company”、I3 “make changes and new works”。 [Internal Use 原文](https://polyformproject.org/licenses/internal-use/1.0.0)
- **P** — P1 “to distribute copies of the software”、P2 “any product that competes with the software”、P3 “make changes and new works”。無償でも、代替品として売り込む場合は競合になり得る。 [Perimeter 原文](https://polyformproject.org/licenses/perimeter/1.0.1)
- **H** — H1 “to distribute copies of the software”、H2 “competes with the software or any product the licensor or any of its affiliates provides”、H3 “make changes and new works”。引用箇所に続く限定により、後者は対象ソフトを用いた製品。無償の競合も対象になり得る。 [Shield 原文](https://polyformproject.org/licenses/shield/1.0.0)
- **G1** — GitHub D.5 “view and ‘fork’ your repositories”。閲覧とフォークは、公開 GitHub リポジトリに適用される独立の根拠。 [GitHub ToS D.5](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service#5-license-grant-to-other-users)

### その他の候補

| オーナー要件 | Business Source 1.1（B） | Commons Clause + Apache-2.0（C） | Elastic 2.0（E） | Functional Source 1.1（F） | 無ライセンス・権利留保（R） | CC BY-NC-ND 4.0（D） |
|---|---|---|---|---|---|---|
| ソース閲覧を許可 | ○ G1 | ○ G1 | ○ G1 | ○ G1 | ○ G1 | ○ G1 |
| 学習・研究を許可 | ○ B1、非本番 | ○ C1 | ○ E1 | ○ F2 | △ R1、閲覧・法定例外の範囲 | ○ D1・D2、非商用 |
| 私的ビルド・改変を許可 | △ B1、改変可、日常利用が非本番か不明 | ○ C1 | ○ E1 | ○ F1 | △ R1、明示許諾なし | ○ D2、非商用かつ改変版非公開 |
| 個人ビルドの広告削除を許可 | △ B1、改変可、実行は非本番の範囲 | ○ C1 | △ E1・E2、ライセンスキー機能に及ぶ場合は除外 | ○ F1 | △ R1、明示許諾なし | ○ D2、非商用かつ非公開 |
| GitHub 規約内のフォークを許可 | ○ G1 | ○ G1 | ○ G1 | ○ G1 | ○ G1 | ○ G1 |
| PR を許可 | ○ B1 | ○ C1 | ○ E1 | ○ F1 | △ R1、PR 機能は使えるが改変・提出の明示許諾なし | △ D2、公開 PR での改変コード共有には追加許諾が必要 |
| アプリ・改変版の無断再配布を禁止 | × B1 | × C1・C2 | × E1 | × F1 | ○ R1 | × D1・D2、未改変版の非商用配布可 |
| APK・IPA の無断配布を禁止 | × B1 | × C1・C2 | × E1 | × F1 | ○ R1 | △ D1・D2、未改変の対象バイナリや技術的変換は配布可能な場合あり |
| 改変版の無断ストア公開を禁止 | × B1 | × C1・C2、無償公開全般は制限しない | × E1 | × F1、非競合の公開可 | ○ R1 | ○ D2、改変物の共有を許諾しない |
| 第三者の無断商用利用を禁止 | △ B1・B2、商用の非本番利用や移行後の利用が残る | △ C2、販売の定義に入る行為のみ | × E1、商用全般の禁止はなくホスト型提供等に限定 | △ F1・F3、競合する商用提供を制限し、後に緩和 | △ R1、許諾を要する利用は留保、業務での実行等を一律に禁止する条文なし | ○ D1、許諾対象行為を非商用に限定 |
| GitHub 規約の範囲外での無断転載を禁止 | × B1 | × C1・C2 | × E1 | × F1 | ○ R1 | × D1、未改変の転載可 |
| 公式を装う配布を禁止 | △ B3、商標権留保 | △ C3、商標権留保 | △ E3、適用法に委ねる | △ F4、名称・商標の権利留保 | ○ R1、許諾を要する配布自体を留保 | △ D3、公式性の表示を許諾しないが、未改変版の配布は可能 |

- **B** — B1 “copy, modify, create derivative works, redistribute, and make non-production use”、B2 “whichever comes first”、B3 “any right in any trademark or logo”。各版は Change Date または初回公開から4年の早い方で GPL 互換の Change License に移る。Additional Use Grant で本番利用の許可を追加できるが、標準の再配布許諾は残る。 [MariaDB Business Source License 1.1](https://mariadb.com/bsl11)
- **C** — C1 “reproduce and distribute copies” と “in Source or Object form”、C2 “the right to Sell the Software”、C3 “trade names, trademarks, service marks, or product names”。Commons Clause の販売制限は、機能に実質的な価値を依存する製品・サービスを対価と引き換えに第三者へ提供する場合に作用する。 [Commons Clause v1.0](https://commonsclause.com/)、[Apache-2.0 §§2・4・6](https://spdx.org/licenses/Apache-2.0.html)
- **E** — E1 “use, copy, distribute, make available, and prepare derivative works”、E2 “disable, or circumvent the license key functionality”、E3 “subject to applicable law”。広告表示コードの変更とライセンスキーで保護された機能の変更の区別が必要。 [Elastic License 2.0](https://www.elastic.co/licensing/elastic-license)
- **F** — F1 “use, copy, modify, create derivative works” と “redistribute the Software”、F2 “for non-commercial education” と “for non-commercial research”、F3 “commercial product or service”、F4 “trademarks, trade names, service marks or product names”。版ごとに公開から2年で Apache-2.0 または MIT の追加許諾が有効になる。 [FSL 1.1 Apache 版原文](https://fsl.software/FSL-1.1-ALv2.template.md)、[FSL 1.1 MIT 版原文](https://fsl.software/FSL-1.1-MIT.template.md)
- **R** — ライセンス原文なし。R1 は GitHub の説明 “without a license, the default copyright laws apply”。法定例外には別途検討が必要で、個人改変や寄稿の権限を安定して伝える手段としては不十分。 [GitHub「Licensing a repository」](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository)、[著作権法](https://laws.e-gov.go.jp/law/345AC0000000048)
- **D** — D1 “reproduce and Share the Licensed Material”、D2 “produce and reproduce, but not Share, Adapted Material for NonCommercial purposes only”、D3 “granted official status”。§2(a)(4) の技術的変更は、それだけでは Adapted Material にならない。ソースからのコンパイルが特定の事例で技術的変更にとどまるかは **UNVERIFIED**。未改変のバイナリ自体を CC の対象にした場合には、非商用共有が明示的に許される。 [CC BY-NC-ND 4.0 §§2–3](https://creativecommons.org/licenses/by-nc-nd/4.0/legalcode.en)

## 3. 互換性と権利処理

### 依存関係と配布時の表示

ローカルの `app/pubspec.yaml` は `pdfrx` 3.5.0、`flutter_rust_bridge` 2.13.0、`material_ui`、`file_picker`、`cupertino_icons` などを宣言している。`app/rust/Cargo.toml` は FRB とローカルの `pdfapp_core` に依存し、Rust ロックファイルには `rusqlite` と `libsqlite3-sys` がある。`core/deny.toml` は MIT、MIT-0、Apache-2.0、Apache-2.0 WITH LLVM-exception、BSD-2/3-Clause、ISC、Zlib、**Boost Software License** `BSL-1.0`、Unicode 2種、CC0、Unlicense を許可している。MariaDB の Business Source License 1.1 とは別物。設定は自作の非公開クレートを除外する。**Android・iOS の実配布物の全推移的依存がこのリストに収まるかは UNVERIFIED**。Dart、Flutter エンジン、フォント、ネイティブ同梱物、SDK は Rust の許可リストからは確定できない。 [LICENSE_POLICY.md](/C:/Users/yuki2/dev/pdf-no-app/docs/LICENSE_POLICY.md)、[OSS_RESEARCH.md](/C:/Users/yuki2/dev/pdf-no-app/docs/OSS_RESEARCH.md)、[deny.toml](/C:/Users/yuki2/dev/pdf-no-app/core/deny.toml)、[pubspec.yaml](/C:/Users/yuki2/dev/pdf-no-app/app/pubspec.yaml)、[Cargo.toml](/C:/Users/yuki2/dev/pdf-no-app/app/rust/Cargo.toml)、[SPDX Boost Software License](https://spdx.org/licenses/BSL-1.0.html)

**許可リストのライセンスは、各条件を満たせば独自コードと組み合わせて商用配布できる。** 制限の対象を独自コードに限定し、同梱 OSS の利用・改変・再配布権を保持する。各リリースの `NOTICE` または第三者ライセンス一覧には、対象コンポーネント、著作権者、適用ライセンス、必要な原文・表示を収録し、アプリ内からも確認できるようにする。

| 原文で確認した区分 | 配布時に残る主な条件 |
|---|---|
| MIT、MIT-0、ISC | MIT はコピーまたは実質的部分に著作権・許諾表示。ISC は著作権・許諾表示。MIT-0 は表示を許諾条件にしていない。 [MIT](https://spdx.org/licenses/MIT.html)、[MIT-0](https://spdx.org/licenses/MIT-0.html)、[ISC](https://spdx.org/licenses/ISC.html) |
| BSD-2/3-Clause | ソースでは表示・条件・免責を保持し、バイナリでは付属資料等に再掲。3-Clause には無断の推奨・宣伝利用の制限もある。 [BSD-2-Clause](https://spdx.org/licenses/BSD-2-Clause.html)、[BSD-3-Clause](https://spdx.org/licenses/BSD-3-Clause.html) |
| Apache-2.0、LLVM 例外付き | ライセンス写し、該当するソース表示、改変ファイルの変更表示、上流 `NOTICE` がある場合の関連表示を扱う。LLVM 例外はコンパイルで組み込まれた部分等に例外を設けるため、実物の適用範囲を確認する。 [Apache-2.0 §4](https://spdx.org/licenses/Apache-2.0.html)、[LLVM-exception](https://spdx.org/licenses/LLVM-exception.html) |
| Zlib、Boost 1.0 | Zlib は出所の虚偽表示禁止、改変ソースの明示、ソース配布時の通知保持。Boost は通知保持が原則で、ソース処理で生成した機械実行形式のみのコピーには例外がある。 [Zlib](https://spdx.org/licenses/Zlib.html)、[BSL-1.0](https://spdx.org/licenses/BSL-1.0.html) |
| Unicode、CC0、Unlicense | Unicode の通知はコピーまたは付随文書に収録する。CC0 と Unlicense はそれぞれの権利放棄・許諾条件に従い、来歴は台帳に記録する。 [Unicode-3.0](https://spdx.org/licenses/Unicode-3.0.html)、[Unicode-DFS-2016](https://spdx.org/licenses/Unicode-DFS-2016.html)、[CC0-1.0](https://spdx.org/licenses/CC0-1.0.html)、[Unlicense](https://spdx.org/licenses/Unlicense.html) |

- **PDFium**。上流 `LICENSE` の先頭に BSD-3-Clause 系条件があり、同ファイルには Apache-2.0 等の本文も収録されている。配布物では PDFium 本体の表示に加え、実際に組み込んだ `third_party` の条件を照合する。台帳は FreeType、libjpeg-turbo、OpenJPEG、lcms、ICU、zlib、Abseil を確認候補として挙げている。FreeType で FTL を選択して配布する場合は、その表示条件を確認する。配布元にライセンス収集工程はあるが、**pdfrx が取得する `chromium/8125` の Android/iOS 各成果物の完全な収録一覧・通知は UNVERIFIED**。固定版の配布アーカイブと最終パッケージを突き合わせる必要がある。 [PDFium 上流 LICENSE](https://pdfium.googlesource.com/pdfium/+/main/LICENSE)、[pdfium-binaries のビルド工程](https://github.com/bblanchon/pdfium-binaries/blob/master/build.sh)、[FTL 原文](https://spdx.org/licenses/FTL.html)、[OSS_RESEARCH.md](/C:/Users/yuki2/dev/pdf-no-app/docs/OSS_RESEARCH.md)
- **SQLite**。SQLite 上流は配布用本体コードと文書をパブリックドメインに献呈している。バインディング、ビルド用コード、拡張、特定のバンドル版は別途確認する。パブリックドメイン献呈の法域別の扱いと最終成果物の来歴は **UNVERIFIED**。 [SQLite Copyright](https://www.sqlite.org/copyright.html)

### GitHub と外部寄稿

- **D.5** は、公開コンテンツの閲覧と、GitHub の機能が許すサービス内での利用・表示・フォーク等を認める。外部ミラーや APK/IPA の配布を一般的に許諾する根拠にはならない。**D.6** はライセンス表示のあるリポジトリへの投稿について、原則として同じ条件で投稿内容を許諾する。別途の寄稿契約があれば、その契約が優先する。現行の **D.4** は GitHub とその関連会社にサービスや AI 開発・学習等の権限を定めている。第三者商用利用を制限する方針を決める際は、公開ホスティング自体に伴う許諾も考慮する。 [GitHub ToS D.4–D.6](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service#4-license-grant-to-us)
- **CLA を推奨する。** D.6 の標準条件だけでは、個人利用限定の寄稿コードをオーナーが広告・課金付きの公式アプリに組み込み、ストアに配布を許可する権限が不足する。CLA には寄稿者による権限の表明、オーナーへの非独占の商用利用・改変・配布・再許諾、公衆へのプロジェクト条件での公開を明記する。著作権は寄稿者に残る。雇用主や共同著作者が権利を持つ部分は権限者の同意が必要。DCO の sign-off は来歴・提出権限の証明に使えるが、公式配布用の追加権限には別の明示的な grant が必要で、標準 DCO にはオープンソースライセンスを前提とする文言もある。DCO と専用 grant を組み合わせる方式でも、同意の範囲と記録を管理する必要があるため、本件では一つの CLA が扱いやすい。 [GitHub ToS D.6](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service#6-contributions-under-repository-license)、[DCO 1.1 原文](https://developercertificate.org/)、[著作権法第59条・第63条](https://laws.e-gov.go.jp/law/345AC0000000048)
- **識別子と GitHub 表示。** SPDX では `LicenseRef-PdfNoApp-Personal-Use-1.0` のような独自参照を使い、対応する本文を明示する。GitHub の表示は Licensee の検出結果に依存する。「Other」相当になる見込みだが、当該ドラフトの確定文面での UI 表示は **UNVERIFIED**。 [SPDX ライセンス式仕様](https://spdx.github.io/spdx-spec/v3.0/annexes/SPDX-license-expressions/)、[GitHub のライセンス検出](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository#detecting-a-license)

### App Store と Google Play

- **Apple。** 権利を持つオーナーによる配布と、独自コードの個人ビルド限定ライセンスは、適用先を明示すれば両立するという評価。App Review Guidelines §5.2.1 は、権利を保有・許諾された提出者と、誤認を招かない名称等を求める。Developer Program License Agreement の Schedule 1 §3.2 では独自 EULA を出さない場合に標準 EULA が適用され、独自 EULA には所定の最低条件がある。標準 EULA §a はストア版の再配布・改変等を原則制限し、適用法や同梱のオープンソース部品のライセンスで認められる範囲を留保する。リポジトリのソースから作る私的ビルドの許諾と、公式ストア版の利用許諾を明示すれば、標準 EULA との明白な衝突は見当たらない。広告削除のアプリ内課金については、§3.1.1 と該当地域の契約条件も適用される。実際の審査結果と開発者アカウントで同意する契約版は **UNVERIFIED**。 [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)、[Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)、[Apple 標準 EULA §a](https://www.apple.com/legal/internet-services/itunes/dev/stdeula/)、[独自 EULA の設定](https://developer.apple.com/help/app-store-connect/manage-app-information/provide-a-custom-license-agreement/)
- **Google Play。** DDA §§4.4、5.1–5.3 では、権利の帰属を維持しつつ、Google に運営・提供等に必要な権限を与え、利用者にも製品の利用等を認める。§5.3 にはアイコンの色やテーマの変更等も含まれる。独自 EULA が DDA と抵触する範囲では DDA が優先する。リポジトリ側の商標・アイコンの留保は、オーナーがストア規約に基づいて与える権利に及ばないようにする。確認した条項からは、独自コードを OSS 化する条件は見当たらない。個別の提出・審査結果は **UNVERIFIED**。 [Google Play Developer Distribution Agreement §§4–5](https://play.google/developer-distribution-agreement.html)

## 4. 独自ライセンス案

**DRAFT／未採用。オーナーの確認が必要。採用前に、できれば知的財産とアプリ配布に詳しい法律専門家のレビューを受ける。** 準拠法、日英の優先言語、権利者の正式名称は採用時に確定する。

### 日本語案 — PDFのアプリ ソース利用許諾 1.0

1. **定義。** 「オーナー」とは、この許諾を付してコードを提供する `[権利者の正式名称]` をいいます。「対象コード」とは、オーナーがこの許諾を明示して提供し、許諾する権限を持つ `pdf-no-app` のコードをいいます。「公式アプリ」とは、オーナーまたはオーナーが書面で認めた配布者が公式版として提供する「PDFのアプリ」をいいます。「個人利用」とは、自然人が自己所有の端末で、自分のために非商用で使用することをいいます。業務、雇用主や顧客のための利用、第三者へのサービス提供は個人利用の範囲外です。
2. **許可。** オーナーは、この条件に従う限り、対象コードを閲覧し、非商用の学習・研究のために調べることを、無償かつ非独占で許可します。個人利用のために、対象コードの取得、複製、ビルド、改変、インストール、実行ができます。自分でソースから作る個人ビルドでは、広告表示を無効化または削除できます。オーナーの指定リポジトリに提案するためにパッチを作成し、プルリクエストで必要な差分を送信できます。
3. **追加許可を要する行為。** 第2条・第4条、適用法または別途の許諾で認められた範囲を除き、対象コードを商用・業務で使用すること、ソースの全部または一部を転載・ミラーすること、対象コードを含むアプリや改変物を第三者に配布・公開・提供することには、オーナーの事前の書面による許可が必要です。APK、IPA、その他のビルド、ストア掲載、ダウンロード提供、個別送付を含みます。第三者は、非公式の配布物を公式アプリと表示したり、オーナーが承認したと誤認させたりしてはなりません。
4. **GitHub と公式配布。** この許諾は、GitHub 利用規約が GitHub または他の利用者に与える権利を制限しません。これには、公開リポジトリの閲覧および GitHub が提供する機能によるサービス内のフォークが含まれます。公式アプリには、その配布経路で適用されるストア規約とエンドユーザー向け条件が適用されます。
5. **寄稿。** オーナーは、対象コードへの寄稿を取り込む前に、次の許諾に対する寄稿者または権限者の明示同意を取得します。同意した寄稿者は、寄稿の著作権を保持し、自分が許諾できる範囲で、オーナーに対し、寄稿を複製、使用、翻案、組み込み、公衆送信、配布および再許諾する、全世界・無償・非独占・撤回不能の権利を著作権の存続期間にわたり付与します。この権利は、本プロジェクトの開発、プロジェクトライセンスによるソース公開、広告やアプリ内課金を含む公式アプリの提供、ストアや配布者への必要な再許諾に及びます。寄稿者はこの許諾を行う権限があることを確認し、第三者の素材と適用条件があれば提出時に明示します。
6. **名称・アイコンと第三者コンポーネント。** この許諾によって、「PDFのアプリ」の名称、商標、ロゴ、公式アイコンの権利は付与されません。オーナーが別途認めた使用や法令が認める使用には、その根拠が適用されます。第三者コンポーネントはそれぞれのライセンスまたは権利条件に従います。`NOTICE` と各コンポーネントの表示を参照してください。この許諾によって第三者コンポーネントに関して付与済みの権利は制限されません。
7. **保証。** 対象コードは現状のまま提供されます。適用法が許す範囲で、オーナーは明示・黙示の保証を行いません。法令上排除できない権利は維持されます。
8. **終了。** この条件に違反すると、本許諾で与えられた権利は終了し、当該許諾に依存する使用を停止する必要があります。別途の寄稿許諾、GitHub 利用規約、第三者ライセンスおよび適用法に基づく権利には、それぞれの条件が適用されます。
9. **準拠法。** 適用される強行法規を害しない範囲で、本許諾には `[日本法（要確認）]` を適用します。

### English draft — PDF no App Source License 1.0

1. **Definitions.** “Owner” means `[legal name of the rights holder]`, who provides the code under this license. “Covered Code” means the code in `pdf-no-app` that the Owner expressly offers under this license and has authority to license. “Official App” means “PDFのアプリ” as released as official by the Owner or a distributor authorized in writing by the Owner. “Personal Use” means noncommercial use by an individual for themselves on devices they own. Work or business use, use for an employer or client, and providing services to others fall outside Personal Use.
2. **Permissions.** The Owner gives you nonexclusive, royalty-free permission, subject to these terms, to view the Covered Code and study it for noncommercial learning and research. For Personal Use, you may obtain, copy, build, modify, install and run it. You may disable or remove ads in a personal build that you make from source. You may prepare patches for the Owner’s designated repository and submit the necessary changes through a pull request.
3. **Uses requiring further permission.** Except as allowed by sections 2 and 4, applicable law, or a separate license, you need the Owner’s prior written permission to use the Covered Code for commercial or business purposes, repost or mirror any of its source, or distribute, publish or provide to others an app or modified work containing it. This includes APKs, IPAs, other builds, store listings, downloads and direct transfers. Third parties must not present an unofficial distribution as the Official App or falsely imply the Owner’s approval.
4. **GitHub and official distribution.** This license does not limit rights granted to GitHub or its users under the GitHub Terms of Service. Those rights include viewing public repositories and forking them within GitHub through the functionality GitHub provides. The Official App is governed by the store terms and end-user terms applicable to its distribution channel.
5. **Contributions.** Before accepting a contribution into the Covered Code, the Owner will obtain express agreement to the following grant from the contributor or an authorized rights holder. A contributor who agrees retains copyright and, to the extent they have authority to grant these rights, grants the Owner a worldwide, royalty-free, nonexclusive, irrevocable license for the term of copyright to copy, use, adapt, incorporate, communicate to the public, distribute and sublicense the contribution. This grant covers project development, publishing the source under the project license, offering the Official App with ads and in-app purchases, and granting necessary rights to stores and distributors. The contributor confirms their authority and identifies any third-party material and its applicable terms when submitting the contribution.
6. **Names, icons and third-party components.** This license grants no rights in the “PDFのアプリ” name, trademarks, logos or official icons. Uses separately authorized by the Owner or allowed by law are governed by that authorization or law. Third-party components are governed by their own licenses or rights terms. See `NOTICE` and the notices for each component. This license does not restrict rights already granted for third-party components.
7. **Warranty.** The Covered Code is provided as is. To the extent permitted by applicable law, the Owner gives no express or implied warranties. Rights that cannot be excluded by law are preserved.
8. **Termination.** If you violate these terms, your rights under this license end, and you must stop uses that depend on it. Rights under separate contribution grants, the GitHub Terms of Service, third-party licenses and applicable law remain governed by their respective terms.
9. **Governing law.** `[The laws of Japan, subject to confirmation]` govern this license, subject to applicable mandatory law.

## 5. オーナーの確認事項

- **権利主体・過去の許諾。** 正式な権利者名、ストア発行者との関係、既存コミット・テンプレート・生成物・素材の出典、過去の公開版で既に与えた許諾を確認する。既存寄稿の商用配布権と、日英どちらを正文とするかは **UNVERIFIED**。著作者人格権は日本法上譲渡できないため、CLA での限定的な不行使条項が必要か、特許許諾も必要かを採用時に判断する。 [著作権法第59条](https://laws.e-gov.go.jp/law/345AC0000000048)、[GitHub ToS D.6](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service#6-contributions-under-repository-license)
- **個人利用の境界。** 草案は自己所有端末と本人利用を採用した。借用端末、家族利用、教育機関での利用、クラウド CI、研究のためのコード抜粋やパッチ共有に例外を設けるかを決める。ローカルビルドに必要な公式アイコンを一般許諾の対象外にする場合は、差し替え可能な構成と代替アイコンを用意できるかも確認する。個人署名による iOS 実機ビルドは **UNVERIFIED**。
- **名称と執行。** 「PDFのアプリ」の登録状況、識別力、各地域での保護範囲は **UNVERIFIED**。権利の留保に加え、公式の発行者名・ストアリンク・配布経路を明示すると、利用者が正規版を見分けやすい。許諾済みのフォーク、法定例外、第三者 OSS の配布を含む事案では、申立て前に対象コードと権利の根拠を確認する。 [GitHub ToS F](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service#f-copyright-infringement-and-dmca-policy)、[App Review Guidelines §5.2](https://developer.apple.com/app-store/review/guidelines/#intellectual-property)
- **リリース時の検証。** Android・iOS の最終成果物ごとに、採用版、実際に同梱するコンポーネント、ライセンス原文、表示箇所を確定する。PDFium のアーカイブと第三者通知、広告・課金 SDK の条件、Apple・Google のアカウント上で適用される契約版が残る。 [LICENSE_POLICY.md](/C:/Users/yuki2/dev/pdf-no-app/docs/LICENSE_POLICY.md)、[Apple の契約一覧](https://developer.apple.com/support/terms/)、[Google Play DDA](https://play.google/developer-distribution-agreement.html)

**作業結果**　リポジトリ資料・マニフェスト・ロックファイルの読み取りと、公式原文の照合を実施した。ファイル変更はない。ビルド、テスト、`cargo deny`、配布物の展開検査、ストア審査は実施していない。