//! Manual, local-cache-only receipts. Never download model weights in tests.
use super::*;
use std::time::Instant;

fn timed<T>(device: &Device, run: impl FnOnce() -> Result<T>) -> Result<(T, f64)> {
    device.synchronize()?;
    let start = Instant::now();
    let result = run()?;
    device.synchronize()?;
    Ok((result, start.elapsed().as_secs_f64() * 1000.0))
}

fn median(values: &mut [f64]) -> f64 {
    values.sort_by(f64::total_cmp);
    values[values.len() / 2]
}

fn cached_bundle(repo: &str) -> Result<std::path::PathBuf> {
    let root = std::env::home_dir()
        .context("home directory")?
        .join(".cache/huggingface/hub")
        .join(format!("models--{}", repo.replace('/', "--")))
        .join("snapshots");
    let mut snapshots = std::fs::read_dir(&root)?
        .map(|entry| entry.map(|entry| entry.path()))
        .collect::<std::io::Result<Vec<_>>>()?;
    snapshots.sort();
    snapshots
        .into_iter()
        .find(|path| path.join("weights.safetensors").is_file())
        .with_context(|| format!("no local Whisper weights in {}", root.display()))
}

#[test]
#[ignore = "manual Metal profile requiring both local MLX q8 model bundles"]
fn real_cached_affine_models_encoder_and_decoder_latency() -> Result<()> {
    let (mut samples, rate) = crate::audio::load_audio_file(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/fixtures/p0_b_five_iwo.wav"),
    )?;
    ensure!(rate == 16_000, "fixture must be 16 kHz");
    samples.resize(30 * rate as usize, 0.0);
    let device = process_device();
    ensure!(device.is_metal(), "physical Metal device is required");
    for repo in [
        "LibraxisAI/whisper-large-v3-turbo-mlx-q8",
        "libraxisai/whisper-large-v3-mlx-q8",
    ] {
        let source = cached_bundle(repo)?;
        let fixture = tempfile::tempdir()?;
        let path = if source.join("tokenizer.json").is_file() {
            source.clone()
        } else {
            // Some weight-only cache snapshots omit the shared multilingual
            // vocabulary. Complete only this temporary benchmark fixture.
            for name in ["weights.safetensors", "config.json"] {
                std::os::unix::fs::symlink(source.join(name), fixture.path().join(name))?;
            }
            let donor = cached_bundle("LibraxisAI/whisper-large-v3-turbo-mlx-q8")?;
            std::fs::copy(
                donor.join("tokenizer.json"),
                fixture.path().join("tokenizer.json"),
            )?;
            println!(
                "CUT02 profile_fixture repo={repo} tokenizer_source={} original_cache_unchanged=true",
                donor.display()
            );
            fixture.path().to_path_buf()
        };
        let (mut engine, load_ms) = timed(&device, || LocalWhisperEngine::new(&path))?;
        let mel = engine.mel_tensor_16k(&samples)?.narrow(2, 0, 3000)?;
        assert_eq!(mel.dim(2)?, 3000);
        let mut encode = |composed| -> Result<(Tensor, f64)> {
            let mut run = || timed(&device, || Ok(engine.model.encoder.forward(&mel, true)?));
            if composed {
                super::super::backend::with_composed_attention(run)
            } else {
                run()
            }
        };
        encode(false)?;
        encode(true)?;
        let mut fused_ms = Vec::new();
        let mut composed_ms = Vec::new();
        let mut encoded = None;
        for _ in 0..3 {
            let (xa, ms) = encode(false)?;
            encoded = Some(xa);
            fused_ms.push(ms);
            composed_ms.push(encode(true)?.1);
        }
        let xa = encoded.unwrap();
        let prefix = [
            "<|startoftranscript|>",
            "<|pl|>",
            "<|transcribe|>",
            "<|notimestamps|>",
        ]
        .map(|token| engine.tokenizer.token_to_id(token).context("control token"))
        .into_iter()
        .collect::<Result<Vec<_>>>()?;
        let eot = engine
            .tokenizer
            .token_to_id("<|endoftext|>")
            .context("EOT token")?;
        let mut decode = |composed| -> Result<(Vec<u32>, f64, f64)> {
            let mut run = || -> Result<(Vec<u32>, f64, f64)> {
                let mut tokens = prefix.clone();
                let mut step_ms = Vec::new();
                let mut prefill_ms = 0.0;
                for step in 0..24 {
                    let input = Tensor::new(tokens.as_slice(), &device)?.unsqueeze(0)?;
                    let (logits, ms) = timed(&device, || {
                        Ok(engine
                            .model
                            .decoder
                            .next_token_logits(&input, &xa, step == 0)?)
                    })?;
                    let token = logits.argmax(1)?.to_vec1::<u32>()?[0];
                    tokens.push(token);
                    if step == 0 {
                        prefill_ms = ms;
                    } else {
                        step_ms.push(ms);
                    }
                    if token == eot {
                        break;
                    }
                }
                Ok((tokens, prefill_ms, median(&mut step_ms)))
            };
            if composed {
                super::super::backend::with_composed_attention(run)
            } else {
                run()
            }
        };
        decode(false)?;
        decode(true)?;
        let (fused_tokens, fused_prefill, fused_step) = decode(false)?;
        let (composed_tokens, composed_prefill, composed_step) = decode(true)?;
        let equal = fused_tokens == composed_tokens;
        println!(
            "CUT02 real_model repo={repo} cold_load_ms={load_ms:.6} encoder_fused_ms={:.6} encoder_composed_ms={:.6} prefill_fused_ms={fused_prefill:.6} prefill_composed_ms={composed_prefill:.6} step_fused_ms={fused_step:.6} step_composed_ms={composed_step:.6} greedy_tokens_equal={equal}",
            median(&mut fused_ms),
            median(&mut composed_ms),
        );
        println!("CUT02 real_model tokens fused={fused_tokens:?} composed={composed_tokens:?}");
        assert!(equal, "fused and composed greedy tokens differ for {repo}");
    }
    Ok(())
}

#[test]
#[ignore = "manual local receipt for d3176caf REQ 37/38 greedy cycle recovery"]
fn real_cached_d3176caf_req37_and_req38_greedy_cycle_recovery() -> Result<()> {
    let wav_path = std::env::home_dir()
        .context("home directory")?
        .join(".codescribe/sessions/agent-channels-d3176caf-2e53-4cb6-af26-75ccff7e13a0.wav");
    if !wav_path.is_file() {
        println!(
            "REQ37_38 skipped: local session capture absent at {}",
            wav_path.display()
        );
        return Ok(());
    }
    let (samples, rate) = crate::audio::load_audio_file(&wav_path)?;
    ensure!(rate == 48_000, "expected 48 kHz capture, got {rate}");
    let bundle = cached_bundle("LibraxisAI/whisper-large-v3-mlx-GPTQ-Hessian-q4")?;
    let mut engine = LocalWhisperEngine::new(&bundle)?;
    for (req_id, start, end) in [
        (37_u64, 8_640_000_usize, 9_360_000_usize),
        (38, 8_880_000, 9_600_000),
    ] {
        ensure!(end <= samples.len(), "wav truncated before {end}");
        for language in [None, Some("pl")] {
            let started = Instant::now();
            let (raw, words) = engine.transcribe_tail_window(
                &samples[start..end],
                rate,
                language,
                &crate::stt::LocalExecutionControl::default(),
            )?;
            let elapsed_ms = started.elapsed().as_secs_f64() * 1000.0;
            let word_list = words.as_deref().unwrap_or(&[]);
            println!(
                "REQ={req_id} lang={language:?} range={start}..{end} elapsed_ms={elapsed_ms:.1} text={:?} segments={} words={:?}",
                raw.text,
                raw.segments.len(),
                word_list
                    .iter()
                    .map(|w| (&w.text, w.start_ts, w.end_ts))
                    .collect::<Vec<_>>(),
            );
            assert!(
                !raw.text.to_lowercase().contains("blablabla"),
                "REQ {req_id} lang={language:?} collapsed into greedy babble loop: {:?}",
                raw.text
            );
        }
    }
    Ok(())
}
