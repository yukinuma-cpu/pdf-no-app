//! #147: no panic, hang or stack overflow on broken or hostile PDFs.
//!
//! Errors are the expected result. A panic or a step that runs past the time
//! limit fails the test with the case and step names. A stack overflow aborts
//! the test binary; Rust's abort message names the `case:<name>` thread.

#![allow(clippy::expect_used)] // Test code: a missing temp dir is a setup failure.

use std::collections::BTreeMap;
use std::time::Duration;

use robustness::corpus::{self, Case};
use robustness::harness::{run_case, CaseResult, Outcome};

/// POC_PLAN P01 allows 10 s per file. The limit applies to each step (one
/// operation the user starts in the app). Debug builds on CI runners are slower
/// than a release build on a phone, so a step that needs longer is a real problem.
const TIMEOUT: Duration = Duration::from_secs(10);

/// Steps left out for a case, each with the Issue that tracks why.
fn skipped_steps(case: &str) -> &'static [&'static str] {
    match case {
        // #162: lopdf 0.48 writes literal strings of an encrypted document in
        // quadratic time, so a 4 MiB string takes over 30 s. Not a crash.
        "size/long-string" => &["encrypt"],
        _ => &[],
    }
}

fn check(group: &str, cases: Vec<Case>) {
    let mut failures = Vec::new();
    // step -> (ok, err)
    let mut summary: BTreeMap<&'static str, (usize, usize)> = BTreeMap::new();
    let mut slowest = (Duration::ZERO, String::new());
    let total = cases.len();
    for case in cases {
        let scratch = tempfile::tempdir().expect("scratch dir");
        match run_case(
            &case.name,
            case.bytes,
            scratch.path(),
            TIMEOUT,
            skipped_steps(&case.name),
        ) {
            CaseResult::Finished(steps) => {
                let elapsed: Duration = steps.iter().map(|s| s.elapsed).sum();
                if elapsed > slowest.0 {
                    slowest = (elapsed, case.name.clone());
                }
                for step in steps {
                    let entry = summary.entry(step.step).or_default();
                    match step.outcome {
                        Outcome::Ok => entry.0 += 1,
                        Outcome::Err(_) | Outcome::Skipped => entry.1 += 1,
                        Outcome::Panic(message) => failures
                            .push(format!("{}: panic in {}: {message}", case.name, step.step)),
                    }
                }
            }
            CaseResult::TimedOut { running, .. } => failures.push(format!(
                "{}: step {} did not finish within {TIMEOUT:?}",
                case.name,
                running.unwrap_or("between steps")
            )),
            CaseResult::Died => failures.push(format!("{}: worker thread died", case.name)),
        }
    }
    println!(
        "[{group}] {total} cases, slowest {:?} ({})",
        slowest.0, slowest.1
    );
    for (step, (ok, err)) in &summary {
        println!("[{group}]   {step:<20} ok {ok:>4}  error/skipped {err:>4}");
    }
    assert!(
        failures.is_empty(),
        "[{group}] {} of {total} cases failed:\n{}",
        failures.len(),
        failures.join("\n")
    );
}

#[test]
fn seeds_open_and_edit_cleanly() {
    // The seeds are valid: if they fail to open, the mutations test nothing.
    for seed in corpus::seeds() {
        let scratch = tempfile::tempdir().expect("scratch dir");
        let name = seed.name.clone();
        let CaseResult::Finished(steps) = run_case(&name, seed.bytes, scratch.path(), TIMEOUT, &[])
        else {
            panic!("{name}: did not finish");
        };
        let failed: Vec<_> = steps
            .iter()
            .filter(|s| !matches!(s.outcome, Outcome::Ok))
            .filter(|s| {
                // An encrypted seed is rejected by the editors by design.
                !(name == "encrypted" && matches!(s.outcome, Outcome::Err(_) | Outcome::Skipped))
            })
            // Seeds without a form have nothing to fill.
            .filter(|s| !(s.step.starts_with("forms.") && name != "form" && name != "objstm-form"))
            .map(|s| format!("{} {:?}", s.step, s.outcome))
            .collect();
        assert!(failed.is_empty(), "{name}: {failed:#?}");
    }
}

#[test]
fn handcrafted_cases() {
    check("handcrafted", corpus::handcrafted());
}

macro_rules! seed_mutations {
    ($($test:ident => $seed:literal),* $(,)?) => {$(
        #[test]
        fn $test() {
            let seed = corpus::seeds()
                .into_iter()
                .find(|seed| seed.name == $seed)
                .expect(concat!("seed ", $seed));
            check($seed, corpus::mutations(&seed));
        }
    )*};
}

seed_mutations! {
    mutations_basic => "basic",
    mutations_annots => "annots",
    mutations_form => "form",
    mutations_image => "image",
    mutations_incremental => "incremental",
    mutations_objstm_basic => "objstm-basic",
    mutations_objstm_annots => "objstm-annots",
    mutations_objstm_form => "objstm-form",
    mutations_encrypted => "encrypted",
}
