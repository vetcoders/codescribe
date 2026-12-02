//! Whisper encoder/decoder layers — a local port of the reference implementation.
//!
//! The hyperparameters still come from upstream (`candle_transformers::models::
//! whisper::Config`) so HuggingFace checkpoints parse unchanged; only the layers
//! and the forward path live here. That split is what the port buys: every
//! `forward` carries a `flush_kv_cache` flag down to the attention blocks, so the
//! streaming decoder can invalidate cross-attention state when it moves to a new
//! audio window instead of rebuilding the whole model.
//!
//! Projections, the token table and attention execute through `backend.rs`,
//! which decides how each primitive runs (fused Metal kernels for half
//! precision, MLX affine packed weights kept packed). This file owns the graph:
//! layer order, residuals, norms and the attention caches.
//!
//! Each struct keeps a permalink to the corresponding block in OpenAI's
//! `whisper/model.py`; those comments are the reference for layer shapes and
//! weight names, and should survive any refactor here.
//!
//! Weights are named for the HuggingFace Transformers layout (`q_proj`, `fc1`,
//! `embed_positions.weight`, …), not OpenAI's original checkpoint names.

use crate::whisper_weights::AffineQuantization;
use candle_core::{D, DType, Device, IndexOp, Result, Tensor};
use candle_nn::{Conv1d, Conv1dConfig, LayerNorm, Module, VarBuilder};
use candle_transformers::models::whisper::Config;

use super::backend::{self, AttentionMask, AttentionSpans, WhisperEmbedding, WhisperLinear};

/// Load one of the encoder's two front-end convolutions from `vb`.
fn conv1d(
    in_channels: usize,
    out_channels: usize,
    kernel_size: usize,
    config: Conv1dConfig,
    vb: VarBuilder,
) -> Result<Conv1d> {
    let weight = vb.get((out_channels, in_channels, kernel_size), "weight")?;
    let bias = vb.get(out_channels, "bias")?;
    Ok(Conv1d::new(weight, Some(bias), config))
}

/// Load a layer norm at Whisper's fixed `1e-5` epsilon.
fn layer_norm(size: usize, vb: VarBuilder) -> Result<LayerNorm> {
    let weight = vb.get(size, "weight")?;
    let bias = vb.get(size, "bias")?;
    Ok(LayerNorm::new(weight, bias, 1e-5))
}

/// Decoder self-attention K/V rows for every position of the current decode,
/// written in place into storage allocated once.
///
/// The two buffers are `(batch, capacity, n_state)` with `capacity =
/// max_target_positions`. Each step writes its new rows at `len` with
/// `slice_set` and attention reads `narrow(1, 0, len)` views of the same
/// storage, so a decode step allocates no K/V memory. [`Self::reset`] starts a
/// new decode by rewinding `len`; the storage is reallocated only when the
/// batch, width, dtype or device of the incoming rows changes.
#[derive(Debug)]
struct KvCache {
    buffers: Option<(Tensor, Tensor)>,
    len: usize,
    capacity: usize,
}

impl Clone for KvCache {
    fn clone(&self) -> Self {
        Self::new(self.capacity)
    }
}

impl KvCache {
    fn new(capacity: usize) -> Self {
        Self {
            buffers: None,
            len: 0,
            capacity,
        }
    }

    /// Positions written for the current decode.
    fn len(&self) -> usize {
        self.len
    }

    /// Forget the current decode; the storage stays for the next one.
    fn reset(&mut self) {
        self.len = 0;
    }

    /// Write `k`, `v` `(batch, rows, n_state)` after the rows already held and
    /// return views over everything written for this decode.
    fn append(&mut self, k: &Tensor, v: &Tensor) -> Result<(Tensor, Tensor)> {
        let (batch, rows, n_state) = k.dims3()?;
        if v.dims() != k.dims() || v.dtype() != k.dtype() {
            candle_core::bail!(
                "decoder K/V rows disagree: k {:?} {:?}, v {:?} {:?}",
                k.dims(),
                k.dtype(),
                v.dims(),
                v.dtype()
            );
        }
        let fits = self.buffers.as_ref().is_some_and(|(keys, _)| {
            keys.dims() == [batch, self.capacity, n_state]
                && keys.dtype() == k.dtype()
                && keys.device().same_device(k.device())
        });
        if !fits {
            if self.len != 0 {
                candle_core::bail!(
                    "decoder K/V rows changed shape or dtype in the middle of a decode"
                );
            }
            // Two allocations: K and V must not share storage.
            let shape = (batch, self.capacity, n_state);
            self.buffers = Some((
                Tensor::zeros(shape, k.dtype(), k.device())?,
                Tensor::zeros(shape, k.dtype(), k.device())?,
            ));
        }
        let end = self
            .len
            .checked_add(rows)
            .ok_or_else(|| candle_core::Error::Msg("decoder K/V length overflow".into()))?;
        if end > self.capacity {
            candle_core::bail!(
                "decoder context of {} positions exceeded ({} held, {rows} new)",
                self.capacity,
                self.len
            );
        }
        let Some((keys, values)) = &self.buffers else {
            candle_core::bail!("decoder K/V storage is missing");
        };
        keys.slice_set(&k.contiguous()?, 1, self.len)?;
        values.slice_set(&v.contiguous()?, 1, self.len)?;
        self.len = end;
        Ok((keys.narrow(1, 0, self.len)?, values.narrow(1, 0, self.len)?))
    }
}

/// Multi-head attention serving both self- and cross-attention.
///
/// Cross-attention caches the fixed audio projection in `kv_cache`.
/// Incremental decoder self-attention writes new token projections into the
/// preallocated `self_kv`. Encoder and alignment passes use the full sequence
/// without caching. Both caches are cleared when a new audio window starts.
///
/// The `tracing` spans are permanent instrumentation: they are how the fused
/// kernel and the composed softmax/matmul path are measured.
// https://github.com/openai/whisper/blob/f572f2161ba831bae131364c3bffdead7af6d210/whisper/model.py#L62
#[derive(Debug, Clone)]
pub struct MultiHeadAttention {
    query: WhisperLinear,
    key: WhisperLinear,
    value: WhisperLinear,
    out: WhisperLinear,
    n_head: usize,
    span: tracing::Span,
    spans: AttentionSpans,
    kv_cache: Option<(Tensor, Tensor)>,
    self_kv: KvCache,
}

impl MultiHeadAttention {
    /// Load the four projections (`q/k/v/out_proj`) for one attention module.
    /// The key projection is the only one trained without a bias.
    /// `kv_capacity` is the decoder context the self-attention cache can hold
    /// (`0` for modules that never decode incrementally). Starts with empty
    /// caches.
    pub fn load(
        n_state: usize,
        n_head: usize,
        kv_capacity: usize,
        vb: VarBuilder,
        quantization: Option<AffineQuantization>,
    ) -> Result<Self> {
        let span = tracing::span!(tracing::Level::TRACE, "multi-head-attn");
        let query = WhisperLinear::load(n_state, n_state, true, vb.pp("q_proj"), quantization)?;
        let value = WhisperLinear::load(n_state, n_state, true, vb.pp("v_proj"), quantization)?;
        let key = WhisperLinear::load(n_state, n_state, false, vb.pp("k_proj"), quantization)?;
        let out = WhisperLinear::load(n_state, n_state, true, vb.pp("out_proj"), quantization)?;
        Ok(Self {
            query,
            key,
            value,
            out,
            n_head,
            span,
            spans: AttentionSpans::default(),
            kv_cache: None,
            self_kv: KvCache::new(kv_capacity),
        })
    }

    /// Attend over `x`, cross-attending to `xa` when the caller supplies encoder
    /// output.
    ///
    /// `xa: None` is self-attention — K/V are always recomputed and `flush_cache`
    /// is irrelevant. `xa: Some(..)` is cross-attention, where K/V are cached on
    /// first use; `flush_cache` drops that cache so a new audio window is not
    /// decoded against the previous window's encoder state.
    fn forward(
        &mut self,
        x: &Tensor,
        xa: Option<&Tensor>,
        mask: AttentionMask,
        flush_cache: bool,
    ) -> Result<Tensor> {
        let _enter = self.span.clone().entered();
        if flush_cache {
            self.reset_kv_cache();
        }
        let q = self.query.forward(x)?;
        let (k, v) = match xa {
            None => (self.key.forward(x)?, self.value.forward(x)?),
            Some(xa) => self.cross_kv(xa, flush_cache)?,
        };
        let wv = backend::scaled_dot_product_attention(&q, &k, &v, self.n_head, mask, &self.spans)?;
        self.out.forward(&wv)
    }

    /// Decoder self-attention for the rows at positions `offset..`.
    ///
    /// `offset == 0` starts a new decode (new window, temperature retry, tail
    /// pass): the cache is rewound before the rows are written, so nothing of
    /// a previous attempt is attended to. Any other offset must equal the rows
    /// already cached.
    fn forward_incremental(&mut self, x: &Tensor, offset: usize) -> Result<Tensor> {
        let _enter = self.span.clone().entered();
        let q = self.query.forward(x)?;
        let k = self.key.forward(x)?;
        let v = self.value.forward(x)?;
        if offset == 0 {
            self.self_kv.reset();
        }
        if self.self_kv.len() != offset {
            candle_core::bail!(
                "decoder self-attention holds {} positions, the step starts at {offset}",
                self.self_kv.len()
            );
        }
        let (k, v) = self.self_kv.append(&k, &v)?;
        let wv = backend::scaled_dot_product_attention(
            &q,
            &k,
            &v,
            self.n_head,
            AttentionMask::Causal { offset },
            &self.spans,
        )?;
        self.out.forward(&wv)
    }

    /// The encoder projection for cross-attention, computed once per audio
    /// window. `flush_cache` drops the cached projection first.
    fn cross_kv(&mut self, xa: &Tensor, flush_cache: bool) -> Result<(Tensor, Tensor)> {
        if flush_cache {
            self.kv_cache = None;
        }
        if let Some((k, v)) = &self.kv_cache {
            return Ok((k.clone(), v.clone()));
        }
        let k = self.key.forward(xa)?;
        let v = self.value.forward(xa)?;
        self.kv_cache = Some((k.clone(), v.clone()));
        Ok((k, v))
    }

    /// Cross-attention output plus pre-softmax QK `(batch, heads, tokens, frames)`.
    ///
    /// Q, K, the folded scale, softmax and the output projection are the same
    /// operations as [`Self::forward`] for `xa: Some`. File decoding does not
    /// call this; word alignment does, on the tail path only.
    fn forward_cross_qk(
        &mut self,
        x: &Tensor,
        xa: &Tensor,
        flush_cache: bool,
    ) -> Result<(Tensor, Tensor)> {
        let q = self.query.forward(x)?;
        let (k, v) = self.cross_kv(xa, flush_cache)?;
        let (wv, qk) = backend::attention_with_scores(&q, &k, &v, self.n_head, &self.spans)?;
        let out = self.out.forward(&wv)?;
        Ok((out, qk))
    }

    /// Drop the cached cross-attention K/V and rewind the self-attention cache.
    fn reset_kv_cache(&mut self) {
        self.kv_cache = None;
        self.self_kv.reset();
    }
}

/// One transformer block: pre-norm self-attention, optional cross-attention,
/// then a GELU MLP — each stage added residually.
///
/// `cross_attn` is `Some` only in decoder blocks; encoder blocks are built with
/// `ca: false` and never see encoder output.
// https://github.com/openai/whisper/blob/f572f2161ba831bae131364c3bffdead7af6d210/whisper/model.py#L111
#[derive(Debug, Clone)]
struct ResidualAttentionBlock {
    attn: MultiHeadAttention,
    attn_ln: LayerNorm,
    cross_attn: Option<(MultiHeadAttention, LayerNorm)>,
    mlp_linear1: WhisperLinear,
    mlp_linear2: WhisperLinear,
    mlp_ln: LayerNorm,
    span: tracing::Span,
}

impl ResidualAttentionBlock {
    /// Load one block. `ca` requests the cross-attention sub-layer (decoder only);
    /// the MLP hidden size is Whisper's fixed `4 * n_state`. `kv_capacity` sizes
    /// the self-attention cache (decoder context, `0` in the encoder).
    fn load(
        n_state: usize,
        n_head: usize,
        ca: bool,
        kv_capacity: usize,
        vb: VarBuilder,
        quantization: Option<AffineQuantization>,
    ) -> Result<Self> {
        let span = tracing::span!(tracing::Level::TRACE, "residual-attn");
        let attn = MultiHeadAttention::load(
            n_state,
            n_head,
            kv_capacity,
            vb.pp("self_attn"),
            quantization,
        )?;
        let attn_ln = layer_norm(n_state, vb.pp("self_attn_layer_norm"))?;
        let cross_attn = if ca {
            let cross_attn =
                MultiHeadAttention::load(n_state, n_head, 0, vb.pp("encoder_attn"), quantization)?;
            let cross_attn_ln = layer_norm(n_state, vb.pp("encoder_attn_layer_norm"))?;
            Some((cross_attn, cross_attn_ln))
        } else {
            None
        };
        let n_mlp = n_state * 4;
        let mlp_linear1 = WhisperLinear::load(n_state, n_mlp, true, vb.pp("fc1"), quantization)?;
        let mlp_linear2 = WhisperLinear::load(n_mlp, n_state, true, vb.pp("fc2"), quantization)?;
        let mlp_ln = layer_norm(n_state, vb.pp("final_layer_norm"))?;
        Ok(Self {
            attn,
            attn_ln,
            cross_attn,
            mlp_linear1,
            mlp_linear2,
            mlp_ln,
            span,
        })
    }

    /// The GELU MLP sub-layer, added residually.
    fn mlp(&self, x: &Tensor) -> Result<Tensor> {
        let hidden = self.mlp_linear1.forward(&self.mlp_ln.forward(x)?)?.gelu()?;
        x + self.mlp_linear2.forward(&hidden)?
    }

    /// Run the block. `xa` is the encoder output (ignored when this block has no
    /// cross-attention); `flush_kv_cache` is forwarded to the cross-attention
    /// module so a new audio window starts from a clean cache.
    fn forward(
        &mut self,
        x: &Tensor,
        xa: Option<&Tensor>,
        mask: AttentionMask,
        flush_kv_cache: bool,
    ) -> Result<Tensor> {
        let _enter = self.span.clone().entered();
        let attn = self
            .attn
            .forward(&self.attn_ln.forward(x)?, None, mask, flush_kv_cache)?;
        let mut x = (x + attn)?;
        if let Some((attn, ln)) = &mut self.cross_attn {
            x = (&x + attn.forward(&ln.forward(&x)?, xa, AttentionMask::None, flush_kv_cache)?)?;
        }
        self.mlp(&x)
    }

    fn forward_incremental(&mut self, x: &Tensor, xa: &Tensor, offset: usize) -> Result<Tensor> {
        let _enter = self.span.clone().entered();
        let attn = self
            .attn
            .forward_incremental(&self.attn_ln.forward(x)?, offset)?;
        let mut x = (x + attn)?;
        if let Some((attn, ln)) = &mut self.cross_attn {
            x = (&x + attn.forward(&ln.forward(&x)?, Some(xa), AttentionMask::None, false)?)?;
        }
        self.mlp(&x)
    }

    /// Same block as [`Self::forward`], also returning pre-softmax cross-attention
    /// for `heads` (indexes into this layer). `heads` empty still runs the block
    /// so later layers see the real hidden state.
    fn forward_capturing_heads(
        &mut self,
        x: &Tensor,
        xa: &Tensor,
        mask: AttentionMask,
        flush_kv_cache: bool,
        heads: &[usize],
    ) -> Result<(Tensor, Vec<Vec<Vec<f32>>>)> {
        let _enter = self.span.clone().entered();
        let attn = self
            .attn
            .forward(&self.attn_ln.forward(x)?, None, mask, flush_kv_cache)?;
        let mut x = (x + attn)?;
        let mut captured = Vec::new();
        if let Some((attn, ln)) = &mut self.cross_attn {
            let (cross, qk) = attn.forward_cross_qk(&ln.forward(&x)?, xa, flush_kv_cache)?;
            if !heads.is_empty() {
                captured = cross_attention_heads(&qk, heads)?;
            }
            x = (&x + cross)?;
        }
        Ok((self.mlp(&x)?, captured))
    }

    /// Clear both attention caches in this block.
    fn reset_kv_cache(&mut self) {
        self.attn.reset_kv_cache();
        if let Some((attn, _)) = &mut self.cross_attn {
            attn.reset_kv_cache();
        }
    }
}

/// Build Whisper's fixed sinusoidal positional table, `(length, channels)`.
///
/// The encoder's positions are not learned weights — they are regenerated here at
/// load time, which is why no `embed_positions` tensor is read for the encoder
/// (the decoder, by contrast, does load a trained table).
fn sinusoids(length: usize, channels: usize, device: &Device) -> Result<Tensor> {
    let max_timescale = 10000f32;
    let log_timescale_increment = max_timescale.ln() / (channels / 2 - 1) as f32;
    let inv_timescales: Vec<_> = (0..channels / 2)
        .map(|i| (i as f32 * (-log_timescale_increment)).exp())
        .collect();
    let inv_timescales = Tensor::new(inv_timescales.as_slice(), device)?.unsqueeze(0)?;
    let arange = Tensor::arange(0, length as u32, device)?
        .to_dtype(DType::F32)?
        .unsqueeze(1)?;
    let sh = (length, channels / 2);
    let scaled_time = (arange.broadcast_as(sh)? * inv_timescales.broadcast_as(sh)?)?;
    let sincos = Tensor::cat(&[scaled_time.sin()?, scaled_time.cos()?], 1)?;
    Ok(sincos)
}

/// Audio encoder: two strided convolutions over the mel spectrogram, then a
/// stack of self-attention blocks.
///
/// `conv2` has stride 2, so the encoder emits one frame per two mel frames —
/// the 2× downsampling that makes the 30-second window fit `max_source_positions`.
// https://github.com/openai/whisper/blob/f572f2161ba831bae131364c3bffdead7af6d210/whisper/model.py#L143
#[derive(Debug, Clone)]
pub struct AudioEncoder {
    conv1: Conv1d,
    conv2: Conv1d,
    positional_embedding: Tensor,
    blocks: Vec<ResidualAttentionBlock>,
    ln_post: LayerNorm,
    span: tracing::Span,
    conv1_span: tracing::Span,
    conv2_span: tracing::Span,
}

impl AudioEncoder {
    /// Load the convolutions, the generated positional table, and
    /// `cfg.encoder_layers` cross-attention-free blocks.
    pub fn load(
        vb: VarBuilder,
        cfg: &Config,
        quantization: Option<AffineQuantization>,
    ) -> Result<Self> {
        let span = tracing::span!(tracing::Level::TRACE, "audio-encoder");
        let conv1_span = tracing::span!(tracing::Level::TRACE, "conv1");
        let conv2_span = tracing::span!(tracing::Level::TRACE, "conv2");
        let n_state = cfg.d_model;
        let n_head = cfg.encoder_attention_heads;
        let n_ctx = cfg.max_source_positions;
        let cfg1 = Conv1dConfig {
            padding: 1,
            stride: 1,
            groups: 1,
            dilation: 1,
            cudnn_fwd_algo: None,
        };
        let cfg2 = Conv1dConfig {
            padding: 1,
            stride: 2,
            groups: 1,
            dilation: 1,
            cudnn_fwd_algo: None,
        };
        let conv1 = conv1d(cfg.num_mel_bins, n_state, 3, cfg1, vb.pp("conv1"))?;
        let conv2 = conv1d(n_state, n_state, 3, cfg2, vb.pp("conv2"))?;
        let positional_embedding = sinusoids(n_ctx, n_state, vb.device())?.to_dtype(vb.dtype())?;
        let blocks = (0..cfg.encoder_layers)
            .map(|i| {
                ResidualAttentionBlock::load(
                    n_state,
                    n_head,
                    false,
                    0,
                    vb.pp(format!("layers.{i}")),
                    quantization,
                )
            })
            .collect::<Result<Vec<_>>>()?;
        let ln_post = layer_norm(n_state, vb.pp("layer_norm"))?;
        Ok(Self {
            conv1,
            conv2,
            positional_embedding,
            blocks,
            ln_post,
            conv1_span,
            conv2_span,
            span,
        })
    }

    /// Encode a mel spectrogram into the audio embedding the decoder cross-attends
    /// to.
    ///
    /// Sequences longer than the positional table are truncated rather than
    /// rejected: `seq_len` is clamped to `positional_embedding.dim(0)` and the
    /// input narrowed to match, so an over-long mel window loses its tail instead
    /// of failing the broadcast add.
    pub fn forward(&mut self, x: &Tensor, flush_kv_cache: bool) -> Result<Tensor> {
        let _enter = self.span.clone().entered();
        let x = {
            let _enter = self.conv1_span.enter();
            self.conv1.forward(x)?.gelu()?
        };
        let x = {
            let _enter = self.conv2_span.enter();
            self.conv2.forward(&x)?.gelu()?
        };
        let x = x.transpose(1, 2)?;
        let (_bsize, seq_len, _hidden) = x.dims3()?;
        let max_pos = self.positional_embedding.dim(0)?;
        let seq_len = seq_len.min(max_pos);
        let x = x.narrow(1, 0, seq_len)?;
        let positional_embedding = self.positional_embedding.narrow(0, 0, seq_len)?;
        let mut x = x.broadcast_add(&positional_embedding)?;
        for block in self.blocks.iter_mut() {
            x = block.forward(&x, None, AttentionMask::None, flush_kv_cache)?
        }
        let x = self.ln_post.forward(&x)?;
        Ok(x)
    }
}

/// Autoregressive text decoder over the encoder's audio embedding.
///
/// Self-attention is causal: query position `i` sees token positions `<= i`.
/// Unlike the encoder, the positional table here is a **trained** tensor read
/// from the checkpoint.
// https://github.com/openai/whisper/blob/f572f2161ba831bae131364c3bffdead7af6d210/whisper/model.py#L176
#[derive(Debug)]
pub struct TextDecoder {
    token_embedding: WhisperEmbedding,
    positional_embedding: Tensor,
    blocks: Vec<ResidualAttentionBlock>,
    ln: LayerNorm,
    span: tracing::Span,
    span_final: tracing::Span,
    cached_token_count: usize,
}

impl Clone for TextDecoder {
    fn clone(&self) -> Self {
        let mut decoder = Self {
            token_embedding: self.token_embedding.clone(),
            positional_embedding: self.positional_embedding.clone(),
            blocks: self.blocks.clone(),
            ln: self.ln.clone(),
            span: self.span.clone(),
            span_final: self.span_final.clone(),
            cached_token_count: 0,
        };
        decoder.reset_kv_cache();
        decoder
    }
}

impl TextDecoder {
    /// Load the token/positional embeddings and `cfg.decoder_layers`
    /// cross-attending blocks whose self-attention caches hold the full
    /// `max_target_positions` context.
    pub fn load(
        vb: VarBuilder,
        cfg: &Config,
        quantization: Option<AffineQuantization>,
    ) -> Result<Self> {
        let span = tracing::span!(tracing::Level::TRACE, "text-decoder");
        let span_final = tracing::span!(tracing::Level::TRACE, "text-decoder-final");
        let n_state = cfg.d_model;
        let n_head = cfg.decoder_attention_heads;
        let n_ctx = cfg.max_target_positions;
        let token_embedding =
            WhisperEmbedding::load(cfg.vocab_size, n_state, vb.pp("embed_tokens"), quantization)?;
        let positional_embedding = vb.get((n_ctx, n_state), "embed_positions.weight")?;
        let blocks = (0..cfg.decoder_layers)
            .map(|i| {
                ResidualAttentionBlock::load(
                    n_state,
                    n_head,
                    true,
                    n_ctx,
                    vb.pp(format!("layers.{i}")),
                    quantization,
                )
            })
            .collect::<Result<Vec<_>>>()?;
        let ln = layer_norm(n_state, vb.pp("layer_norm"))?;
        Ok(Self {
            token_embedding,
            positional_embedding,
            blocks,
            ln,
            span,
            span_final,
            cached_token_count: 0,
        })
    }

    /// Activation dtype of the decoder (and of the whole model).
    pub fn dtype(&self) -> DType {
        self.token_embedding.dtype()
    }

    /// Prefill once per audio window, then process only the newly appended
    /// token. Project only the last hidden position onto the vocabulary.
    pub fn next_token_logits(
        &mut self,
        tokens: &Tensor,
        xa: &Tensor,
        new_window: bool,
    ) -> Result<Tensor> {
        if new_window {
            self.reset_kv_cache();
        }
        let _enter = self.span.clone().entered();
        let total = tokens.dim(1)?;
        if total == 0 || (self.cached_token_count > 0 && total != self.cached_token_count + 1) {
            candle_core::bail!("decoder token prefix must extend the current window by one token");
        }
        let offset = self.cached_token_count;
        let new_tokens = tokens.narrow(1, offset, total - offset)?;
        let embedding = self.token_embedding.forward(&new_tokens)?;
        let positions = self
            .positional_embedding
            .narrow(0, offset, total - offset)?;
        let mut hidden = embedding.broadcast_add(&positions)?;
        for block in self.blocks.iter_mut() {
            hidden = block.forward_incremental(&hidden, xa, offset)?;
        }
        hidden = self.ln.forward(&hidden)?;
        self.cached_token_count = total;
        let last = hidden.narrow(1, hidden.dim(1)? - 1, 1)?.contiguous()?;
        self.final_linear(&last)?.squeeze(1)?.to_dtype(DType::F32)
    }

    /// Run the token prefix `x` against the encoder output `xa`, returning hidden
    /// states — call [`TextDecoder::final_linear`] to turn them into logits.
    #[cfg(test)]
    pub fn forward(&mut self, x: &Tensor, xa: &Tensor, flush_kv_cache: bool) -> Result<Tensor> {
        if flush_kv_cache {
            self.reset_kv_cache();
        }
        let _enter = self.span.clone().entered();
        let last = x.dim(D::Minus1)?;
        let token_embedding = self.token_embedding.forward(x)?;
        let positional_embedding = self.positional_embedding.narrow(0, 0, last)?;
        let mut x = token_embedding.broadcast_add(&positional_embedding)?;
        for block in self.blocks.iter_mut() {
            x = block.forward(
                &x,
                Some(xa),
                AttentionMask::Causal { offset: 0 },
                flush_kv_cache,
            )?;
        }
        self.ln.forward(&x)
    }

    /// One full-sequence decoder pass that records pre-softmax cross-attention
    /// for `heads` `(layer, head)`.
    ///
    /// Layers that are not alignment heads use [`ResidualAttentionBlock::forward`]
    /// unchanged. Alignment layers add the QK read and the same residual output.
    fn alignment_qk(
        &mut self,
        tokens: &Tensor,
        xa: &Tensor,
        heads: &[(usize, usize)],
    ) -> Result<Vec<Vec<Vec<f32>>>> {
        self.reset_kv_cache();
        let causal = AttentionMask::Causal { offset: 0 };
        let last = tokens.dim(D::Minus1)?;
        let token_embedding = self.token_embedding.forward(tokens)?;
        let positional_embedding = self.positional_embedding.narrow(0, 0, last)?;
        let mut x = token_embedding.broadcast_add(&positional_embedding)?;
        let mut found = vec![None; heads.len()];
        for (layer, block) in self.blocks.iter_mut().enumerate() {
            let selected = heads
                .iter()
                .enumerate()
                .filter(|(_, (head_layer, _))| *head_layer == layer)
                .map(|(slot, (_, head))| (slot, *head))
                .collect::<Vec<_>>();
            if selected.is_empty() {
                x = block.forward(&x, Some(xa), causal, true)?;
                continue;
            }
            let head_ids = selected.iter().map(|(_, head)| *head).collect::<Vec<_>>();
            let (next, captured) =
                block.forward_capturing_heads(&x, xa, causal, true, &head_ids)?;
            x = next;
            for ((slot, _), matrix) in selected.iter().zip(captured) {
                found[*slot] = Some(matrix);
            }
        }
        let _ = self.ln.forward(&x)?;
        found
            .into_iter()
            .enumerate()
            .map(|(index, matrix)| {
                matrix.ok_or_else(|| {
                    candle_core::Error::Msg(format!(
                        "alignment head {} was not produced by the decoder",
                        index
                    ))
                })
            })
            .collect()
    }

    /// Project hidden states to vocabulary logits.
    ///
    /// Whisper ties the output projection to the token embedding matrix, so this
    /// reuses those weights instead of holding a separate head.
    pub fn final_linear(&self, x: &Tensor) -> Result<Tensor> {
        let _enter = self.span_final.enter();
        self.token_embedding.project_logits(x)
    }

    /// Clear every decoder block's attention cache.
    pub fn reset_kv_cache(&mut self) {
        self.cached_token_count = 0;
        for block in self.blocks.iter_mut() {
            block.reset_kv_cache();
        }
    }
}

/// The full model: audio encoder plus text decoder.
///
/// Both halves are public because the streaming path encodes an audio window
/// once and then drives the decoder across many steps against that one embedding.
// https://github.com/openai/whisper/blob/f572f2161ba831bae131364c3bffdead7af6d210/whisper/model.py#L221
#[derive(Debug, Clone)]
pub struct Whisper {
    pub encoder: AudioEncoder,
    pub decoder: TextDecoder,
}

impl Whisper {
    /// Load both halves from a checkpoint rooted at `model.encoder` / `model.decoder`.
    pub fn load(
        vb: &VarBuilder,
        config: Config,
        quantization: Option<AffineQuantization>,
    ) -> Result<Self> {
        let encoder = AudioEncoder::load(vb.pp("model.encoder"), &config, quantization)?;
        let decoder = TextDecoder::load(vb.pp("model.decoder"), &config, quantization)?;
        Ok(Self { encoder, decoder })
    }

    /// Clear every attention cache in the model — the reset the streaming path
    /// performs before decoding a fresh audio window.
    pub fn reset_kv_cache(&mut self) {
        self.encoder
            .blocks
            .iter_mut()
            .for_each(|b| b.reset_kv_cache());
        self.decoder.reset_kv_cache();
    }

    /// Pre-softmax cross-attention for the checkpoint's alignment heads.
    ///
    /// `heads` entries are `(decoder_layer, head)`. Each returned matrix is
    /// `[token, encoder_frame]` for one head, in the same order.
    pub(crate) fn alignment_qk(
        &mut self,
        tokens: &Tensor,
        xa: &Tensor,
        heads: &[(usize, usize)],
    ) -> Result<Vec<Vec<Vec<f32>>>> {
        self.decoder.alignment_qk(tokens, xa, heads)
    }
}

/// Slice pre-softmax QK `(batch, heads, tokens, frames)` down to requested heads.
fn cross_attention_heads(qk: &Tensor, heads: &[usize]) -> Result<Vec<Vec<Vec<f32>>>> {
    let mut captured = Vec::with_capacity(heads.len());
    for head in heads {
        let matrix = qk.i((0, *head, .., ..))?.contiguous()?.to_vec2::<f32>()?;
        captured.push(matrix);
    }
    Ok(captured)
}

#[cfg(test)]
mod incremental_decode_tests {
    use super::*;
    use candle_nn::VarMap;

    fn decoder(device: &Device, dtype: DType) -> Result<TextDecoder> {
        decoder_width(device, dtype, 8)
    }

    fn decoder_width(device: &Device, dtype: DType, width: usize) -> Result<TextDecoder> {
        let cfg = Config {
            num_mel_bins: 4,
            max_source_positions: 12,
            d_model: width,
            encoder_attention_heads: 2,
            encoder_layers: 2,
            vocab_size: 17,
            max_target_positions: 32,
            decoder_attention_heads: 2,
            decoder_layers: 2,
            suppress_tokens: Vec::new(),
        };
        let vars = VarMap::new();
        let decoder = TextDecoder::load(VarBuilder::from_varmap(&vars, dtype, device), &cfg, None)?;
        // Nonzero deterministic parameters make stale audio and wrong positions
        // observable. Zero weights would let every cache mistake pass.
        for (name, var) in vars.data().lock().unwrap().iter() {
            let seed = name.bytes().map(usize::from).sum::<usize>();
            let values: Vec<f32> = (0..var.elem_count())
                .map(|i| {
                    let wave = ((i + seed) as f32 * 0.137).sin();
                    if name.contains("layer_norm") && name.ends_with("weight") {
                        1.0 + wave * 0.1
                    } else {
                        wave * 0.2 * (8.0 / width as f32).sqrt()
                    }
                })
                .collect();
            var.set(&Tensor::from_vec(values, var.shape(), device)?.to_dtype(dtype)?)?;
        }
        Ok(decoder)
    }

    fn audio(device: &Device, dtype: DType, phase: f32) -> Result<Tensor> {
        let values: Vec<f32> = (0..40).map(|i| (i as f32 * 0.31 + phase).sin()).collect();
        Tensor::from_vec(values, (1, 5, 8), device)?.to_dtype(dtype)
    }

    fn tokens(device: &Device, length: usize) -> Result<Tensor> {
        let ids: Vec<u32> = (0..length).map(|i| ((i * 3 + 1) % 17) as u32).collect();
        Tensor::new(ids.as_slice(), device)?.unsqueeze(0)
    }

    fn reference(decoder: &mut TextDecoder, tokens: &Tensor, audio: &Tensor) -> Result<Tensor> {
        let hidden = decoder.forward(tokens, audio, true)?;
        decoder
            .final_linear(&hidden)?
            .i((.., tokens.dim(1)? - 1, ..))?
            .to_dtype(DType::F32)
    }

    fn assert_logits(actual: &Tensor, expected: &Tensor, tolerance: f32) -> Result<()> {
        assert_eq!(actual.dims(), expected.dims());
        let a = actual.flatten_all()?.to_vec1::<f32>()?;
        let b = expected.flatten_all()?.to_vec1::<f32>()?;
        let max_error = a
            .iter()
            .zip(&b)
            .map(|(a, b)| (a - b).abs())
            .fold(0.0, f32::max);
        assert!(
            max_error <= tolerance,
            "logits differ by {max_error}, allowed {tolerance}"
        );
        let argmax = |v: &[f32]| {
            v.iter()
                .enumerate()
                .max_by(|a, b| a.1.total_cmp(b.1))
                .unwrap()
                .0
        };
        assert_eq!(argmax(&a), argmax(&b), "next token must be unchanged");
        Ok(())
    }

    fn compare_decode(device: &Device, dtype: DType, tolerance: f32) -> Result<()> {
        let mut cached = decoder(device, dtype)?;
        let mut full = decoder(device, dtype)?;
        let audio = audio(device, dtype, 0.0)?;
        let mut cross_ids = Vec::new();
        for length in 3..11 {
            let prefix = tokens(device, length)?;
            let actual = cached.next_token_logits(&prefix, &audio, length == 3)?;
            assert_logits(&actual, &reference(&mut full, &prefix, &audio)?, tolerance)?;
            assert_eq!(actual.dims(), &[1, 17]);
            for (layer, block) in cached.blocks.iter().enumerate() {
                assert_eq!(block.attn.self_kv.len(), length);
                let cross_id = block
                    .cross_attn
                    .as_ref()
                    .unwrap()
                    .0
                    .kv_cache
                    .as_ref()
                    .unwrap()
                    .0
                    .id();
                if length == 3 {
                    cross_ids.push(cross_id);
                } else {
                    assert_eq!(cross_ids[layer], cross_id, "audio K/V must be reused");
                }
            }
        }
        Ok(())
    }

    #[test]
    fn incremental_logits_match_full_prefix_with_prompt_and_reuse_audio() -> Result<()> {
        compare_decode(&Device::Cpu, DType::F32, 1e-5)
    }

    #[test]
    fn new_window_discards_old_audio_and_token_positions() -> Result<()> {
        let device = Device::Cpu;
        let mut cached = decoder(&device, DType::F32)?;
        let old_audio = audio(&device, DType::F32, 0.0)?;
        let new_audio = audio(&device, DType::F32, 2.0)?;
        cached.next_token_logits(&tokens(&device, 6)?, &old_audio, true)?;
        let prefix = tokens(&device, 2)?;
        let actual = cached.next_token_logits(&prefix, &new_audio, true)?;
        let mut full = decoder(&device, DType::F32)?;
        let expected = reference(&mut full, &prefix, &new_audio)?;
        assert_logits(&actual, &expected, 1e-5)?;
        let stale = reference(&mut full, &prefix, &old_audio)?;
        assert!((&expected - stale)?.abs()?.max_all()?.to_scalar::<f32>()? > 1e-4);
        assert_eq!(cached.cached_token_count, 2);
        Ok(())
    }

    #[test]
    fn repeated_or_skipped_token_prefix_is_refused_without_mutating_cache() -> Result<()> {
        let device = Device::Cpu;
        let mut cached = decoder(&device, DType::F32)?;
        let audio = audio(&device, DType::F32, 0.0)?;
        cached.next_token_logits(&tokens(&device, 3)?, &audio, true)?;
        for length in [2, 3, 5] {
            assert!(
                cached
                    .next_token_logits(&tokens(&device, length)?, &audio, false)
                    .is_err()
            );
            assert_eq!(cached.cached_token_count, 3);
        }
        let actual = cached.next_token_logits(&tokens(&device, 4)?, &audio, false)?;
        let mut full = decoder(&device, DType::F32)?;
        assert_logits(
            &actual,
            &reference(&mut full, &tokens(&device, 4)?, &audio)?,
            1e-5,
        )
    }

    #[test]
    fn explicit_reset_clears_self_and_cross_attention() -> Result<()> {
        let device = Device::Cpu;
        let mut cached = decoder(&device, DType::F32)?;
        cached.next_token_logits(
            &tokens(&device, 3)?,
            &audio(&device, DType::F32, 0.0)?,
            true,
        )?;
        cached.reset_kv_cache();
        assert_eq!(cached.cached_token_count, 0);
        for block in &cached.blocks {
            assert_eq!(block.attn.self_kv.len(), 0);
            assert!(block.cross_attn.as_ref().unwrap().0.kv_cache.is_none());
        }
        Ok(())
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn metal_half_incremental_logits_match_half_full_prefix() -> Result<()> {
        compare_decode(&Device::new_metal(0)?, DType::F16, 0.02)
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn metal_half_logits_and_alignment_remain_close_to_float_reference() -> Result<()> {
        let device = Device::new_metal(0)?;
        let mut half = decoder(&device, DType::F16)?;
        let mut float = decoder(&device, DType::F32)?;
        let prefix = tokens(&device, 4)?;
        let half_audio = audio(&device, DType::F16, 0.0)?;
        let float_audio = audio(&device, DType::F32, 0.0)?;
        let actual = half.next_token_logits(&prefix, &half_audio, true)?;
        assert_logits(
            &actual,
            &reference(&mut float, &prefix, &float_audio)?,
            0.02,
        )?;
        let heads = half.alignment_qk(&prefix, &half_audio, &[(0, 0)])?;
        assert_eq!(heads[0].len(), 4);
        assert_eq!(heads[0][0].len(), 5);
        assert!(heads[0].iter().flatten().all(|v| v.is_finite()));
        let resumed = half.next_token_logits(&prefix, &half_audio, true)?;
        assert_logits(&resumed, &actual, 0.02)
    }
    #[test]
    fn cache_clone_retry_batch_and_word_pins_remain_independent() -> Result<()> {
        for (device, dtype, tolerance) in [
            (Device::Cpu, DType::F32, 1e-5),
            (Device::new_metal(0)?, DType::F16, 5e-3),
        ] {
            let mut cached = decoder_width(&device, dtype, 128)?;
            let mut full = decoder_width(&device, dtype, 128)?;
            let audio = Tensor::from_vec(
                (0..32 * 128)
                    .map(|i| (i as f32 * 0.31).sin())
                    .collect::<Vec<_>>(),
                (1, 32, 128),
                &device,
            )?
            .to_dtype(dtype)?;
            let mut ids = vec![1_u32, 4, 7];
            for step in 0..5 {
                let prefix = Tensor::new(ids.as_slice(), &device)?.unsqueeze(0)?;
                let actual = cached.next_token_logits(&prefix, &audio, step == 0)?;
                let expected = reference(&mut full, &prefix, &audio)?;
                assert_logits(&actual, &expected, tolerance)?;
                if step == 0 {
                    let snapshot = cached.blocks[0]
                        .attn
                        .self_kv
                        .buffers
                        .as_ref()
                        .unwrap()
                        .0
                        .to_dtype(DType::F32)?
                        .to_vec3::<f32>()?;
                    let mut cloned = cached.clone();
                    assert_eq!(cloned.cached_token_count, 0);
                    assert!(cloned.blocks[0].attn.self_kv.buffers.is_none());
                    cloned.next_token_logits(&tokens(&device, 6)?, &(&audio * 0.7)?, false)?;
                    assert_eq!(
                        snapshot,
                        cached.blocks[0]
                            .attn
                            .self_kv
                            .buffers
                            .as_ref()
                            .unwrap()
                            .0
                            .to_dtype(DType::F32)?
                            .to_vec3::<f32>()?
                    );
                }
                let next = actual.argmax(1)?.to_vec1::<u32>()?[0];
                ids.push(next);
            }
            let buffer_id = cached.blocks[0]
                .attn
                .self_kv
                .buffers
                .as_ref()
                .unwrap()
                .0
                .id();
            let prefix = tokens(&device, 7)?;
            let expected_heads = full.alignment_qk(&prefix, &audio, &[(0, 0), (1, 1)])?;
            let actual_heads = cached.alignment_qk(&prefix, &audio, &[(0, 0), (1, 1)])?;
            assert_eq!(actual_heads, expected_heads);
            let pin = |heads: &[Vec<Vec<f32>>]| {
                super::super::word_pins::align_measured_words(
                    heads,
                    1,
                    &[1, 1, 1, 1],
                    &[" one", " two", " three", " four"],
                    32,
                )
            };
            let expected_pins = pin(&expected_heads);
            assert!(
                expected_pins.is_some(),
                "nonzero attention must exercise word pins"
            );
            assert_eq!(pin(&actual_heads), expected_pins);
            for reset in [false, true] {
                if reset {
                    cached.reset_kv_cache();
                }
                let actual = cached.next_token_logits(&tokens(&device, 3)?, &audio, true)?;
                assert_logits(
                    &actual,
                    &reference(&mut full, &tokens(&device, 3)?, &audio)?,
                    tolerance,
                )?;
                assert_eq!(
                    buffer_id,
                    cached.blocks[0]
                        .attn
                        .self_kv
                        .buffers
                        .as_ref()
                        .unwrap()
                        .0
                        .id()
                );
            }
            let batched_audio = audio.repeat((2, 1, 1))?;
            let batched_tokens = tokens(&device, 4)?.repeat((2, 1))?;
            let actual = cached.next_token_logits(&batched_tokens, &batched_audio, true)?;
            assert_logits(
                &actual,
                &reference(&mut full, &batched_tokens, &batched_audio)?,
                tolerance,
            )?;
            assert_eq!(
                cached.blocks[0]
                    .attn
                    .self_kv
                    .buffers
                    .as_ref()
                    .unwrap()
                    .0
                    .dims(),
                &[2, 32, 128]
            );
            // Direct zero offset rewinds a populated attention cache without a window reset.
            let mut attn = cached.blocks[0].attn.clone();
            attn.forward_incremental(&batched_audio.narrow(1, 0, 5)?, 0)?;
            attn.forward_incremental(&batched_audio.narrow(1, 0, 2)?, 0)?;
            assert_eq!(attn.self_kv.len(), 2);
            attn.forward(
                &batched_audio.narrow(1, 0, 2)?,
                None,
                AttentionMask::None,
                true,
            )?;
            assert_eq!(attn.self_kv.len(), 0);
        }
        Ok(())
    }
}
