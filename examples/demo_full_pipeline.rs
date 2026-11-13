//! Full pipeline demo: Transcription + AI Formatting
//!
//! Shows real outputs from:
//! 1. Local Whisper STT (transcription)
//! 2. AI formatting (normal mode)
//! 3. AI assistive mode (kurier/enhancer)
//!
//! Usage:
//!   cargo run --release --example demo_full_pipeline -- <audio_file>
//!   cargo run --release --example demo_full_pipeline -- --assistive <audio_file>
//!
//! Requires:
//!   - The default Whisper model (`make download-model`), or `--model PATH`
//!   - LLM_ENDPOINT + LLM_MODEL (or LLM_FORMATTING_* overrides) for formatting

use anyhow::Result;
use codescribe::whisper::{DecodingParams, LocalWhisperEngine};
use std::path::PathBuf;

/// Run transcription and then formatting, printing timings and previews at
/// each stage.
///
/// Every stage reports its own cost (model load, decode with RTF, format) so
/// the summary can attribute the wall clock rather than just totalling it.
/// Missing LLM configuration stops after the raw transcript instead of
/// failing — the STT half is still worth seeing on its own.
#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt::init();

    let args: Vec<String> = std::env::args().skip(1).collect();

    if args.is_empty() {
        println!("Usage: cargo run --release --example demo_full_pipeline -- [OPTIONS] <audio>");
        println!();
        println!("Options:");
        println!("  --model PATH     Model directory (default: the model the app resolves)");
        println!("  --assistive      Use assistive mode (kurier/enhancer) instead of formatting");
        println!("  --raw            Skip AI formatting, show raw transcription only");
        println!();
        println!("Environment:");
        println!("  LLM_ENDPOINT         LLM endpoint URL (e.g., http://localhost:11434/api/chat)");
        println!("  LLM_MODEL            Model name (e.g., qwen3-coder:480b-cloud)");
        println!("  LLM_FORMATTING_*     Optional overrides for formatting");
        return Ok(());
    }

    // Parse args
    let mut model: Option<PathBuf> = None;
    let mut assistive = false;
    let mut raw_only = false;
    let mut audio_file: Option<PathBuf> = None;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--model" => {
                i += 1;
                model = Some(PathBuf::from(&args[i]));
            }
            "--assistive" => assistive = true,
            "--raw" => raw_only = true,
            _ => audio_file = Some(PathBuf::from(&args[i])),
        }
        i += 1;
    }

    let audio_file = audio_file.ok_or_else(|| anyhow::anyhow!("No audio file specified"))?;
    // Without --model: the model the app itself would load (CODESCRIBE_MODEL_PATH,
    // the default model in the Hugging Face cache, then ~/.x9bus/models).
    let model = match model {
        Some(model) => model,
        None => codescribe_core::config::models::resolve_runtime_whisper_model_path(None)?,
    };

    println!("═══════════════════════════════════════════════════════════");
    println!("  Codescribe Full Pipeline Demo");
    println!("═══════════════════════════════════════════════════════════");
    println!("  Audio: {}", audio_file.display());
    println!("  Model: {}", model.display());
    println!(
        "  Mode:  {}",
        if assistive {
            "ASSISTIVE (kurier)"
        } else {
            "FORMATTING"
        }
    );
    println!("───────────────────────────────────────────────────────────");

    // 1. Load model
    println!("\n[1/3] Loading Whisper model...");
    let start = std::time::Instant::now();
    let params = DecodingParams::default();
    let mut engine = LocalWhisperEngine::new_with_params(&model, params)?;
    println!("      Model loaded in {:?}", start.elapsed());
    println!("      Params: {:?}", engine.decoding_params());

    // 2. Transcribe
    println!("\n[2/3] Transcribing audio...");
    let start = std::time::Instant::now();
    let (samples, sample_rate) = codescribe::audio::load_audio_file(&audio_file)?;
    let duration_sec = samples.len() as f32 / sample_rate as f32;
    println!("      Audio duration: {:.1}s", duration_sec);

    let lang = engine.detect_language(&samples, sample_rate)?;
    println!("      Detected language: {}", lang);

    let raw_text = engine.transcribe_long_with_language(&samples, sample_rate, Some(&lang))?;
    let transcribe_time = start.elapsed();
    let rtf = duration_sec / transcribe_time.as_secs_f32();
    println!(
        "      Transcription time: {:?} (RTF: {:.1}x)",
        transcribe_time, rtf
    );
    println!(
        "      Raw chars: {}, words: {}",
        raw_text.len(),
        raw_text.split_whitespace().count()
    );

    println!("\n───────────────────────────────────────────────────────────");
    println!("  RAW TRANSCRIPTION:");
    println!("───────────────────────────────────────────────────────────");
    // Show first 500 chars
    let preview = if raw_text.len() > 500 {
        format!(
            "{}...\n[truncated, {} more chars]",
            &raw_text[..500],
            raw_text.len() - 500
        )
    } else {
        raw_text.clone()
    };
    println!("{}", preview);

    if raw_only {
        println!("\n═══════════════════════════════════════════════════════════");
        return Ok(());
    }

    // 3. AI Formatting
    println!(
        "\n[3/3] AI {} ...",
        if assistive { "ASSISTIVE" } else { "FORMATTING" }
    );

    let runtime_settings = codescribe::config::Config::load_runtime_snapshot()?;
    let lane = if assistive {
        runtime_settings.llm_lanes().assistive()
    } else {
        runtime_settings.llm_lanes().formatting()
    };
    if !codescribe::ai_formatting::is_formatting_available(lane) {
        println!(
            "      SKIPPED - {}",
            lane.request_unavailable_reason()
                .unwrap_or_else(|| "LLM lane unavailable".to_string())
        );
        println!("\n═══════════════════════════════════════════════════════════");
        return Ok(());
    }

    println!("      LLM_ENDPOINT: {}", lane.endpoint());
    println!("      LLM_MODEL: {}", lane.model());

    let start = std::time::Instant::now();
    let formatted = codescribe::ai_formatting::format_text(
        &raw_text,
        Some(&lang),
        assistive,
        &runtime_settings,
    )
    .await;
    let format_time = start.elapsed();
    println!("      Format time: {:?}", format_time);
    println!("      Formatted chars: {}", formatted.len());

    println!("\n───────────────────────────────────────────────────────────");
    println!(
        "  {} OUTPUT:",
        if assistive { "ASSISTIVE" } else { "FORMATTED" }
    );
    println!("───────────────────────────────────────────────────────────");
    // Show first 500 chars
    let preview = if formatted.len() > 500 {
        format!(
            "{}...\n[truncated, {} more chars]",
            &formatted[..500],
            formatted.len() - 500
        )
    } else {
        formatted.clone()
    };
    println!("{}", preview);

    println!("\n═══════════════════════════════════════════════════════════");
    println!("  SUMMARY:");
    println!(
        "  - Transcribe: {:?} ({} chars)",
        transcribe_time,
        raw_text.len()
    );
    println!(
        "  - Format:     {:?} ({} chars)",
        format_time,
        formatted.len()
    );
    println!(
        "  - Delta:      {} chars",
        formatted.len() as i64 - raw_text.len() as i64
    );
    println!("═══════════════════════════════════════════════════════════");

    Ok(())
}
