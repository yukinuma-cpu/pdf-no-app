//! Runs one input through every core entry point the Flutter bridge exposes.
//!
//! Each step runs inside `catch_unwind`, so a panic is reported with the step
//! name instead of tearing down the run. A step that returns an error is the
//! expected outcome for a broken file; only panics, hangs and stack overflows
//! (which abort the process) count as failures.

use std::any::Any;
use std::fs;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use annotations::{Annotation, AnnotationDocument, AnnotationKind, Rect, RgbColor};
use engine_lopdf::LopdfEditor;
use forms::{FieldKind, FormDocument};
use page_imposition::{BookletBinding, PageOrder, PagesPerSheet, SheetOrientation, SheetSize};
use pdfapp_core::editor::PdfEditor;

/// Pages visited per document by the per-page steps, so a huge page count
/// tests the open path without multiplying the run time.
const MAX_PAGES_VISITED: usize = 64;

/// Stack size of the worker thread. Rust's default for spawned threads, which
/// is what the bridge's worker pool uses on Android and iOS.
pub const WORKER_STACK_BYTES: usize = 2 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// The step succeeded.
    Ok,
    /// The step returned an error (the expected result for broken input).
    Err(String),
    /// The step panicked.
    Panic(String),
    /// The step was skipped because an earlier step did not produce its input.
    Skipped,
}

#[derive(Debug, Clone)]
pub struct StepResult {
    pub step: &'static str,
    pub outcome: Outcome,
    pub elapsed: Duration,
}

/// Result of one case run on a worker thread.
pub enum CaseResult {
    Finished(Vec<StepResult>),
    /// The worker did not finish in time. Holds the steps finished before the
    /// timeout and the step that was running.
    TimedOut {
        finished: Vec<StepResult>,
        running: Option<&'static str>,
    },
    /// The worker thread died outside a step (should not happen).
    Died,
}

/// Run `bytes` through every step on a fresh worker thread with the mobile
/// stack size, giving up when a single step runs longer than `timeout`.
pub fn run_case(
    name: &str,
    bytes: Vec<u8>,
    scratch: &Path,
    timeout: Duration,
    skip: &'static [&'static str],
) -> CaseResult {
    let (tx, rx) = mpsc::channel::<Event>();
    let scratch = scratch.to_path_buf();
    let spawned = thread::Builder::new()
        // The name appears in Rust's stack-overflow abort message.
        .name(format!("case:{name}"))
        .stack_size(WORKER_STACK_BYTES)
        .spawn(move || {
            let _ = exercise(&bytes, &scratch, skip, &mut |event| {
                let _ = tx.send(event);
            });
        });
    if spawned.is_err() {
        return CaseResult::Died;
    }
    let mut deadline = Instant::now() + timeout;
    let mut finished = Vec::new();
    let mut running = None;
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match rx.recv_timeout(left) {
            Ok(Event::Started(step)) => {
                running = Some(step);
                deadline = Instant::now() + timeout;
            }
            Ok(Event::Finished(result)) => {
                running = None;
                finished.push(result);
            }
            Ok(Event::Done) => return CaseResult::Finished(finished),
            Err(mpsc::RecvTimeoutError::Timeout) => {
                return CaseResult::TimedOut { finished, running }
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => return CaseResult::Died,
        }
    }
}

pub enum Event {
    Started(&'static str),
    Finished(StepResult),
    Done,
}

struct Steps<'a> {
    emit: &'a mut dyn FnMut(Event),
    /// Steps not run for this input (known, tracked problems).
    excluded: &'a [&'static str],
}

impl Steps<'_> {
    fn run<T>(
        &mut self,
        step: &'static str,
        body: impl FnOnce() -> Result<T, String>,
    ) -> Option<T> {
        if self.excluded.contains(&step) {
            self.skip(step);
            return None;
        }
        (self.emit)(Event::Started(step));
        let started = Instant::now();
        let result = catch_unwind(AssertUnwindSafe(body));
        let (outcome, value) = match result {
            Ok(Ok(value)) => (Outcome::Ok, Some(value)),
            Ok(Err(error)) => (Outcome::Err(error), None),
            Err(payload) => (Outcome::Panic(panic_message(payload.as_ref())), None),
        };
        (self.emit)(Event::Finished(StepResult {
            step,
            outcome,
            elapsed: started.elapsed(),
        }));
        value
    }

    fn skip(&mut self, step: &'static str) {
        (self.emit)(Event::Finished(StepResult {
            step,
            outcome: Outcome::Skipped,
            elapsed: Duration::ZERO,
        }));
    }
}

fn panic_message(payload: &(dyn Any + Send)) -> String {
    if let Some(message) = payload.downcast_ref::<&str>() {
        (*message).to_owned()
    } else if let Some(message) = payload.downcast_ref::<String>() {
        message.clone()
    } else {
        "non-string panic payload".to_owned()
    }
}

/// Every step, in the order the app would reach them.
pub const STEPS: &[&str] = &[
    "reading_direction",
    "validate",
    "editor.open",
    "editor.extract",
    "editor.merge",
    "editor.n_up",
    "editor.booklet",
    "editor.rotate",
    "editor.margins",
    "editor.page_numbers",
    "editor.watermark",
    "editor.save",
    "annotations.open",
    "annotations.read",
    "annotations.add",
    "annotations.save",
    "annotations.undo",
    "forms.open",
    "forms.edit",
    "forms.save",
    "compress",
    "optimize",
    "encrypt",
];

/// Run all steps on `bytes`, writing files under `scratch`. Steps named in
/// `skip` are reported as [`Outcome::Skipped`] without running.
///
/// The bridge opens files by path through a safe working copy, so the input is
/// written to disk first and opened the same way.
pub fn exercise(
    bytes: &[u8],
    scratch: &Path,
    skip: &[&'static str],
    emit: &mut dyn FnMut(Event),
) -> Result<(), String> {
    let mut steps = Steps {
        emit,
        excluded: skip,
    };
    let workspace = scratch.join("workspace");
    fs::create_dir_all(&workspace).map_err(|e| e.to_string())?;
    let input = scratch.join("input.pdf");
    fs::write(&input, bytes).map_err(|e| e.to_string())?;

    steps.run("reading_direction", || {
        Ok(engine_lopdf::pdf_reading_direction(&input))
    });
    steps.run("validate", || {
        engine_lopdf::validate_bytes(bytes).map_err(|e| e.to_string())
    });

    editor_steps(&mut steps, &input, &workspace, scratch);
    annotation_steps(&mut steps, &input, &workspace, scratch);
    form_steps(&mut steps, &input, &workspace, scratch);

    steps.run("compress", || {
        pdf_optimize::compress(bytes, pdf_optimize::ImagePreset::Standard, None)
            .map_err(|e| e.to_string())
    });
    steps.run("optimize", || {
        pdf_optimize::optimize(bytes, pdf_optimize::Options::default()).map_err(|e| e.to_string())
    });
    steps.run("encrypt", || {
        use engine_lopdf::password_protection::{encrypt_pdf, PdfPermissions};
        let permissions = PdfPermissions {
            print: true,
            copy: false,
            modify: false,
            annotate: true,
            fill_forms: true,
            extract_accessibility: true,
            assemble: false,
            print_high: true,
        };
        encrypt_pdf(
            bytes,
            "user".to_owned(),
            Some("owner".to_owned()),
            permissions,
        )
        .map_err(|e| e.to_string())
    });
    (steps.emit)(Event::Done);
    Ok(())
}

fn pages(count: usize) -> Vec<usize> {
    (0..count.min(MAX_PAGES_VISITED)).collect()
}

fn editor_steps(steps: &mut Steps<'_>, input: &Path, workspace: &Path, scratch: &Path) {
    let Some(mut editor) = steps.run("editor.open", || {
        LopdfEditor::open_in(input, workspace).map_err(|e| e.to_string())
    }) else {
        for step in &STEPS[3..12] {
            steps.skip(step);
        }
        return;
    };
    let count = editor.page_count();
    let all: Vec<usize> = (0..count).collect();
    let some = pages(count);
    steps.run("editor.extract", || {
        editor.extract_pages(&some).map_err(|e| e.to_string())
    });
    steps.run("editor.merge", || {
        LopdfEditor::merge(&[&editor, &editor]).map_err(|e| e.to_string())
    });
    steps.run("editor.n_up", || {
        let per_sheet = PagesPerSheet::from_count(4).map_err(|e| e.to_string())?;
        page_imposition::n_up(
            &editor,
            &all,
            per_sheet,
            SheetSize::A4,
            SheetOrientation::Auto,
            PageOrder::RightToLeftTopToBottom,
            0.0,
            0.0,
            false,
        )
        .map_err(|e| e.to_string())
    });
    steps.run("editor.booklet", || {
        page_imposition::booklet(&editor, &all, SheetSize::Source, BookletBinding::Right)
            .map_err(|e| e.to_string())
    });
    steps.run("editor.rotate", || {
        editor.rotate_pages(&some, 90).map_err(|e| e.to_string())
    });
    steps.run("editor.margins", || {
        page_imposition::adjust_margins(&mut editor, &some, 10.0, -5.0, 3.0, 0.0)
            .map_err(|e| e.to_string())
    });
    steps.run("editor.page_numbers", || {
        page_overlays::add_page_numbers(
            &mut editor,
            &some,
            "{n} / {total}",
            "bottom_center",
            10.0,
            24.0,
            1,
        )
        .map_err(|e| e.to_string())
    });
    steps.run("editor.watermark", || {
        page_overlays::add_text_watermark(
            &mut editor,
            &some,
            "社外秘",
            48.0,
            [1.0, 0.0, 0.0],
            0.3,
            45.0,
            "center",
        )
        .map_err(|e| e.to_string())
    });
    steps.run("editor.save", || {
        editor
            .save(&scratch.join("edited.pdf"))
            .map_err(|e| e.to_string())
    });
}

fn annotation_steps(steps: &mut Steps<'_>, input: &Path, workspace: &Path, scratch: &Path) {
    let Some(mut doc) = steps.run("annotations.open", || {
        AnnotationDocument::open_in(input, workspace).map_err(|e| e.to_string())
    }) else {
        for step in &STEPS[13..17] {
            steps.skip(step);
        }
        return;
    };
    let count = doc.page_count();
    steps.run("annotations.read", || {
        // The bridge reads every page's geometry when a session opens, then
        // lists annotations page by page.
        let geometries = doc.page_geometries();
        for page in pages(count) {
            let _ = doc.list_page(page);
        }
        let _ = doc.list();
        Ok(geometries.len())
    });
    steps.run("annotations.add", || {
        if count == 0 {
            return Err("no pages".to_owned());
        }
        let annotation = Annotation {
            id: String::new(),
            page: 0,
            rect: Rect::new(10.0, 10.0, 60.0, 40.0),
            color: Some(RgbColor {
                r: 1.0,
                g: 0.0,
                b: 0.0,
            }),
            opacity: 1.0,
            author: Some("試験".to_owned()),
            modified: None,
            contents: Some("robustness".to_owned()),
            kind: AnnotationKind::Square {
                border_width: 2.0,
                interior_color: None,
            },
        };
        doc.add(&annotation).map_err(|e| e.to_string())
    });
    steps.run("annotations.save", || {
        doc.save(&scratch.join("annotated.pdf"))
            .map_err(|e| e.to_string())
    });
    steps.run("annotations.undo", || doc.undo().map_err(|e| e.to_string()));
}

fn form_steps(steps: &mut Steps<'_>, input: &Path, workspace: &Path, scratch: &Path) {
    let Some(mut form) = steps.run("forms.open", || {
        FormDocument::open_in(input, workspace).map_err(|e| e.to_string())
    }) else {
        for step in &STEPS[18..20] {
            steps.skip(step);
        }
        return;
    };
    steps.run("forms.edit", || {
        let fields = form.fields();
        for field in fields.iter().take(MAX_PAGES_VISITED) {
            let _ = match field.kind {
                FieldKind::Text => form.set_text(&field.name, "山田 太郎\n2 行目"),
                FieldKind::Checkbox => form.set_checked(&field.name, true),
                FieldKind::Radio => match field.options.first() {
                    Some(option) => form.set_radio(&field.name, &option.export_value),
                    None => Ok(()),
                },
                FieldKind::Combo | FieldKind::List => match field.options.first() {
                    Some(option) => {
                        form.set_choice(&field.name, std::slice::from_ref(&option.export_value))
                    }
                    None => Ok(()),
                },
                _ => Ok(()),
            };
        }
        Ok(fields.len())
    });
    steps.run("forms.save", || {
        form.save_to_path(&scratch.join("filled.pdf"))
            .map_err(|e| e.to_string())
    });
}
