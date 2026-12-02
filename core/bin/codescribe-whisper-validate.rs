//! Validate, resolve or download a Whisper model with the runtime's own code.

use anyhow::{Context, Result, anyhow};
use codescribe_core::config::models::{
    download_default_whisper_model, resolve_runtime_whisper_model_path,
    validate_whisper_model_bundle,
};
use std::path::PathBuf;

const USAGE: &str = "usage: codescribe-whisper-validate <model-directory>|--resolve|--download";

/// Megabytes between two progress lines of one file.
const PROGRESS_STEP_BYTES: u64 = 128 * 1024 * 1024;

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let command = args.next().ok_or_else(|| anyhow!(USAGE))?;
    if args.next().is_some() {
        return Err(anyhow!(USAGE));
    }

    if command == "--resolve" {
        println!("{}", resolve_runtime_whisper_model_path(None)?.display());
        return Ok(());
    }

    if command == "--download" {
        // The same download Settings → Dictation runs: the default model into
        // the Hugging Face cache. Progress goes to stderr, the path to stdout.
        let mut reported: (String, u64) = (String::new(), 0);
        let path = download_default_whisper_model(
            |file, done, total| {
                let finished = total == Some(done);
                if file != reported.0 || finished || done >= reported.1 + PROGRESS_STEP_BYTES {
                    reported = (file.to_string(), done);
                    match total {
                        Some(total) => eprintln!("{file}: {done} / {total} bytes"),
                        None => eprintln!("{file}: {done} bytes"),
                    }
                }
            },
            &|| false,
        )?;
        println!("{}", path.display());
        return Ok(());
    }

    let path = PathBuf::from(command);
    validate_whisper_model_bundle(&path)
        .with_context(|| format!("invalid Whisper model bundle: {}", path.display()))
}
