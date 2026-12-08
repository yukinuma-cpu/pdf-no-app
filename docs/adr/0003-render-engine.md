# ADR-0003: PDF描画エンジンと PDFium の所有者

- 状態: **承認（暫定）** — モバイル実機計測（P01 実機版）と P04 の結果で再確認する
- 日付: 2026-12-09

## 文脈
描画は互換性・速度・メモリの中心。PDFium はスレッドセーフでなく、複数経路から操作すると危険（ARCHITECTURE §2）。

## 選択肢
- A: pdfrx（Dart）が PDFium を所有。Rust は PDFium を使わない処理（構造編集・保存・履歴・ジョブ）を担当
- B: Rust の pdfium-render が PDFium を所有し、Flutter へピクセルを渡す
- C: hayro（純 Rust）で描画

## 根拠
- P01（lab/p01-render/RESULT.md、Windows 代理測定）: 一般的なPDF（pdfrx/lopdf 同梱）で hayro と PDFium の SSIM≥0.98 一致率は 92%（基準 95% 未満）。JPX・DeviceN・シェーディングで大差。速度は同オーダー → **主描画は PDFium**、C 案は不採用（補助エンジンとして継続評価）。
- P03（GitHub Actions、2026-12-09）: pdfrx 3.5.0 + FRB 2.13.0 + Rust コアで Android debug APK（arm64 の libpdfium.so 6.6MB）と iOS シミュレータビルド（PDFium.framework 同梱）が成功。A 案は追加のネイティブ統合なしで両 OS をビルドできた。
- A 案はビューア・検索・選択・リンク・協調キャンセルが既にある。B 案はこれらを自前実装する必要がある。
- OSS 調査: pdfrx の公開 API では注釈作成・フォーム保存は未確認 → Rust（lopdf 等）側で書き込み、新 revision として pdfrx で開き直す設計で補う。

## 決定
- **A 案を採用**。PDFium を呼ぶのは pdfrx のワーカーのみ。Rust から PDFium を直接呼ばない（pdfium-render は lab 以外で依存しない）。
- 同一文書の共有は pdfrx の `PdfDocumentRefKey(documentKey, [revision])` で行う（ワークスペースの documentKey と一致させる）。
- 書き込み（ページ編集・注釈・フォーム・保存）は Rust コアの一経路（ADR-0004）。保存後は revision を進め、pdfrx 側を開き直す。

## 再検討の条件
- 注釈・フォームの編集体験で「書き込み→開き直し」の遅延が許容できない（P05/P06）
- pdfrx の保守停止、または iOS 動的 framework が審査・サイズ上問題になる
→ その場合 B 案（pdfium-render を Rust 所有）へ移行。移行コストを抑えるため描画呼び出しは `app/lib` の RenderService 抽象の背後に置く。
