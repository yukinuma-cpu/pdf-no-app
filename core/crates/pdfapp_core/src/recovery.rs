//! P10 journal for file-backed PDF saves.
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::storage::{replace, sync_dir, SaveError};

/// Use an explicit app support directory for retention across cache eviction.
pub fn default_workspace() -> PathBuf {
    std::env::temp_dir().join("pdf-no-app-editor-v1")
}

#[derive(Debug)]
pub struct PendingEdit {
    pub target: PathBuf,
    pub candidate: PathBuf,
}

fn lock(root: &Path) -> io::Result<File> {
    fs::create_dir_all(root)?;
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(root.join("journal.lock"))?;
    file.lock()?;
    Ok(file)
}

fn unique_dir(root: &Path, prefix: &str) -> io::Result<PathBuf> {
    fs::create_dir_all(root)?;
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(io::Error::other)?;
    for suffix in 0.. {
        let folder = root.join(format!(
            "{prefix}{}-{}-{suffix}",
            std::process::id(),
            now.as_nanos()
        ));
        match fs::create_dir(&folder) {
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            result => return result.map(|()| folder),
        }
    }
    Err(io::Error::other("journal directory ID exhausted"))
}

/// Read an independent snapshot of the source through the app's workspace.
pub fn read_working_copy(root: &Path, source: &Path) -> io::Result<Vec<u8>> {
    let _guard = lock(root)?;
    let folder = unique_dir(root, "open-")?;
    let copy = folder.join("working.pdf");
    let result = (|| {
        // SAF inputs may be read-only descriptors under /proc/self/fd.
        io::copy(&mut File::open(source)?, &mut File::create(&copy)?)?;
        fs::read(&copy)
    })();
    let cleanup = fs::remove_dir_all(folder);
    result.and_then(|bytes| cleanup.map(|()| bytes))
}

fn put(path: &Path, write: impl FnOnce(&mut File) -> io::Result<()>) -> io::Result<()> {
    let mut file = OpenOptions::new().write(true).create_new(true).open(path)?;
    write(&mut file)?;
    file.sync_all()
}

fn copy_synced(source: &Path, dest: &Path) -> io::Result<()> {
    let mut input = File::open(source)?;
    put(dest, |file| io::copy(&mut input, file).map(|_| ()))
}

fn exists(path: &Path) -> io::Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(_) => Ok(true),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error),
    }
}

fn remove(path: &Path) -> io::Result<()> {
    match fs::remove_file(path) {
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        result => result,
    }
}

fn mark(folder: &Path, name: &str) -> io::Result<()> {
    put(&folder.join(name), |_| Ok(()))?;
    sync_dir(folder)
}

struct Entry {
    folder: PathBuf,
    target: PathBuf,
}

impl Entry {
    fn sibling(&self, suffix: &str) -> PathBuf {
        let mut name = std::ffi::OsString::from(".pdfapp-");
        if let Some(id) = self.folder.file_name() {
            name.push(id);
        }
        name.push(suffix);
        self.target.with_file_name(name)
    }

    fn stage(&self) -> PathBuf {
        self.sibling(".stage")
    }

    fn retire(&self) -> io::Result<()> {
        let mut name = std::ffi::OsString::from("done-");
        if let Some(id) = self.folder.file_name() {
            name.push(id);
        }
        let garbage = self.folder.with_file_name(name);
        replace(&self.folder, &garbage)?;
        fs::remove_dir_all(garbage)
    }

    fn recover(&self) -> io::Result<Option<PendingEdit>> {
        let stage = self.stage();
        let candidate = self.folder.join("candidate.pdf");
        if exists(&self.folder.join("complete"))? || !exists(&self.folder.join("prepared"))? {
            remove(&stage)?;
            self.retire()?;
            return Ok(None);
        }

        if !exists(&self.folder.join("recovered"))? {
            // A consumed stage means rename may have succeeded. Compare the bytes
            // before rolling back so recovery never overwrites an unrelated update.
            if !exists(&stage)? && exists(&self.target)? && same_file(&self.target, &candidate)? {
                let backup = self.folder.join("previous.pdf");
                if exists(&backup)? {
                    let restore = self.sibling(".restore");
                    remove(&restore)?;
                    copy_synced(&backup, &restore)?;
                    replace(&restore, &self.target)?;
                } else {
                    remove(&self.target)?;
                    sync_dir(parent(&self.target)?)?;
                }
            }
            mark(&self.folder, "recovered")?;
        }
        remove(&stage)?;
        Ok(Some(PendingEdit {
            target: self.target.clone(),
            candidate,
        }))
    }
}

fn same_file(left: &Path, right: &Path) -> io::Result<bool> {
    let mut left = BufReader::new(File::open(left)?);
    let mut right = BufReader::new(File::open(right)?);
    loop {
        let a = left.fill_buf()?;
        let b = right.fill_buf()?;
        let count = a.len().min(b.len());
        if count == 0 {
            return Ok(a.is_empty() && b.is_empty());
        }
        if a[..count] != b[..count] {
            return Ok(false);
        }
        left.consume(count);
        right.consume(count);
    }
}

fn parent(path: &Path) -> io::Result<&Path> {
    path.parent()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "missing parent directory"))
}

fn absolute_target(path: &Path) -> io::Result<PathBuf> {
    let name = path
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "missing target file name"))?;
    let directory = parent(path)?;
    let directory = if directory.as_os_str().is_empty() {
        Path::new(".")
    } else {
        directory
    };
    Ok(directory.canonicalize()?.join(name))
}

fn scan(root: &Path, target_filter: Option<&Path>) -> io::Result<Vec<PendingEdit>> {
    let mut pending = Vec::new();
    if !exists(root)? {
        return Ok(pending);
    }
    for item in fs::read_dir(root)? {
        let item = item?;
        if !item.file_type()?.is_dir() {
            continue;
        }
        let name = item.file_name();
        let name = name.to_string_lossy();
        let folder = item.path();
        if name.starts_with("done-") || name.starts_with("open-") {
            fs::remove_dir_all(folder)?;
        } else if name.starts_with("save-") {
            let path = folder.join("target");
            if !exists(&path)? {
                // No stage can have been opened before publishing the target.
                fs::remove_dir_all(folder)?;
                continue;
            }
            let target = PathBuf::from(fs::read_to_string(path)?);
            if target_filter.is_none_or(|filter| filter == target) {
                pending.extend(Entry { folder, target }.recover()?);
            }
        }
    }
    Ok(pending)
}

/// Scan the app-owned journal at startup. Restore incomplete replacements and
/// return the validated candidates as unsaved edits. Repeated calls are safe.
pub fn recover_pending(root: &Path) -> io::Result<Vec<PendingEdit>> {
    let _guard = lock(root)?;
    scan(root, None)
}

/// Remove a recovered candidate after the user has saved or discarded it.
pub fn discard_pending(root: &Path, candidate: &Path) -> io::Result<()> {
    let _guard = lock(root)?;
    let entry = scan(root, None)?
        .into_iter()
        .find(|entry| entry.candidate == candidate)
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "pending edit not found"))?;
    Entry {
        folder: parent(&entry.candidate)?.to_path_buf(),
        target: entry.target,
    }
    .retire()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Checkpoint {
    WritePartial,
    BeforeSync,
    AfterSync,
    BeforePrepare,
    BeforeBackup,
    AfterBackup,
    AfterPrepare,
    BeforeReplace,
    AfterRename,
    AfterReplace,
    BeforeComplete,
    AfterComplete,
}

/// Stage, sync and verify before recording the rollback data and replacing the
/// destination. The completion marker commits the replacement.
pub fn save(
    root: &Path,
    target: &Path,
    write: impl FnOnce(&mut File) -> io::Result<()>,
    verify: impl FnOnce(&Path) -> Result<(), String>,
) -> Result<(), SaveError> {
    save_impl(root, target, write, verify, |_| Ok(()))
}

fn save_impl(
    root: &Path,
    target: &Path,
    write: impl FnOnce(&mut File) -> io::Result<()>,
    verify: impl FnOnce(&Path) -> Result<(), String>,
    checkpoint: impl Fn(Checkpoint) -> io::Result<()>,
) -> Result<(), SaveError> {
    let _guard = lock(root)?;
    let target = absolute_target(target)?;
    let target_string = target
        .to_str()
        .ok_or_else(|| SaveError::InvalidPath(target.clone()))?
        .to_owned();
    scan(root, Some(&target))?;
    let folder = unique_dir(root, "save-")?;
    let entry = Entry { folder, target };
    let metadata = entry.folder.join("target.tmp");
    put(&metadata, |file| file.write_all(target_string.as_bytes()))?;
    replace(&metadata, &entry.folder.join("target"))?;
    sync_dir(root)?;

    let stage = entry.stage();
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&stage)?;
    // Inject a short, invalid write and leave the journal exactly as a stopped
    // process would. Production serialization writes directly to the file.
    #[cfg(test)]
    if let Err(error) = checkpoint(Checkpoint::WritePartial) {
        file.write_all(b"%PDF-")?;
        return Err(error.into());
    }
    #[cfg(not(test))]
    checkpoint(Checkpoint::WritePartial)?;
    write(&mut file)?;
    file.flush()?;
    checkpoint(Checkpoint::BeforeSync)?;
    file.sync_all()?;
    drop(file);
    checkpoint(Checkpoint::AfterSync)?;
    if let Err(message) = verify(&stage) {
        remove(&stage)?;
        entry.retire()?;
        return Err(SaveError::Verify(message));
    }

    checkpoint(Checkpoint::BeforePrepare)?;
    copy_synced(&stage, &entry.folder.join("candidate.pdf"))?;
    match fs::symlink_metadata(&entry.target) {
        Ok(metadata) if metadata.is_file() => {
            checkpoint(Checkpoint::BeforeBackup)?;
            copy_synced(&entry.target, &entry.folder.join("previous.pdf"))?;
            checkpoint(Checkpoint::AfterBackup)?;
        }
        Ok(_) => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "save target is not a regular file",
            )
            .into())
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    // Persist the stage's directory entry before publishing the prepared state.
    sync_dir(parent(&entry.target)?)?;
    mark(&entry.folder, "prepared")?;
    checkpoint(Checkpoint::AfterPrepare)?;
    checkpoint(Checkpoint::BeforeReplace)?;
    fs::rename(&stage, &entry.target)?;
    checkpoint(Checkpoint::AfterRename)?;
    sync_dir(parent(&entry.target)?)?;
    checkpoint(Checkpoint::AfterReplace)?;
    checkpoint(Checkpoint::BeforeComplete)?;
    mark(&entry.folder, "complete")?;
    checkpoint(Checkpoint::AfterComplete)?;
    // A committed save remains successful even if cleanup must be retried.
    let _ = entry.retire();
    Ok(())
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    fn sample_pdf(marker: u32) -> Vec<u8> {
        let mut pdf = format!("%PDF-1.4\n% {marker}\n");
        let mut offsets = Vec::new();
        for (index, object) in [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << >> >>",
        ]
        .iter()
        .enumerate()
        {
            offsets.push(pdf.len());
            pdf.push_str(&format!("{} 0 obj\n{object}\nendobj\n", index + 1));
        }
        let xref = pdf.len();
        pdf.push_str("xref\n0 4\n0000000000 65535 f \n");
        for offset in offsets {
            pdf.push_str(&format!("{offset:010} 00000 n \n"));
        }
        pdf.push_str(&format!(
            "trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n"
        ));
        pdf.into_bytes()
    }

    #[test]
    fn p10_recovers_1000_random_save_interruptions() {
        let checkpoints = [
            Checkpoint::WritePartial,
            Checkpoint::BeforeSync,
            Checkpoint::AfterSync,
            Checkpoint::BeforePrepare,
            Checkpoint::AfterPrepare,
            Checkpoint::BeforeReplace,
            Checkpoint::AfterRename,
            Checkpoint::AfterReplace,
            Checkpoint::BeforeComplete,
            Checkpoint::AfterComplete,
        ];
        let directory = tempfile::tempdir().unwrap();
        let workspace = directory.path().join("workspace");
        let target = directory.path().join("document.pdf");
        let original = sample_pdf(0);
        let mut random = 0x9e37_79b9_u32;
        let mut coverage = checkpoints.map(|_| [0; 3]);
        for iteration in 1..=1000 {
            // Reproducible xorshift draws across stages and initial disk states.
            random ^= random << 13;
            random ^= random >> 17;
            random ^= random << 5;
            let stage_index = random as usize % checkpoints.len();
            let prior = (random >> 16) as usize % 3;
            coverage[stage_index][prior] += 1;
            let fault = checkpoints[stage_index];
            let candidate = sample_pdf(iteration);
            let previous = sample_pdf(iteration + 1000);
            remove(&target).unwrap();
            let committed = match prior {
                0 => None,
                1 => {
                    fs::write(&target, &original).unwrap();
                    Some(&original)
                }
                _ => {
                    save(&workspace, &target, |f| f.write_all(&previous), |_| Ok(())).unwrap();
                    Some(&previous)
                }
            };
            let result = save_impl(
                &workspace,
                &target,
                |file| file.write_all(&candidate),
                |path| {
                    assert_eq!(fs::read(path).unwrap(), candidate);
                    Ok(())
                },
                |point| {
                    if point == fault {
                        Err(io::Error::other("simulated stop"))
                    } else {
                        Ok(())
                    }
                },
            );
            assert!(result.is_err(), "{iteration}: {fault:?}");
            // Even before recovery, a present destination must be a whole version.
            if target.exists() {
                let bytes = fs::read(&target).unwrap();
                assert!(
                    bytes == candidate || committed == Some(&bytes),
                    "{iteration}: {fault:?}"
                );
            } else {
                assert!(committed.is_none(), "{iteration}: {fault:?}");
            }
            let expected = if fault == Checkpoint::AfterComplete {
                Some(&candidate)
            } else {
                committed
            };
            for _ in 0..2 {
                let pending = recover_pending(&workspace).unwrap();
                assert_eq!(
                    fs::read(&target).ok().as_ref(),
                    expected,
                    "{iteration}: {fault:?}"
                );
                let recoverable = matches!(
                    fault,
                    Checkpoint::AfterPrepare
                        | Checkpoint::BeforeReplace
                        | Checkpoint::AfterRename
                        | Checkpoint::AfterReplace
                        | Checkpoint::BeforeComplete
                );
                assert_eq!(
                    pending.len(),
                    usize::from(recoverable),
                    "{iteration}: {fault:?}"
                );
                if let [edit] = pending.as_slice() {
                    assert_eq!(edit.target, absolute_target(&target).unwrap());
                    assert_eq!(fs::read(&edit.candidate).unwrap(), candidate);
                }
            }
            for edit in recover_pending(&workspace).unwrap() {
                discard_pending(&workspace, &edit.candidate).unwrap();
            }
            assert_eq!(fs::read_dir(&workspace).unwrap().count(), 1); // journal.lock
        }
        assert!(coverage.iter().flatten().all(|count| *count > 0));
    }

    #[test]
    fn backup_boundaries_keep_the_original_before_prepared() {
        for fault in [Checkpoint::BeforeBackup, Checkpoint::AfterBackup] {
            let directory = tempfile::tempdir().unwrap();
            let workspace = directory.path().join("workspace");
            let target = directory.path().join("document.pdf");
            let original = sample_pdf(0);
            let candidate = sample_pdf(1);
            fs::write(&target, &original).unwrap();
            let result = save_impl(
                &workspace,
                &target,
                |file| file.write_all(&candidate),
                |_| Ok(()),
                |point| {
                    if point == fault {
                        return Err(io::Error::other("simulated backup interruption"));
                    }
                    Ok(())
                },
            );
            assert!(result.is_err());
            let folder = fs::read_dir(&workspace)
                .unwrap()
                .map(|item| item.unwrap().path())
                .find(|path| path.is_dir())
                .unwrap();
            assert_eq!(fs::read(folder.join("candidate.pdf")).unwrap(), candidate);
            assert!(!folder.join("prepared").exists());
            let backup = folder.join("previous.pdf");
            if fault == Checkpoint::AfterBackup {
                assert_eq!(fs::read(backup).unwrap(), original);
            } else {
                assert!(!backup.exists());
            }
            for _ in 0..2 {
                assert_eq!(fs::read(&target).unwrap(), original);
                assert!(recover_pending(&workspace).unwrap().is_empty());
            }
        }
    }

    #[test]
    fn interrupted_restore_copy_retries_from_the_complete_backup() {
        let directory = tempfile::tempdir().unwrap();
        let workspace = directory.path().join("workspace");
        let target = directory.path().join("document.pdf");
        let original = sample_pdf(0);
        let candidate = sample_pdf(1);
        fs::write(&target, &original).unwrap();
        let result = save_impl(
            &workspace,
            &target,
            |file| file.write_all(&candidate),
            |_| Ok(()),
            |point| {
                if point == Checkpoint::AfterReplace {
                    return Err(io::Error::other("simulated replacement interruption"));
                }
                Ok(())
            },
        );
        assert!(result.is_err());
        assert_eq!(fs::read(&target).unwrap(), candidate);
        let folder = fs::read_dir(&workspace)
            .unwrap()
            .map(|item| item.unwrap().path())
            .find(|path| path.is_dir())
            .unwrap();
        let entry = Entry {
            folder,
            target: absolute_target(&target).unwrap(),
        };
        let backup = entry.folder.join("previous.pdf");
        let restore = entry.sibling(".restore");
        // Leave the exact on-disk state of a stopped copy, before rename.
        fs::write(&restore, &original[..original.len() / 2]).unwrap();
        assert_eq!(fs::read(&backup).unwrap(), original);
        for _ in 0..2 {
            let pending = recover_pending(&workspace).unwrap();
            assert_eq!(pending.len(), 1);
            assert_eq!(fs::read(&pending[0].candidate).unwrap(), candidate);
            assert_eq!(fs::read(&target).unwrap(), original);
            assert!(!restore.exists());
        }
    }

    #[test]
    fn recovery_preserves_a_later_external_update() {
        let directory = tempfile::tempdir().unwrap();
        let workspace = directory.path().join("workspace");
        let target = directory.path().join("document.pdf");
        fs::write(&target, b"previous").unwrap();
        assert!(save_impl(
            &workspace,
            &target,
            |f| f.write_all(b"candidate"),
            |_| Ok(()),
            |point| if point == Checkpoint::AfterReplace {
                Err(io::Error::other("stop"))
            } else {
                Ok(())
            }
        )
        .is_err());
        fs::write(&target, b"external").unwrap();
        assert_eq!(recover_pending(&workspace).unwrap().len(), 1);
        assert_eq!(fs::read(target).unwrap(), b"external");
    }
}
