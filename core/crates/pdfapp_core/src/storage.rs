//! 安全な保存（原本保護・アトミック置換・クラッシュ復元）。
//!
//! 保存シーケンス（docs/ARCHITECTURE.md §5）:
//! 1. 対象と同じディレクトリに一時ファイル `<name>.pdfapp-tmp` を作成して書き込む
//! 2. fsync
//! 3. 検証コールバック（再パース等）で一時ファイルを検証
//! 4. 原本を `<name>.pdfapp-bak` へ退避（rename）
//! 5. 一時ファイルを原本名へ rename
//! 6. 退避ファイルを削除
//!
//! どの段階でプロセスが落ちても、[`recover`] を呼べば「原本」か「検証済みの新版」の
//! どちらか一方が必ず `<name>` に存在する状態へ戻る。

use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};

/// 保存処理のエラー。
#[derive(Debug, thiserror::Error)]
pub enum SaveError {
    #[error("save journal: {0}")]
    Journal(#[from] io::Error),
    #[error("I/O error at stage {stage:?}: {source}")]
    Io {
        stage: SaveStage,
        #[source]
        source: io::Error,
    },
    #[error("verification failed: {0}")]
    Verify(String),
    #[error("target path has no file name: {0}")]
    InvalidPath(PathBuf),
    #[error("simulated crash at stage {0:?}")]
    SimulatedCrash(SaveStage),
}

/// 保存の段階。故障注入テストで「この段階の直前で落ちる」を指定するために使う。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SaveStage {
    WriteTemp,
    SyncTemp,
    Verify,
    BackupOriginal,
    ReplaceOriginal,
    RemoveBackup,
}

impl SaveStage {
    pub const ALL: [SaveStage; 6] = [
        SaveStage::WriteTemp,
        SaveStage::SyncTemp,
        SaveStage::Verify,
        SaveStage::BackupOriginal,
        SaveStage::ReplaceOriginal,
        SaveStage::RemoveBackup,
    ];
}

/// 一時ファイル・退避ファイルのパス。
#[derive(Debug, Clone)]
pub struct SavePaths {
    pub target: PathBuf,
    pub temp: PathBuf,
    pub backup: PathBuf,
}

impl SavePaths {
    pub fn for_target(target: &Path) -> Result<Self, SaveError> {
        let name = target
            .file_name()
            .ok_or_else(|| SaveError::InvalidPath(target.to_path_buf()))?;
        let mut temp_name = name.to_os_string();
        temp_name.push(".pdfapp-tmp");
        let mut bak_name = name.to_os_string();
        bak_name.push(".pdfapp-bak");
        Ok(Self {
            target: target.to_path_buf(),
            temp: target.with_file_name(temp_name),
            backup: target.with_file_name(bak_name),
        })
    }
}

/// 故障注入用フック。本番では [`NoFault`] を使う。
pub trait FaultInjector {
    /// `stage` を実行する直前に呼ばれる。`true` を返すとそこで「クラッシュ」する。
    fn crash_before(&mut self, stage: SaveStage) -> bool;
}

/// 故障を注入しない。
pub struct NoFault;
impl FaultInjector for NoFault {
    fn crash_before(&mut self, _stage: SaveStage) -> bool {
        false
    }
}

/// 指定段階の直前で一度だけクラッシュさせる。
pub struct CrashAt(pub SaveStage);
impl FaultInjector for CrashAt {
    fn crash_before(&mut self, stage: SaveStage) -> bool {
        stage == self.0
    }
}

fn io_err(stage: SaveStage) -> impl FnOnce(io::Error) -> SaveError {
    move |source| SaveError::Io { stage, source }
}

fn check(f: &mut dyn FaultInjector, stage: SaveStage) -> Result<(), SaveError> {
    if f.crash_before(stage) {
        Err(SaveError::SimulatedCrash(stage))
    } else {
        Ok(())
    }
}

/// ディレクトリエントリの永続化（rename の永続化）。Windows では不要かつ不可のため何もしない。
pub(crate) fn sync_dir(dir: &Path) -> io::Result<()> {
    #[cfg(unix)]
    {
        File::open(dir)?.sync_all()?;
    }
    #[cfg(not(unix))]
    {
        let _ = dir;
    }
    Ok(())
}

/// Replace a file with a sibling on the same filesystem.
pub(crate) fn replace(temp: &Path, target: &Path) -> io::Result<()> {
    fs::rename(temp, target)?;
    sync_dir(
        target
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new(".")),
    )
}

/// 原本を保護しつつ `target` に新しい内容を保存する。
///
/// - `write`: 一時ファイルへ内容を書き込む
/// - `verify`: 書き込み済み一時ファイルを検証する（PDF の再パース等）。失敗すると原本は変更されない
pub fn atomic_save<W, V>(target: &Path, write: W, verify: V) -> Result<(), SaveError>
where
    W: FnOnce(&mut File) -> io::Result<()>,
    V: FnOnce(&Path) -> Result<(), String>,
{
    atomic_save_with(target, write, verify, &mut NoFault)
}

/// [`atomic_save`] の故障注入付き版（テスト用）。
pub fn atomic_save_with<W, V>(
    target: &Path,
    write: W,
    verify: V,
    fault: &mut dyn FaultInjector,
) -> Result<(), SaveError>
where
    W: FnOnce(&mut File) -> io::Result<()>,
    V: FnOnce(&Path) -> Result<(), String>,
{
    let paths = SavePaths::for_target(target)?;
    let dir = target
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));

    // 前回の中断の残骸を片付けてから始める
    recover(target)?;

    check(fault, SaveStage::WriteTemp)?;
    let mut tmp = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .open(&paths.temp)
        .map_err(io_err(SaveStage::WriteTemp))?;
    write(&mut tmp).map_err(io_err(SaveStage::WriteTemp))?;
    tmp.flush().map_err(io_err(SaveStage::WriteTemp))?;

    check(fault, SaveStage::SyncTemp)?;
    tmp.sync_all().map_err(io_err(SaveStage::SyncTemp))?;
    drop(tmp);

    check(fault, SaveStage::Verify)?;
    if let Err(msg) = verify(&paths.temp) {
        let _ = fs::remove_file(&paths.temp);
        return Err(SaveError::Verify(msg));
    }

    let had_original = paths.target.exists();
    if had_original {
        check(fault, SaveStage::BackupOriginal)?;
        fs::rename(&paths.target, &paths.backup).map_err(io_err(SaveStage::BackupOriginal))?;
        sync_dir(dir).map_err(io_err(SaveStage::BackupOriginal))?;
    }

    check(fault, SaveStage::ReplaceOriginal)?;
    replace(&paths.temp, &paths.target).map_err(io_err(SaveStage::ReplaceOriginal))?;

    if had_original {
        check(fault, SaveStage::RemoveBackup)?;
        fs::remove_file(&paths.backup).map_err(io_err(SaveStage::RemoveBackup))?;
    }
    Ok(())
}

/// 復元の結果。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Recovery {
    /// 残骸なし
    Clean,
    /// 未検証または未完了の一時ファイルを破棄した（原本はそのまま）
    DiscardedTemp,
    /// 原本が退避されたまま中断していたので、退避ファイルを原本へ戻した
    RestoredBackup,
    /// 新版への置換は完了していたので、残った退避ファイルを削除した
    RemovedStaleBackup,
}

/// 中断した保存の残骸を検出して整合状態へ戻す。起動時・保存前に呼ぶ。
///
/// 判断規則:
/// - target あり + backup あり → 置換完了後に中断。backup を削除
/// - target なし + backup あり → 退避後・置換前に中断。backup を target へ戻す
/// - temp あり → 検証済みかどうか判別できないため破棄（原本優先）
pub fn recover(target: &Path) -> Result<Recovery, SaveError> {
    let p = SavePaths::for_target(target)?;
    let mut result = Recovery::Clean;
    if p.backup.exists() {
        if p.target.exists() {
            fs::remove_file(&p.backup).map_err(io_err(SaveStage::RemoveBackup))?;
            result = Recovery::RemovedStaleBackup;
        } else {
            fs::rename(&p.backup, &p.target).map_err(io_err(SaveStage::BackupOriginal))?;
            result = Recovery::RestoredBackup;
        }
    }
    if p.temp.exists() {
        fs::remove_file(&p.temp).map_err(io_err(SaveStage::WriteTemp))?;
        if result == Recovery::Clean {
            result = Recovery::DiscardedTemp;
        }
    }
    Ok(result)
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    fn read(p: &Path) -> Vec<u8> {
        fs::read(p).unwrap()
    }

    #[test]
    fn saves_new_file() {
        let d = tempfile::tempdir().unwrap();
        let t = d.path().join("a.pdf");
        atomic_save(&t, |f| f.write_all(b"new"), |_| Ok(())).unwrap();
        assert_eq!(read(&t), b"new");
        assert_eq!(recover(&t).unwrap(), Recovery::Clean);
    }

    #[test]
    fn replaces_existing_file() {
        let d = tempfile::tempdir().unwrap();
        let t = d.path().join("a.pdf");
        fs::write(&t, b"old").unwrap();
        atomic_save(&t, |f| f.write_all(b"new"), |_| Ok(())).unwrap();
        assert_eq!(read(&t), b"new");
        let p = SavePaths::for_target(&t).unwrap();
        assert!(!p.temp.exists() && !p.backup.exists());
    }

    #[test]
    fn verify_failure_keeps_original() {
        let d = tempfile::tempdir().unwrap();
        let t = d.path().join("a.pdf");
        fs::write(&t, b"old").unwrap();
        let r = atomic_save(&t, |f| f.write_all(b"broken"), |_| Err("bad".into()));
        assert!(matches!(r, Err(SaveError::Verify(_))));
        assert_eq!(read(&t), b"old");
        assert!(!SavePaths::for_target(&t).unwrap().temp.exists());
    }

    #[test]
    fn write_error_keeps_original() {
        let d = tempfile::tempdir().unwrap();
        let t = d.path().join("a.pdf");
        fs::write(&t, b"old").unwrap();
        let r = atomic_save(
            &t,
            |file| {
                file.write_all(b"partial")?;
                Err(io::Error::other("disk full"))
            },
            |_| panic!("incomplete output must not reach verification"),
        );
        assert!(r.is_err());
        let paths = SavePaths::for_target(&t).unwrap();
        assert_eq!(read(&paths.temp), b"partial");
        assert_eq!(read(&t), b"old");
        recover(&t).unwrap();
        assert_eq!(read(&t), b"old");
    }

    /// 故障注入: 全段階で「直前クラッシュ → recover」を行い、
    /// 原本か検証済み新版のどちらかが必ず残ることを確認する（P10）。
    #[test]
    fn crash_at_every_stage_is_recoverable() {
        for stage in SaveStage::ALL {
            for existed in [true, false] {
                let d = tempfile::tempdir().unwrap();
                let t = d.path().join("doc.pdf");
                if existed {
                    fs::write(&t, b"old").unwrap();
                }
                let r =
                    atomic_save_with(&t, |f| f.write_all(b"new"), |_| Ok(()), &mut CrashAt(stage));
                let crashed = matches!(r, Err(SaveError::SimulatedCrash(_)));
                let p = SavePaths::for_target(&t).unwrap();
                if existed && crashed {
                    assert!(
                        fs::read(&t).is_ok_and(|bytes| bytes == b"old")
                            || fs::read(&p.backup).is_ok_and(|bytes| bytes == b"old"),
                        "{stage:?}: original bytes lost before recovery"
                    );
                }
                recover(&t).unwrap();
                assert!(!p.temp.exists(), "{stage:?}: temp left");
                assert!(!p.backup.exists(), "{stage:?}: backup left");
                if !existed && !crashed {
                    assert_eq!(read(&t), b"new");
                    continue;
                }
                if !existed {
                    // 新規保存の途中で落ちた: ファイルは無いか新版
                    if t.exists() {
                        assert_eq!(read(&t), b"new", "{stage:?}");
                    }
                    continue;
                }
                let content = read(&t);
                assert!(
                    content == b"old" || content == b"new",
                    "{stage:?}: unexpected {content:?}"
                );
                // 置換前の段階なら原本のまま
                if matches!(
                    stage,
                    SaveStage::WriteTemp
                        | SaveStage::SyncTemp
                        | SaveStage::Verify
                        | SaveStage::BackupOriginal
                        | SaveStage::ReplaceOriginal
                ) {
                    assert_eq!(content, b"old", "{stage:?}");
                } else {
                    assert_eq!(content, b"new", "{stage:?}");
                }
            }
        }
    }

    #[test]
    fn recover_restores_backup_when_target_missing() {
        let d = tempfile::tempdir().unwrap();
        let t = d.path().join("x.pdf");
        let p = SavePaths::for_target(&t).unwrap();
        fs::write(&p.backup, b"orig").unwrap();
        fs::write(&p.temp, b"half").unwrap();
        assert_eq!(recover(&t).unwrap(), Recovery::RestoredBackup);
        assert_eq!(read(&t), b"orig");
        assert!(!p.temp.exists());
    }
}
