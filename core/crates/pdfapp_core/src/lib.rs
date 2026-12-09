//! PDFのアプリ 共通コア。
//!
//! エンジン（PDFium / hayro / lopdf 等）に依存しない部分を置く。エンジン固有コードは
//! `engine_*` クレート（アダプター）に分離する（docs/ARCHITECTURE.md §2）。

pub mod editor;
pub mod history;
pub mod recovery;
pub mod session;
pub mod storage;
