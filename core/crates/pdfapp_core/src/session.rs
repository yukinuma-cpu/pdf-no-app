//! DocumentSession の共有管理（docs/ARCHITECTURE.md §3）。
//!
//! - 同一PDF（正規化済み [`DocumentKey`]）は複数のタブ・分割・フローティングで 1 つの
//!   [`DocumentSession`] を共有する。
//! - ビューごとの状態（ページ・倍率・スクロール）はセッションに持たせない（UI 側）。
//! - 編集は `revision` を進め、各ビューは revision の変化で再描画する。
//! - 書き込みは [`WriteGuard`] を持つ 1 経路だけが行える（同時書き込み防止）。
//!
//! エンジン（PDFium 等）のハンドルは型パラメータ `E` で持ち、このモジュールは
//! 特定エンジンに依存しない。

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, Weak};

/// 文書の識別子。プラットフォーム層で正規化したもの（Android は content URI、
/// iOS は bookmark 由来の識別子、デスクトップは正規化パス）を渡す。
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct DocumentKey(pub String);

/// セッション ID（Dart 側との受け渡し用）。
pub type SessionId = u64;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum SessionError {
    #[error("document is already being written by another operation")]
    WriteBusy,
    #[error("session lock poisoned")]
    Poisoned,
}

/// 共有される文書セッション。
pub struct DocumentSession<E> {
    id: SessionId,
    key: DocumentKey,
    revision: AtomicU64,
    writing: AtomicBool,
    engine: Mutex<E>,
}

impl<E> DocumentSession<E> {
    pub fn id(&self) -> SessionId {
        self.id
    }
    pub fn key(&self) -> &DocumentKey {
        &self.key
    }
    /// 現在の変更世代。タイルキャッシュのキーに含める。
    pub fn revision(&self) -> u64 {
        self.revision.load(Ordering::Acquire)
    }

    /// エンジンへの読み取り/描画アクセス（同時に 1 つ。PDFium はスレッドセーフでないため）。
    pub fn with_engine<R>(&self, f: impl FnOnce(&mut E) -> R) -> Result<R, SessionError> {
        let mut g = self.engine.lock().map_err(|_| SessionError::Poisoned)?;
        Ok(f(&mut g))
    }

    /// 書き込み権を取得する。既に他の操作が書き込み中なら [`SessionError::WriteBusy`]。
    pub fn begin_write(self: &Arc<Self>) -> Result<WriteGuard<E>, SessionError> {
        if self
            .writing
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
        {
            return Err(SessionError::WriteBusy);
        }
        Ok(WriteGuard {
            session: Arc::clone(self),
            committed: false,
        })
    }
}

/// 書き込み権。`commit` で revision を進める。drop で書き込み権を返す。
pub struct WriteGuard<E> {
    session: Arc<DocumentSession<E>>,
    committed: bool,
}

impl<E> WriteGuard<E> {
    pub fn with_engine<R>(&self, f: impl FnOnce(&mut E) -> R) -> Result<R, SessionError> {
        self.session.with_engine(f)
    }
    /// 変更を確定し、新しい revision を返す。
    pub fn commit(mut self) -> u64 {
        self.committed = true;
        self.session.revision.fetch_add(1, Ordering::AcqRel) + 1
    }
}

impl<E> Drop for WriteGuard<E> {
    fn drop(&mut self) {
        let _ = self.committed;
        self.session.writing.store(false, Ordering::Release);
    }
}

/// セッションのレジストリ。ビューは [`SessionRegistry::open`] で得た `Arc` を保持し、
/// 全ビューが手放すとセッション（とエンジンハンドル）が解放される。
pub struct SessionRegistry<E> {
    inner: Mutex<RegistryInner<E>>,
}

struct RegistryInner<E> {
    next_id: SessionId,
    by_key: HashMap<DocumentKey, Weak<DocumentSession<E>>>,
}

impl<E> Default for SessionRegistry<E> {
    fn default() -> Self {
        Self {
            inner: Mutex::new(RegistryInner {
                next_id: 1,
                by_key: HashMap::new(),
            }),
        }
    }
}

impl<E> SessionRegistry<E> {
    pub fn new() -> Self {
        Self::default()
    }

    /// 既存セッションがあれば共有し、無ければ `open_engine` でエンジンを開いて作る。
    pub fn open<F, Err>(
        &self,
        key: DocumentKey,
        open_engine: F,
    ) -> Result<Arc<DocumentSession<E>>, OpenError<Err>>
    where
        F: FnOnce(&DocumentKey) -> Result<E, Err>,
    {
        let mut inner = self.inner.lock().map_err(|_| OpenError::Poisoned)?;
        if let Some(existing) = inner.by_key.get(&key).and_then(Weak::upgrade) {
            return Ok(existing);
        }
        let engine = open_engine(&key).map_err(OpenError::Engine)?;
        let id = inner.next_id;
        inner.next_id += 1;
        let s = Arc::new(DocumentSession {
            id,
            key: key.clone(),
            revision: AtomicU64::new(0),
            writing: AtomicBool::new(false),
            engine: Mutex::new(engine),
        });
        inner.by_key.insert(key, Arc::downgrade(&s));
        Ok(s)
    }

    /// 生存中のセッション数（解放済みエントリは掃除する）。
    pub fn live_count(&self) -> usize {
        match self.inner.lock() {
            Ok(mut inner) => {
                inner.by_key.retain(|_, w| w.strong_count() > 0);
                inner.by_key.len()
            }
            Err(_) => 0,
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum OpenError<E> {
    #[error("engine failed to open document: {0:?}")]
    Engine(E),
    #[error("registry lock poisoned")]
    Poisoned,
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    fn key(s: &str) -> DocumentKey {
        DocumentKey(s.to_string())
    }

    #[test]
    fn same_document_shares_session() {
        let reg: SessionRegistry<u32> = SessionRegistry::new();
        let mut opens = 0;
        let a = reg
            .open(key("a"), |_| -> Result<u32, ()> {
                opens += 1;
                Ok(7)
            })
            .unwrap();
        let b = reg
            .open(key("a"), |_| -> Result<u32, ()> {
                opens += 1;
                Ok(8)
            })
            .unwrap();
        assert_eq!(opens, 1);
        assert_eq!(a.id(), b.id());
        assert_eq!(b.with_engine(|e| *e).unwrap(), 7);
    }

    #[test]
    fn session_released_when_all_views_close() {
        let reg: SessionRegistry<u32> = SessionRegistry::new();
        let a = reg
            .open(key("a"), |_| -> Result<u32, ()> { Ok(1) })
            .unwrap();
        let b = reg
            .open(key("b"), |_| -> Result<u32, ()> { Ok(2) })
            .unwrap();
        assert_eq!(reg.live_count(), 2);
        drop(a);
        assert_eq!(reg.live_count(), 1);
        drop(b);
        assert_eq!(reg.live_count(), 0);
        // 再オープンは新しいセッション
        let c = reg
            .open(key("a"), |_| -> Result<u32, ()> { Ok(3) })
            .unwrap();
        assert_eq!(c.with_engine(|e| *e).unwrap(), 3);
    }

    #[test]
    fn single_writer_and_revision() {
        let reg: SessionRegistry<Vec<u8>> = SessionRegistry::new();
        let s = reg
            .open(key("a"), |_| -> Result<_, ()> { Ok(vec![]) })
            .unwrap();
        let view2 = reg
            .open(key("a"), |_| -> Result<_, ()> { Ok(vec![]) })
            .unwrap();
        let w = s.begin_write().unwrap();
        assert_eq!(view2.begin_write().err(), Some(SessionError::WriteBusy));
        w.with_engine(|e| e.push(1)).unwrap();
        assert_eq!(w.commit(), 1);
        // 別ビューから revision と変更が見える
        assert_eq!(view2.revision(), 1);
        assert_eq!(view2.with_engine(|e| e.len()).unwrap(), 1);
        // 書き込み権は解放済み
        let w2 = view2.begin_write().unwrap();
        drop(w2); // commit せずに破棄 → revision は進まない
        assert_eq!(s.revision(), 1);
    }

    #[test]
    fn engine_open_error_is_propagated() {
        let reg: SessionRegistry<u32> = SessionRegistry::new();
        let r = reg.open(key("bad"), |_| Err("corrupt"));
        assert!(matches!(r, Err(OpenError::Engine("corrupt"))));
        assert_eq!(reg.live_count(), 0);
    }
}
