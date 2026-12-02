use super::*;
use std::time::Instant;

fn signal(shape: (usize, usize, usize), phase: f32, device: &Device) -> Result<Tensor> {
    let values: Vec<f32> = (0..shape.0 * shape.1 * shape.2)
        .map(|i| ((i as f32 * 1.731 + phase).sin() + (i as f32 * 0.137).cos()) * 0.3)
        .collect();
    Tensor::from_vec(values, shape, device)?.to_dtype(DType::F16)
}

fn difference(a: &Tensor, b: &Tensor, label: &str) -> Result<()> {
    let a = a
        .to_device(&Device::Cpu)?
        .to_dtype(DType::F32)?
        .flatten_all()?
        .to_vec1::<f32>()?;
    let b = b
        .to_device(&Device::Cpu)?
        .to_dtype(DType::F32)?
        .flatten_all()?
        .to_vec1::<f32>()?;
    assert_eq!(a.len(), b.len());
    let mut error = 0_f32;
    for (a, b) in a.iter().zip(b) {
        assert!(a.is_finite() && b.is_finite(), "{label}: nonfinite output");
        error = error.max((a - b).abs());
    }
    println!("CUT02 parity {label}: max_abs_err={error:.8}");
    assert!(error <= 5e-3, "{label}: max_abs_err={error}");
    Ok(())
}

fn packed(
    bits: usize,
    group_size: usize,
    width: usize,
    rows: usize,
    device: &Device,
) -> Result<AffineWeight> {
    let per_word = 32 / bits;
    let mask = (1_u32 << bits) - 1;
    let mut words = vec![0_u32; rows * width / per_word];
    for (i, word) in words.iter_mut().enumerate() {
        for j in 0..per_word {
            *word |= (((i * per_word + j) * 17 + 3) as u32 & mask) << (j * bits);
        }
    }
    let groups = rows * width / group_size;
    let scale: Vec<f32> = (0..groups)
        .map(|i| (0.7 + (i % 7) as f32 * 0.03) / mask as f32)
        .collect();
    let bias: Vec<f32> = (0..groups).map(|i| -0.35 + (i % 5) as f32 * 0.01).collect();
    AffineWeight::new(
        Tensor::from_vec(words, (rows, width / per_word), device)?,
        Tensor::from_vec(scale, (rows, width / group_size), device)?.to_dtype(DType::F16)?,
        Tensor::from_vec(bias, (rows, width / group_size), device)?.to_dtype(DType::F16)?,
        width,
        rows,
        AffineQuantization { bits, group_size },
    )
}

#[test]
fn metal_affine_matrix_and_tied_embedding_match_cpu() -> Result<()> {
    let metal = Device::new_metal(0)?;
    for bits in [4, 8] {
        for group in [32, 64, 128] {
            let cpu = packed(bits, group, 256, 37, &Device::Cpu)?;
            let gpu = packed(bits, group, 256, 37, &metal)?;
            for rows in [1, 3, 35] {
                // Offset views and partial tiles must not read preceding rows.
                let x = signal((1, rows + 1, 256), 0.7, &Device::Cpu)?.narrow(1, 1, rows)?;
                let x_gpu = signal((1, rows + 1, 256), 0.7, &metal)?.narrow(1, 1, rows)?;
                let bias_cpu = signal((1, 1, 37), 0.8, &Device::Cpu)?.flatten_all()?;
                let bias_gpu = bias_cpu.to_device(&metal)?;
                difference(
                    &gpu.matmul(&x_gpu, Some(&bias_gpu))?,
                    &cpu.matmul(&x, Some(&bias_cpu))?,
                    &format!(
                        "q{} bits={bits} group={group} rows={rows}",
                        if rows == 1 { "mv" } else { "mm" }
                    ),
                )?;
                let table = WhisperEmbedding::AffineQuantized(gpu.clone());
                difference(
                    &table.project_logits(&x_gpu)?,
                    &cpu.matmul(&x, None)?,
                    "tied logits",
                )?;
            }
            let ids = Tensor::new(&[0_u32, 36, 7, 19], &Device::Cpu)?;
            let table = WhisperEmbedding::AffineQuantized(gpu);
            difference(
                &table.forward(&ids.to_device(&metal)?)?,
                &cpu.gather(&ids)?,
                "embedding",
            )?;
        }
    }
    Ok(())
}

#[test]
fn metal_sdpa_vector_tiled_causal_and_strided_match_cpu() -> Result<()> {
    let metal = Device::new_metal(0)?;
    for (batch, queries, keys, heads, offset) in [
        (1, 1, 1500, 1, None),
        (1, 1, 1500, 1, Some(448)),
        (1, 1500, 1500, 1, None),
        (1, 1500, 1500, 1, Some(0)),
        (2, 35, 71, 2, Some(7)),
    ] {
        let width = heads * 64;
        let q = signal((batch, queries + 2, width), 0.4, &Device::Cpu)?.narrow(1, 1, queries)?;
        let k = signal((batch, keys + 3, width), 1.2, &Device::Cpu)?.narrow(1, 2, keys)?;
        let v = signal((batch, keys + 3, width), 2.3, &Device::Cpu)?.narrow(1, 2, keys)?;
        let q_gpu = signal((batch, queries + 2, width), 0.4, &metal)?.narrow(1, 1, queries)?;
        let k_gpu = signal((batch, keys + 3, width), 1.2, &metal)?.narrow(1, 2, keys)?;
        let v_gpu = signal((batch, keys + 3, width), 2.3, &metal)?.narrow(1, 2, keys)?;
        let op = FusedAttention {
            n_head: heads,
            scale: 0.125,
            causal_offset: offset,
        };
        let expected = q.apply_op3_no_bwd(&k, &v, &op)?;
        let actual = q_gpu.apply_op3_no_bwd(&k_gpu, &v_gpu, &op)?;
        difference(
            &actual,
            &expected,
            &format!("sdpa q={queries} k={keys} batch={batch} causal={offset:?}"),
        )?;
    }
    Ok(())
}

fn median_ms(device: &Device, mut run: impl FnMut() -> Result<Tensor>) -> Result<f64> {
    for _ in 0..3 {
        run()?;
    }
    device.synchronize()?;
    let mut samples = Vec::new();
    for _ in 0..7 {
        let start = Instant::now();
        for _ in 0..5 {
            run()?;
        }
        device.synchronize()?;
        samples.push(start.elapsed().as_secs_f64() * 200.0);
    }
    samples.sort_by(f64::total_cmp);
    Ok(samples[samples.len() / 2])
}

#[test]
fn metal_whisper_kernel_latency_receipt() -> Result<()> {
    let device = Device::new_metal(0)?;
    let spans = AttentionSpans::default();
    // turbo and large-v3 have the same 20 x 64 attention geometry per layer.
    for queries in [1, 1500] {
        let q = signal((1, queries, 1280), 0.3, &device)?;
        let k = signal((1, 1500, 1280), 0.7, &device)?;
        let v = signal((1, 1500, 1280), 0.9, &device)?;
        let fused = median_ms(&device, || {
            scaled_dot_product_attention(&q, &k, &v, 20, AttentionMask::None, &spans)
        })?;
        let composed = median_ms(&device, || {
            let scores = attention_scores(&q, &k, 20, &spans)?;
            attend(&scores, &v, 20, &spans)
        })?;
        println!(
            "CUT02 latency sdpa q={queries} k=1500 heads=20 fused_ms={fused:.6} composed_ms={composed:.6} ratio={:.3}",
            fused / composed
        );
    }
    for bits in [4, 8] {
        let w = packed(bits, 64, 1280, 1280, &device)?;
        for rows in [1, 1500] {
            let x = signal((1, rows, 1280), 0.3, &device)?;
            let ms = median_ms(&device, || w.matmul(&x, None))?;
            println!("CUT02 latency affine bits={bits} rows={rows} in=1280 out=1280 ms={ms:.6}");
        }
    }
    Ok(())
}
