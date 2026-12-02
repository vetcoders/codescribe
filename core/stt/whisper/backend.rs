//! Execution primitives of the Whisper graph: the exchange boundary between
//! the model and the engine that runs it.
//!
//! `model.rs` owns *what* Whisper computes: layer order, residual adds, layer
//! norms, the encoder's front-end convolutions and both attention caches. This
//! module owns *how* the heavy primitives execute:
//!
//! * [`WhisperLinear`] — every projection (`q/k/v/out_proj`, `fc1`, `fc2`),
//!   dense or MLX affine quantized;
//! * [`WhisperEmbedding`] — the token table and the vocabulary projection tied
//!   to it;
//! * [`scaled_dot_product_attention`] — self- and cross-attention, optionally
//!   causal;
//! * [`attention_with_scores`] — the alignment read, which must also return
//!   the pre-softmax scores.
//!
//! On Metal with half-precision activations the projections and attention run
//! the fused kernels of `metal_kernels.rs` (packed weights decoded in
//! registers, online-softmax attention). On every other device or dtype the
//! same math is composed from Candle tensor ops, operation for operation as the
//! original port computed it, so CPU results are unchanged.
//!
//! # Exchange boundary
//!
//! A native MLX engine (`mlx-c`) replaces this module behind these signatures.
//! Activations cross it as `(batch, rows, n_state)` tensors; attention inputs
//! use the same layout with heads packed in the last dimension and come back
//! as `(batch, q_rows, n_state)`; [`attention_with_scores`] also returns
//! `(batch, heads, q_rows, kv_rows)` `F32` scores. Weights arrive through
//! `candle_nn::VarBuilder`; validated architecture metadata selects dense or
//! affine projections and token tables. The Candle surface `model.rs` still uses
//! directly, and which an MLX engine must provide as well, is: `Tensor`
//! arithmetic (`+`, `broadcast_add`, `narrow`, `gelu`, `contiguous`),
//! `LayerNorm`, the two encoder `Conv1d`s, and `Tensor::zeros` with
//! `slice_set` for the decoder's preallocated K/V cache.

use candle_core::{D, DType, Device, Result, Tensor};
use candle_nn::{Embedding, Linear, Module, VarBuilder};

use crate::whisper_weights::AffineQuantization;

use super::metal_kernels::{AffineWeight, FUSED_HEAD_DIM, FusedAttention};

/// Tracing spans of one attention module. Permanent instrumentation: they are
/// how the fused kernel (`sdpa`) and the composed path (`matmul`, `softmax`)
/// are measured against each other.
#[derive(Debug, Clone)]
pub(crate) struct AttentionSpans {
    sdpa: tracing::Span,
    matmul: tracing::Span,
    softmax: tracing::Span,
}

impl Default for AttentionSpans {
    fn default() -> Self {
        Self {
            sdpa: tracing::span!(tracing::Level::TRACE, "multi-head-attn-sdpa"),
            matmul: tracing::span!(tracing::Level::TRACE, "multi-head-attn-matmul"),
            softmax: tracing::span!(tracing::Level::TRACE, "multi-head-attn-softmax"),
        }
    }
}

/// Which keys each query may attend to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum AttentionMask {
    /// Every key (encoder self-attention, cross-attention).
    None,
    /// Query row `i` sees key `j` only when `j <= i + offset`; `offset` is the
    /// number of positions decoded before the first query row.
    Causal { offset: usize },
}

/// A projection `x · Wᵀ (+ b)`.
#[derive(Debug, Clone)]
pub(crate) enum WhisperLinear {
    Dense(Linear),
    AffineQuantized {
        weight: AffineWeight,
        bias: Option<Tensor>,
    },
}

impl WhisperLinear {
    /// Load `weight` (and `bias` when `with_bias`) under `vb`. Validated
    /// quantization metadata selects packed MLX affine weights, which stay
    /// packed on the device.
    pub(crate) fn load(
        in_dim: usize,
        out_dim: usize,
        with_bias: bool,
        vb: VarBuilder,
        quantization: Option<AffineQuantization>,
    ) -> Result<Self> {
        let bias = if with_bias {
            Some(vb.get(out_dim, "bias")?)
        } else {
            None
        };
        if let Some(format) = quantization {
            let weight = load_affine_weight(in_dim, out_dim, &vb, format)?;
            return Ok(Self::AffineQuantized { weight, bias });
        }
        let weight = vb.get((out_dim, in_dim), "weight")?;
        Ok(Self::Dense(Linear::new(weight, bias)))
    }

    pub(crate) fn forward(&self, x: &Tensor) -> Result<Tensor> {
        match self {
            Self::Dense(linear) => linear.forward(x),
            Self::AffineQuantized { weight, bias } => weight.matmul(x, bias.as_ref()),
        }
    }
}

/// The decoder's token table. Whisper ties the vocabulary projection to it,
/// so the same weights embed ids and produce logits.
#[derive(Debug, Clone)]
pub(crate) enum WhisperEmbedding {
    Dense(Embedding),
    AffineQuantized(AffineWeight),
}

impl WhisperEmbedding {
    pub(crate) fn load(
        vocab: usize,
        n_state: usize,
        vb: VarBuilder,
        quantization: Option<AffineQuantization>,
    ) -> Result<Self> {
        if let Some(format) = quantization {
            return Ok(Self::AffineQuantized(load_affine_weight(
                n_state, vocab, &vb, format,
            )?));
        }
        Ok(Self::Dense(candle_nn::embedding(vocab, n_state, vb)?))
    }

    /// Embed token ids: `ids.shape + [n_state]`.
    pub(crate) fn forward(&self, ids: &Tensor) -> Result<Tensor> {
        match self {
            Self::Dense(embedding) => embedding.forward(ids),
            Self::AffineQuantized(weight) => weight.gather(ids),
        }
    }

    /// Vocabulary logits for hidden states `(batch, rows, n_state)`.
    pub(crate) fn project_logits(&self, x: &Tensor) -> Result<Tensor> {
        match self {
            Self::Dense(embedding) => {
                let w = embedding.embeddings().broadcast_left(x.dim(0)?)?;
                x.matmul(&w.t()?)
            }
            Self::AffineQuantized(weight) => weight.matmul(x, None),
        }
    }

    /// Activation dtype of the decoder.
    pub(crate) fn dtype(&self) -> DType {
        match self {
            Self::Dense(embedding) => embedding.embeddings().dtype(),
            Self::AffineQuantized(weight) => weight.dtype(),
        }
    }
}

/// The packed `weight` (`U32`), `scales` and `biases` under `vb`, read as they
/// are stored: nothing is decoded at load time.
fn load_affine_weight(
    in_dim: usize,
    out_dim: usize,
    vb: &VarBuilder,
    format: AffineQuantization,
) -> Result<AffineWeight> {
    let weight = vb.get_unchecked_dtype("weight", DType::U32)?;
    let scales = vb.get_unchecked_dtype("scales", vb.dtype())?;
    let biases = vb.get_unchecked_dtype("biases", vb.dtype())?;
    AffineWeight::new(weight, scales, biases, in_dim, out_dim, format)
}

/// `softmax(q kᵀ / sqrt(head_dim)) v` for `q (batch, q_rows, n_state)` and
/// `k`, `v (batch, kv_rows, n_state)`, heads packed in the last dimension.
/// Returns `(batch, q_rows, n_state)`.
pub(crate) fn scaled_dot_product_attention(
    q: &Tensor,
    k: &Tensor,
    v: &Tensor,
    n_head: usize,
    mask: AttentionMask,
    spans: &AttentionSpans,
) -> Result<Tensor> {
    if runs_fused(q, k, v, n_head)? {
        let _enter = spans.sdpa.enter();
        let op = FusedAttention {
            n_head,
            scale: (FUSED_HEAD_DIM as f32).powf(-0.5),
            causal_offset: match mask {
                AttentionMask::None => None,
                AttentionMask::Causal { offset } => Some(offset),
            },
        };
        return q.apply_op3_no_bwd(k, v, &op);
    }
    let scores = attention_scores(q, k, n_head, spans)?;
    let scores = match mask {
        AttentionMask::None => scores,
        AttentionMask::Causal { offset } => {
            let rows = q.dim(1)?;
            let keys = k.dim(1)?;
            scores.broadcast_add(&causal_mask(rows, keys, offset, q.device())?)?
        }
    };
    attend(&scores, v, n_head, spans)
}

/// Unmasked attention that also returns the pre-softmax scores
/// `(batch, heads, q_rows, kv_rows)` in `F32` — the read word alignment needs.
/// Always composed, because the scores themselves are the output.
pub(crate) fn attention_with_scores(
    q: &Tensor,
    k: &Tensor,
    v: &Tensor,
    n_head: usize,
    spans: &AttentionSpans,
) -> Result<(Tensor, Tensor)> {
    let scores = attention_scores(q, k, n_head, spans)?;
    let wv = attend(&scores, v, n_head, spans)?;
    Ok((wv, scores))
}

/// The fused kernel serves half-precision Metal operands with 64-wide heads
/// and unit channel stride; everything else is composed.
fn runs_fused(q: &Tensor, k: &Tensor, v: &Tensor, n_head: usize) -> Result<bool> {
    #[cfg(test)]
    if COMPOSED_TEST_ATTENTION.get() {
        return Ok(false);
    }
    let n_state = q.dim(D::Minus1)?;
    Ok(q.device().is_metal()
        && n_head > 0
        && n_state == n_head * FUSED_HEAD_DIM
        && [q, k, v]
            .iter()
            .all(|t| t.dtype() == DType::F16 && t.rank() == 3 && t.stride()[2] == 1))
}

#[cfg(test)]
thread_local! {
    static COMPOSED_TEST_ATTENTION: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Compare the same real model with composed attention in manual GPU tests.
/// The scoped switch exists only in the test binary and resets even on panic.
#[cfg(test)]
pub(crate) fn with_composed_attention<T>(run: impl FnOnce() -> T) -> T {
    struct Restore(bool);
    impl Drop for Restore {
        fn drop(&mut self) {
            COMPOSED_TEST_ATTENTION.set(self.0);
        }
    }
    let _restore = Restore(COMPOSED_TEST_ATTENTION.replace(true));
    run()
}

/// Split the model dimension into heads: `(B, T, D)` → `(B, H, T, D/H)`.
fn split_heads(x: &Tensor, n_head: usize) -> Result<Tensor> {
    let (batch, rows, n_state) = x.dims3()?;
    x.reshape((batch, rows, n_head, n_state / n_head))?
        .transpose(1, 2)
}

/// Pre-softmax scores `(B, H, Tq, Tk)` in `F32`.
///
/// The `(D/H)^-0.25` scale is folded into *both* Q and K before the matmul
/// rather than applied once afterwards — the product is the same `1/sqrt(D/H)`
/// but the intermediate magnitudes stay smaller, which matters in reduced
/// precision.
fn attention_scores(
    q: &Tensor,
    k: &Tensor,
    n_head: usize,
    spans: &AttentionSpans,
) -> Result<Tensor> {
    let n_state = q.dim(D::Minus1)?;
    let scale = ((n_state / n_head) as f64).powf(-0.25);
    let q = (split_heads(q, n_head)? * scale)?;
    let k = (split_heads(k, n_head)?.transpose(2, 3)? * scale)?;
    let _enter = spans.matmul.enter();
    q.matmul(&k)?.to_dtype(DType::F32)
}

/// Softmax over keys and the weighted sum of values, back to `(B, Tq, D)`.
fn attend(scores: &Tensor, v: &Tensor, n_head: usize, spans: &AttentionSpans) -> Result<Tensor> {
    let v = split_heads(v, n_head)?.contiguous()?;
    let w = {
        let _enter = spans.softmax.enter();
        candle_nn::ops::softmax_last_dim(scores)?.to_dtype(v.dtype())?
    };
    let wv = {
        let _enter = spans.matmul.enter();
        w.matmul(&v)?
    };
    wv.transpose(1, 2)?.flatten_from(2)
}

/// Additive causal mask `(rows, keys)`: `-inf` where key `j > i + offset`.
fn causal_mask(rows: usize, keys: usize, offset: usize, device: &Device) -> Result<Tensor> {
    let mask: Vec<f32> = (0..rows)
        .flat_map(|i| {
            (0..keys).map(move |j| {
                if j > i + offset {
                    f32::NEG_INFINITY
                } else {
                    0.0
                }
            })
        })
        .collect();
    Tensor::from_vec(mask, (rows, keys), device)
}

#[cfg(test)]
#[path = "backend_tests.rs"]
mod tests;
