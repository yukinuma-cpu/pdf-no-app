# PDFium ライセンス照合結果（chromium/8125）

- 調査日: 2026-12-11
- 対象リリース: `bblanchon/pdfium-binaries` tag `chromium/8125`
- 比較対象（ローカル）: `third_party/pdfium-licenses/`（`README.md` を除く 18 ファイル、Windows 版 `pdfium-win-x64.tgz` 由来）
- 一時展開先: リポジトリ外 `../pdfium-check/`（`licenses/` のみ展開、バイナリ未実行）

## 1. アーカイブ別照合結果一覧

| アーカイブ名 | アーカイブ sha256 | `licenses/` ファイル数 | 追加（アーカイブのみ） | 欠落（ローカルのみ） | 内容差（sha256 不一致） |
| --- | --- | ---: | --- | --- | --- |
| `pdfium-android-arm.tgz` | `ac4ac5319ded88ba5d885747a6b2641e7f712c9797de0770465104abe4dbf7da` | 21 | `catapult.txt`, `cpu_features.txt`, `libunwind.txt` (3) | なし (0) | なし (0) |
| `pdfium-android-arm64.tgz` | `0495e57163429937caaee1bdd9b07924a7098dbd51d1b97645d124e349f097b4` | 21 | `catapult.txt`, `cpu_features.txt`, `libunwind.txt` (3) | なし (0) | なし (0) |
| `pdfium-android-x64.tgz` | `bd68707f29f2316c20f9d5c793b8731796a4a65408ac4d3c30bc606390354e41` | 21 | `catapult.txt`, `cpu_features.txt`, `libunwind.txt` (3) | なし (0) | なし (0) |
| `pdfium-android-x86.tgz` | `9d4f7edf5b46e1ab155d9da3e56520f2554900997c74e21951f524ea7928c622` | 21 | `catapult.txt`, `cpu_features.txt`, `libunwind.txt` (3) | なし (0) | なし (0) |
| `pdfium-ios-catalyst-arm64.tgz` | `b70a9ef4f5b9fb6df4fdb7873397dff5a616584e821bcbd9d3016907c290fc6b` | 18 | なし (0) | なし (0) | `pdfium.txt` (1) |
| `pdfium-ios-catalyst-x64.tgz` | `433727924713dd497c63fb7027cc894c0bdde1838448aca3cb5e88e9dd409d0e` | 18 | なし (0) | なし (0) | `pdfium.txt` (1) |
| `pdfium-ios-device-arm64.tgz` | `a9ab2295c65005d6fe8de7dba3d3fee7d7df61db3247cfb0f3f910077af54f1b` | 18 | なし (0) | なし (0) | `pdfium.txt` (1) |
| `pdfium-ios-simulator-arm64.tgz` | `b2b5f0c918f661b9fe8de7dba3d3fee7d7df61db3247cfb0f3f910077af54f1b` | 18 | なし (0) | なし (0) | `pdfium.txt` (1) |
| `pdfium-ios-simulator-x64.tgz` | `9ecdaf60af15bd51ace0c00ca829cec764307d3963a9c0764f9e803464ee217a` | 18 | なし (0) | なし (0) | `pdfium.txt` (1) |

※ 上記は非 V8 版（`pdfium-android-*.tgz` 4 種および `pdfium-ios-*.tgz` 5 種）を対象としている。

## 2. 差分の詳細

### 2.1 Android 版に追加されている 3 ファイル（4 アーキテクチャ共通）

共通の 18 ファイルは `third_party/pdfium-licenses/` と sha256 が完全一致した。Android 版には以下の 3 ファイルが追加で含まれている。

| ファイル名 | サイズ (bytes) | sha256 | ライセンス種別（冒頭確認） |
| --- | ---: | --- | --- |
| `catapult.txt` | 1,483 | `f0df289ba9d03d857ad1c2f5918861376b1510b71588ffc60eff5c7a7bfedb09` | BSD-3-Clause（Copyright 2015 The Chromium Authors） |
| `cpu_features.txt` | 12,876 | `af272c1b4dd08dd61d43e001d3134119d03ca7a2b057a64f7355fdf27fbea3dd` | Apache License 2.0 |
| `libunwind.txt` | 16,706 | `b5efebcaca80879234098e52d1725e6d9eb8fb96a19fce625d39184b705f7b6d` | Apache License v2.0 with LLVM Exceptions |

### 2.2 iOS 版の内容差 1 ファイル（5 ターゲット共通）

ファイル名一覧（18 ファイル）は `third_party/pdfium-licenses/` と一致し、うち 17 ファイルは sha256 も完全一致した。`pdfium.txt` のみ sha256 が異なる。

- ローカル `third_party/pdfium-licenses/pdfium.txt`: `961eacd9633fff6d051db7208b755e9210e30efac7adec3e6a6d52798f0ccf0e`（12,818 bytes）
- iOS 版 `licenses/pdfium.txt`: `1fe9dea718fbd75cf149adaf4d8a22a4335604d964ddb76d1b45383dec8668c9`（12,896 bytes）
- 差分内容: 先頭 30 行の BSD-3-Clause 部分に `// `（C++ コメント接頭辞）が付与されている点のみ異なり、実質的なライセンス条文（BSD-3-Clause および Apache-2.0）は同一。

## 3. 結論

- **完全一致ではない**（Android 版で 3 ファイルの不足、iOS 版で `pdfium.txt` のコメント接頭辞差あり）。
- **追加が必要なファイル（Android 同梱対応のため）**:
  - `catapult.txt`
  - `cpu_features.txt`
  - `libunwind.txt`
  （いずれも BSD-3-Clause / Apache-2.0 / Apache-2.0 with LLVM Exceptions であり、ライセンスポリシー上の問題はないが、Android バイナリ同梱時の表示漏れを防ぐため `third_party/pdfium-licenses/` への追加と `tool/gen_third_party_licenses.py` による再生成が必要）
- **iOS 版 `pdfium.txt` の扱い**:
  - 実質的な条文はローカルの `pdfium.txt` と同一であり、コメント接頭辞（`// `）の有無のみの違いであるため、追加ファイルは不要。
