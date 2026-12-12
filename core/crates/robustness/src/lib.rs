//! Malformed-PDF corpus and crash/hang checks for the Rust core (#147).
//!
//! REQUIREMENTS §4 asks for zero crashes on a corpus of broken or hostile PDFs
//! (errors and timeouts are acceptable). [`corpus`] builds that corpus from
//! self-made seed PDFs only (`lab/corpus/README.md` rule 1), so nothing external
//! is committed or downloaded. [`harness`] feeds every case to the same core
//! entry points that the Flutter bridge (`app/rust/src/api`) calls.

pub mod corpus;
pub mod harness;
