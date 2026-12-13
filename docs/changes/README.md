# 共有ドキュメントの変更断片

ADR-0011 に従い、機能 PR から ARCHITECTURE、REAL_DEVICE_CHECKLIST、FEATURES、PROGRESS、OSS_RESEARCH への反映内容は、`docs/changes/<ブランチ名の最後の部分>.md` にまとめます。たとえば `feat/share-sheet` なら `docs/changes/share-sheet.md` です。

- `## ARCHITECTURE` に追記先の節名と追記する文を書く。
- `## REAL_DEVICE` に実機で確認する項目を書く。**RD 番号は書かない**。
- `## FEATURES` に機能 ID と変更後の状態を書く。
- `## OSS` に追加した依存、ライセンス、採用・許可の理由を書く。

該当しない見出しは省略できます。マージ後の docs 一括 PR で各文書に反映し、そのとき RD 番号を割り当てて断片を削除します。

## 例

```markdown
## ARCHITECTURE
「ファイルアクセス」に追記。閲覧中の PDF は OS の共有シートを使って渡す。

## REAL_DEVICE
- Android と iOS で共有シートから別のアプリに PDF を渡し、表示を確認する。
```
