//! Write the #147 corpus to a directory, or time every step in this build.
//!
//! ```text
//! cargo run --release -p robustness --example corpus -- dump <dir>
//! cargo run --release -p robustness --example corpus -- time [name-filter]
//! ```
//!
//! `dump` lets the same files be opened in the app or in PDFium by hand. The
//! files are generated, so they are not committed (`lab/corpus/README.md`).

use std::path::PathBuf;
use std::time::Duration;

use robustness::corpus;
use robustness::harness::{run_case, CaseResult, Outcome};

fn main() -> Result<(), String> {
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        Some("dump") => {
            let dir = PathBuf::from(args.next().ok_or("missing <dir>")?);
            std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
            let cases = corpus::all();
            for case in &cases {
                let file = case.name.replace(['/', ' '], "__") + ".pdf";
                std::fs::write(dir.join(file), &case.bytes).map_err(|e| e.to_string())?;
            }
            println!("wrote {} files to {}", cases.len(), dir.display());
            Ok(())
        }
        Some("time") => {
            let filter = args.next().unwrap_or_default();
            let scratch = std::env::temp_dir().join("pdf-no-app-robustness");
            for case in corpus::all()
                .into_iter()
                .filter(|c| c.name.contains(&filter))
            {
                let _ = std::fs::remove_dir_all(&scratch);
                std::fs::create_dir_all(&scratch).map_err(|e| e.to_string())?;
                let name = case.name.clone();
                match run_case(&name, case.bytes, &scratch, Duration::from_secs(120), &[]) {
                    CaseResult::Finished(steps) => {
                        for step in steps {
                            let slow = step.elapsed >= Duration::from_millis(500);
                            if slow || matches!(step.outcome, Outcome::Panic(_)) {
                                println!(
                                    "{name:<40} {:<20} {:>8.2?} {:?}",
                                    step.step, step.elapsed, step.outcome
                                );
                            }
                        }
                    }
                    CaseResult::TimedOut { running, .. } => {
                        println!("{name:<40} {:<20} timed out", running.unwrap_or("-"))
                    }
                    CaseResult::Died => println!("{name:<40} worker died"),
                }
            }
            Ok(())
        }
        _ => Err("usage: corpus dump <dir> | corpus time [name-filter]".to_owned()),
    }
}
