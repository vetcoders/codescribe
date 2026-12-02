//! Fused Whisper kernels as Candle custom ops: MLX affine quantized
//! projections and scaled dot-product attention.
//!
//! Each op has a Metal path that runs the kernels of
//! `shaders/whisper_fused.metal` on half-precision activations, and a CPU path
//! that is the exact reference of the same arithmetic (`f32` accumulation,
//! identical decoding of packed codes, identical causal rule). The CPU path is
//! what hermetic tests compare the Metal kernels against; the graph itself
//! only reaches these ops through `backend.rs`.
//!
//! The Metal library is compiled from source once per Metal device and its
//! compute pipeline states are cached for the life of the process.

use crate::whisper_weights::AffineQuantization;
use std::borrow::Cow;
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock, PoisonError, RwLockReadGuard};

use candle_core::backend::BackendStorage;
use candle_core::metal_backend::{DeviceId, MetalDevice};
use candle_core::{
    CpuStorage, CustomOp1, CustomOp3, DType, Layout, MetalStorage, Result, Shape, Storage, Tensor,
    WithDType, bail,
};
use candle_metal_kernels::metal::{ComputeCommandEncoder, ComputePipeline};
use objc2_metal::MTLSize;

/// Attention head width the fused attention kernels are built for. Every
/// published Whisper size (tiny … large-v3, turbo) uses 64.
pub(crate) const FUSED_HEAD_DIM: usize = 64;

const SOURCE: &str = include_str!("shaders/whisper_fused.metal");
const QMV_SIMDGROUPS: usize = 8;
const QMV_THREADS: usize = 32 * QMV_SIMDGROUPS;
const QMM_TILE: usize = 32;
const QMM_THREADS: usize = 128;
const GATHER_THREADS: usize = 64;
const SDPA_VECTOR_THREADS: usize = 256;
const SDPA_TILE_ROWS: usize = 32;
const SDPA_TILE_THREADS: usize = 128;

/// Compute pipelines of `whisper_fused.metal` for one Metal device.
struct Pipelines {
    qmv: ComputePipeline,
    qmm: ComputePipeline,
    gather: ComputePipeline,
    sdpa_vector: ComputePipeline,
    sdpa_tiled: ComputePipeline,
}

/// The pipelines for `device`, compiling the library on its first use.
fn pipelines(device: &MetalDevice) -> Result<Arc<Pipelines>> {
    static COMPILED: OnceLock<Mutex<HashMap<DeviceId, Arc<Pipelines>>>> = OnceLock::new();
    let mut compiled = COMPILED
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .unwrap_or_else(PoisonError::into_inner);
    if let Some(found) = compiled.get(&device.id()) {
        return Ok(Arc::clone(found));
    }
    let library = device
        .device()
        .new_library_with_source(SOURCE, None)
        .map_err(|error| kernel_error("compile whisper_fused.metal", error))?;
    let pipeline = |name: &str| -> Result<ComputePipeline> {
        let function = library
            .get_function(name, None)
            .map_err(|error| kernel_error(name, error))?;
        device
            .device()
            .new_compute_pipeline_state_with_function(&function)
            .map_err(|error| kernel_error(name, error))
    };
    let built = Arc::new(Pipelines {
        qmv: pipeline("whisper_affine_qmv_f16")?,
        qmm: pipeline("whisper_affine_qmm_f16")?,
        gather: pipeline("whisper_affine_embed_f16")?,
        sdpa_vector: pipeline("whisper_sdpa_f16_vector")?,
        sdpa_tiled: pipeline("whisper_sdpa_f16")?,
    });
    compiled.insert(device.id(), Arc::clone(&built));
    Ok(built)
}

fn kernel_error(what: &str, error: impl std::fmt::Display) -> candle_core::Error {
    candle_core::Error::Msg(format!("whisper fused kernels: {what}: {error}"))
}

fn u32_param(value: usize, what: &str) -> Result<u32> {
    u32::try_from(value).map_err(|_| {
        candle_core::Error::Msg(format!("{what} {value} exceeds the kernel's u32 range"))
    })
}

fn metal_storage<'a>(storage: &'a Storage, what: &str) -> Result<&'a MetalStorage> {
    match storage {
        Storage::Metal(storage) => Ok(storage),
        _ => bail!("{what} is not resident on the Metal device"),
    }
}

fn cpu_storage<'a>(storage: &'a Storage, what: &str) -> Result<&'a CpuStorage> {
    match storage {
        Storage::Cpu(storage) => Ok(storage),
        _ => bail!("{what} is not resident on the CPU"),
    }
}

/// Byte offset of a tensor's first element inside its buffer.
fn byte_offset(layout: &Layout, dtype: DType) -> usize {
    layout.start_offset() * dtype.size_in_bytes()
}

/// The contiguous element range a layout covers.
fn contiguous_range(layout: &Layout, what: &str) -> Result<(usize, usize)> {
    layout
        .contiguous_offsets()
        .ok_or_else(|| candle_core::Error::Msg(format!("{what} must be contiguous")))
}

/// Every element of a float CPU storage as `f32`, borrowed when it already is.
fn storage_f32<'a>(storage: &'a CpuStorage, what: &str) -> Result<Cow<'a, [f32]>> {
    fn widen<T: WithDType>(values: &[T]) -> Vec<f32> {
        values.iter().map(|value| value.to_f64() as f32).collect()
    }
    Ok(match storage {
        CpuStorage::F32(values) => Cow::Borrowed(values.as_slice()),
        CpuStorage::F16(values) => Cow::Owned(widen(values)),
        CpuStorage::BF16(values) => Cow::Owned(widen(values)),
        _ => bail!("{what} must be F16, BF16 or F32"),
    })
}

/// `f32` results converted to the activation dtype of the op.
fn cpu_output(values: Vec<f32>, dtype: DType) -> Result<CpuStorage> {
    fn narrow<T: WithDType>(values: &[f32]) -> Vec<T> {
        values
            .iter()
            .map(|value| T::from_f64(f64::from(*value)))
            .collect()
    }
    Ok(match dtype {
        DType::F32 => CpuStorage::F32(values),
        DType::F16 => CpuStorage::F16(narrow(&values)),
        DType::BF16 => CpuStorage::BF16(narrow(&values)),
        other => bail!("fused Whisper kernels produce F16, BF16 or F32, not {other:?}"),
    })
}

// ---------------------------------------------------------------------------
// MLX affine quantized weights
// ---------------------------------------------------------------------------

/// A packed MLX affine weight `(out_features, in_features)`, resident on its
/// device in packed form.
///
/// `weight` is `U32 (out, in * bits / 32)`: each word holds `32 / bits` codes,
/// least significant first. `scales` and `biases` are `(out, in / group_size)`
/// in the activation dtype; the weight at `(n, k)` is
/// `scales[n, k / group_size] * code + biases[n, k / group_size]`.
#[derive(Debug, Clone)]
pub(crate) struct AffineWeight {
    weight: Tensor,
    scales: Tensor,
    biases: Tensor,
    in_features: usize,
    out_features: usize,
    bits: usize,
    group_size: usize,
}

impl AffineWeight {
    /// Check the packed triple against an `(out_features, in_features)`
    /// projection and read `bits` and `group_size` from the shapes.
    pub(crate) fn new(
        weight: Tensor,
        scales: Tensor,
        biases: Tensor,
        in_features: usize,
        out_features: usize,
        format: AffineQuantization,
    ) -> Result<Self> {
        if !weight.device().same_device(scales.device())
            || !weight.device().same_device(biases.device())
            || !matches!(scales.dtype(), DType::F16 | DType::BF16 | DType::F32)
            || out_features == 0
        {
            bail!("affine weights need nonempty rows and float companions on one device");
        }
        if weight.dtype() != DType::U32 {
            bail!(
                "affine quantized weight must be U32, got {:?}",
                weight.dtype()
            );
        }
        if scales.dtype() != biases.dtype() || scales.dims() != biases.dims() {
            bail!(
                "affine scales {:?}/{:?} and biases {:?}/{:?} disagree",
                scales.dims(),
                scales.dtype(),
                biases.dims(),
                biases.dtype()
            );
        }
        let (rows, words) = weight.dims2()?;
        let (scale_rows, groups) = scales.dims2()?;
        if rows != out_features
            || scale_rows != out_features
            || in_features == 0
            || groups == 0
            || !in_features.is_multiple_of(groups)
            || !(words * 32).is_multiple_of(in_features)
        {
            bail!(
                "affine quantized weight {rows}x{words} with {scale_rows}x{groups} groups does not pack a {out_features}x{in_features} projection"
            );
        }
        let bits = words * 32 / in_features;
        let group_size = in_features / groups;
        if !matches!(bits, 4 | 8)
            || !matches!(group_size, 32 | 64 | 128)
            || bits != format.bits
            || group_size != format.group_size
        {
            bail!("affine quantization bits={bits} group_size={group_size} is not supported");
        }
        Ok(Self {
            weight,
            scales,
            biases,
            in_features,
            out_features,
            bits,
            group_size,
        })
    }

    /// Activation dtype this weight produces (the dtype of its scales).
    pub(crate) fn dtype(&self) -> DType {
        self.scales.dtype()
    }

    /// `x · Wᵀ (+ bias)` for activations `(…, in_features)`.
    pub(crate) fn matmul(&self, x: &Tensor, bias: Option<&Tensor>) -> Result<Tensor> {
        if !x.device().same_device(self.weight.device())
            || bias.is_some_and(|bias| !x.device().same_device(bias.device()))
        {
            bail!("affine activations, weights and output bias must share one device");
        }
        x.contiguous()?
            .apply_op1_no_bwd(&AffineMatmul { weight: self, bias })
    }

    /// Rows of the table for token ids of any shape: `ids.shape + [in_features]`.
    pub(crate) fn gather(&self, ids: &Tensor) -> Result<Tensor> {
        if !ids.device().same_device(self.weight.device()) {
            bail!("affine token ids and weights must share one device");
        }
        let mut shape = ids.dims().to_vec();
        shape.push(self.in_features);
        ids.flatten_all()?
            .to_dtype(DType::U32)?
            .contiguous()?
            .apply_op1_no_bwd(&AffineGather { weight: self })?
            .reshape(shape)
    }

    fn words_per_row(&self) -> usize {
        self.in_features * self.bits / 32
    }

    fn groups_per_row(&self) -> usize {
        self.in_features / self.group_size
    }

    /// Decoded weight at `(row, k)` from packed words and its group's affine
    /// pair: the one decoding rule every CPU reference shares.
    fn decode(&self, packed: &[u32], scales: &[f32], biases: &[f32], row: usize, k: usize) -> f32 {
        let per_word = 32 / self.bits;
        let word = packed[row * self.words_per_row() + k / per_word];
        let code = (word >> ((k % per_word) * self.bits)) & ((1_u32 << self.bits) - 1);
        let group = row * self.groups_per_row() + k / self.group_size;
        scales[group] * code as f32 + biases[group]
    }
}

/// Read guards over the packed triple, held for the duration of one op.
struct AffineGuards<'a> {
    weight: (RwLockReadGuard<'a, Storage>, &'a Layout),
    scales: (RwLockReadGuard<'a, Storage>, &'a Layout),
    biases: (RwLockReadGuard<'a, Storage>, &'a Layout),
}

impl<'a> AffineGuards<'a> {
    fn lock(weight: &'a AffineWeight) -> Self {
        Self {
            weight: weight.weight.storage_and_layout(),
            scales: weight.scales.storage_and_layout(),
            biases: weight.biases.storage_and_layout(),
        }
    }
}

/// Number of activation rows in a contiguous `(…, in_features)` input.
fn activation_rows(layout: &Layout, in_features: usize) -> Result<usize> {
    let dims = layout.dims();
    match dims.last() {
        Some(&last) if last == in_features => Ok(layout.shape().elem_count() / in_features),
        _ => bail!("activations {dims:?} do not end in the projection width {in_features}"),
    }
}

fn projected_shape(layout: &Layout, out_features: usize) -> Shape {
    let mut dims = layout.dims().to_vec();
    if let Some(last) = dims.last_mut() {
        *last = out_features;
    }
    Shape::from(dims)
}

/// `x · Wᵀ (+ bias)` over an MLX affine packed weight. One activation row runs
/// the `qmv` kernel, more rows the tiled `qmm` kernel.
struct AffineMatmul<'a> {
    weight: &'a AffineWeight,
    bias: Option<&'a Tensor>,
}

impl CustomOp1 for AffineMatmul<'_> {
    fn name(&self) -> &'static str {
        "whisper_affine_matmul"
    }

    fn cpu_fwd(&self, x: &CpuStorage, layout: &Layout) -> Result<(CpuStorage, Shape)> {
        let w = self.weight;
        let rows = activation_rows(layout, w.in_features)?;
        let (start, end) = contiguous_range(layout, "affine matmul activations")?;
        let xs = storage_f32(x, "affine matmul activations")?;
        let xs = &xs[start..end];
        let guards = AffineGuards::lock(w);
        let packed = {
            let (start, end) = contiguous_range(guards.weight.1, "affine weight")?;
            &cpu_storage(&guards.weight.0, "affine weight")?.as_slice::<u32>()?[start..end]
        };
        let scales = storage_f32(
            cpu_storage(&guards.scales.0, "affine scales")?,
            "affine scales",
        )?;
        let biases = storage_f32(
            cpu_storage(&guards.biases.0, "affine biases")?,
            "affine biases",
        )?;
        let (s_start, s_end) = contiguous_range(guards.scales.1, "affine scales")?;
        let (b_start, b_end) = contiguous_range(guards.biases.1, "affine biases")?;
        let scales = &scales[s_start..s_end];
        let biases = &biases[b_start..b_end];
        let bias_guard = self.bias.map(Tensor::storage_and_layout);
        let bias = match &bias_guard {
            Some((storage, layout)) => {
                let values =
                    storage_f32(cpu_storage(storage, "projection bias")?, "projection bias")?;
                let (start, end) = contiguous_range(layout, "projection bias")?;
                Some(values[start..end].to_vec())
            }
            None => None,
        };

        let per_word = 32 / w.bits;
        let words = w.words_per_row();
        let groups = w.groups_per_row();
        let mask = (1_u32 << w.bits) - 1;
        let mut out = vec![0_f32; rows * w.out_features];
        for m in 0..rows {
            let x_row = &xs[m * w.in_features..(m + 1) * w.in_features];
            for n in 0..w.out_features {
                let mut acc = 0_f32;
                for word_index in 0..words {
                    let word = packed[n * words + word_index];
                    let k0 = word_index * per_word;
                    let group = n * groups + k0 / w.group_size;
                    let mut dot = 0_f32;
                    let mut sum = 0_f32;
                    for i in 0..per_word {
                        let xv = x_row[k0 + i];
                        dot += xv * ((word >> (i * w.bits)) & mask) as f32;
                        sum += xv;
                    }
                    acc += scales[group] * dot + biases[group] * sum;
                }
                if let Some(bias) = &bias {
                    acc += bias[n];
                }
                out[m * w.out_features + n] = acc;
            }
        }
        Ok((
            cpu_output(out, x.dtype())?,
            projected_shape(layout, w.out_features),
        ))
    }

    fn metal_fwd(&self, x: &MetalStorage, layout: &Layout) -> Result<(MetalStorage, Shape)> {
        let w = self.weight;
        if x.dtype() != DType::F16 || w.scales.dtype() != DType::F16 {
            bail!(
                "whisper_affine_matmul on Metal runs F16 activations and scales, got {:?}/{:?}",
                x.dtype(),
                w.scales.dtype()
            );
        }
        let rows = activation_rows(layout, w.in_features)?;
        contiguous_range(layout, "affine matmul activations")?;
        let device = x.device();
        let pipelines = pipelines(device)?;
        let guards = AffineGuards::lock(w);
        let weight = metal_storage(&guards.weight.0, "affine weight")?;
        let scales = metal_storage(&guards.scales.0, "affine scales")?;
        let biases = metal_storage(&guards.biases.0, "affine biases")?;
        contiguous_range(guards.weight.1, "affine weight")?;
        contiguous_range(guards.scales.1, "affine scales")?;
        contiguous_range(guards.biases.1, "affine biases")?;
        let bias_guard = self.bias.map(Tensor::storage_and_layout);
        let bias = match &bias_guard {
            Some((storage, layout)) => {
                let storage = metal_storage(storage, "projection bias")?;
                if storage.dtype() != DType::F16 {
                    bail!(
                        "projection bias must be F16 on Metal, got {:?}",
                        storage.dtype()
                    );
                }
                contiguous_range(layout, "projection bias")?;
                Some((storage, byte_offset(layout, DType::F16)))
            }
            None => None,
        };

        let elements = rows * w.out_features;
        if elements == 0 {
            bail!("whisper_affine_matmul received no activation rows");
        }
        let output = device.new_buffer(elements, DType::F16, "whisper-affine-matmul")?;
        // Field order of `AffineParams` in whisper_fused.metal.
        let params: [u32; 6] = [
            u32_param(rows, "activation rows")?,
            u32_param(w.in_features, "in_features")?,
            u32_param(w.out_features, "out_features")?,
            u32_param(w.bits, "bits")?,
            u32_param(w.group_size, "group_size")?,
            u32::from(bias.is_some()),
        ];
        let (pipeline, groups, threads) = if rows == 1 {
            (
                &pipelines.qmv,
                MTLSize {
                    width: w.out_features.div_ceil(QMV_SIMDGROUPS),
                    height: rows,
                    depth: 1,
                },
                QMV_THREADS,
            )
        } else {
            (
                &pipelines.qmm,
                MTLSize {
                    width: w.out_features.div_ceil(QMM_TILE),
                    height: rows.div_ceil(QMM_TILE),
                    depth: 1,
                },
                QMM_THREADS,
            )
        };
        {
            let encoder = device.command_encoder()?;
            let encoder: &ComputeCommandEncoder = encoder.as_ref();
            encoder.set_compute_pipeline_state(pipeline);
            encoder.set_input_buffer(0, Some(x.buffer()), byte_offset(layout, DType::F16));
            encoder.set_input_buffer(
                1,
                Some(weight.buffer()),
                byte_offset(guards.weight.1, DType::U32),
            );
            encoder.set_input_buffer(
                2,
                Some(scales.buffer()),
                byte_offset(guards.scales.1, DType::F16),
            );
            encoder.set_input_buffer(
                3,
                Some(biases.buffer()),
                byte_offset(guards.biases.1, DType::F16),
            );
            match bias {
                Some((storage, offset)) => {
                    encoder.set_input_buffer(4, Some(storage.buffer()), offset);
                }
                // Never read: `has_bias` is 0. Bound so the slot is valid.
                None => encoder.set_input_buffer(
                    4,
                    Some(scales.buffer()),
                    byte_offset(guards.scales.1, DType::F16),
                ),
            }
            encoder.set_output_buffer(5, Some(&*output), 0);
            encoder.set_bytes(6, &params);
            encoder.dispatch_thread_groups(
                groups,
                MTLSize {
                    width: threads,
                    height: 1,
                    depth: 1,
                },
            );
        }
        Ok((
            MetalStorage::new(output, device.clone(), elements, DType::F16),
            projected_shape(layout, w.out_features),
        ))
    }
}

/// Embedding rows of an affine packed token table for `U32` ids. Ids past the
/// table read its last row on both paths (see the Metal kernel).
struct AffineGather<'a> {
    weight: &'a AffineWeight,
}

impl CustomOp1 for AffineGather<'_> {
    fn name(&self) -> &'static str {
        "whisper_affine_gather"
    }

    fn cpu_fwd(&self, ids: &CpuStorage, layout: &Layout) -> Result<(CpuStorage, Shape)> {
        let w = self.weight;
        let (start, end) = contiguous_range(layout, "token ids")?;
        let ids = &ids.as_slice::<u32>()?[start..end];
        let guards = AffineGuards::lock(w);
        let packed = {
            let (start, end) = contiguous_range(guards.weight.1, "affine weight")?;
            &cpu_storage(&guards.weight.0, "affine weight")?.as_slice::<u32>()?[start..end]
        };
        let scales = storage_f32(
            cpu_storage(&guards.scales.0, "affine scales")?,
            "affine scales",
        )?;
        let biases = storage_f32(
            cpu_storage(&guards.biases.0, "affine biases")?,
            "affine biases",
        )?;
        let (s_start, s_end) = contiguous_range(guards.scales.1, "affine scales")?;
        let (b_start, b_end) = contiguous_range(guards.biases.1, "affine biases")?;
        let scales = &scales[s_start..s_end];
        let biases = &biases[b_start..b_end];
        let last_row = w.out_features.saturating_sub(1);
        let mut out = Vec::with_capacity(ids.len() * w.in_features);
        for &id in ids {
            let row = (id as usize).min(last_row);
            for k in 0..w.in_features {
                out.push(w.decode(packed, scales, biases, row, k));
            }
        }
        Ok((
            cpu_output(out, w.dtype())?,
            Shape::from((ids.len(), w.in_features)),
        ))
    }

    fn metal_fwd(&self, ids: &MetalStorage, layout: &Layout) -> Result<(MetalStorage, Shape)> {
        let w = self.weight;
        if ids.dtype() != DType::U32 || w.scales.dtype() != DType::F16 {
            bail!(
                "whisper_affine_gather on Metal reads U32 ids and F16 scales, got {:?}/{:?}",
                ids.dtype(),
                w.scales.dtype()
            );
        }
        let rows = layout.shape().elem_count();
        contiguous_range(layout, "token ids")?;
        if rows == 0 {
            bail!("whisper_affine_gather received no token ids");
        }
        let device = ids.device();
        let pipelines = pipelines(device)?;
        let guards = AffineGuards::lock(w);
        let weight = metal_storage(&guards.weight.0, "affine weight")?;
        let scales = metal_storage(&guards.scales.0, "affine scales")?;
        let biases = metal_storage(&guards.biases.0, "affine biases")?;
        let elements = rows * w.in_features;
        let output = device.new_buffer(elements, DType::F16, "whisper-affine-gather")?;
        // Field order of `GatherParams` in whisper_fused.metal.
        let params: [u32; 5] = [
            u32_param(rows, "token ids")?,
            u32_param(w.in_features, "in_features")?,
            u32_param(w.out_features, "vocabulary rows")?,
            u32_param(w.bits, "bits")?,
            u32_param(w.group_size, "group_size")?,
        ];
        {
            let encoder = device.command_encoder()?;
            let encoder: &ComputeCommandEncoder = encoder.as_ref();
            encoder.set_compute_pipeline_state(&pipelines.gather);
            encoder.set_input_buffer(0, Some(ids.buffer()), byte_offset(layout, DType::U32));
            encoder.set_input_buffer(
                1,
                Some(weight.buffer()),
                byte_offset(guards.weight.1, DType::U32),
            );
            encoder.set_input_buffer(
                2,
                Some(scales.buffer()),
                byte_offset(guards.scales.1, DType::F16),
            );
            encoder.set_input_buffer(
                3,
                Some(biases.buffer()),
                byte_offset(guards.biases.1, DType::F16),
            );
            encoder.set_output_buffer(4, Some(&*output), 0);
            encoder.set_bytes(5, &params);
            encoder.dispatch_thread_groups(
                MTLSize {
                    width: w.in_features.div_ceil(GATHER_THREADS),
                    height: rows,
                    depth: 1,
                },
                MTLSize {
                    width: GATHER_THREADS,
                    height: 1,
                    depth: 1,
                },
            );
        }
        Ok((
            MetalStorage::new(output, device.clone(), elements, DType::F16),
            Shape::from((rows, w.in_features)),
        ))
    }
}

// ---------------------------------------------------------------------------
// Scaled dot-product attention
// ---------------------------------------------------------------------------

/// Fused attention over `(batch, rows, n_head * 64)` Q/K/V with heads packed in
/// the last dimension (stride 1), returning `(batch, q_rows, n_head * 64)`.
///
/// `scale` multiplies every `q · k` (normally `1 / sqrt(64)`); with
/// `causal_offset: Some(o)` query `i` sees key `j` only when `j <= i + o`.
/// One query row runs the vector kernel, more rows the tiled kernel; neither
/// writes the `(n_head, q_rows, kv_rows)` score matrix to device memory.
pub(crate) struct FusedAttention {
    pub n_head: usize,
    pub scale: f32,
    pub causal_offset: Option<usize>,
}

/// Element offset and strides of one attention operand.
#[derive(Debug, Clone, Copy)]
struct OperandLayout {
    offset: usize,
    batch_stride: usize,
    row_stride: usize,
}

#[derive(Debug, Clone, Copy)]
struct AttentionGeometry {
    batch: usize,
    q_len: usize,
    kv_len: usize,
    q: OperandLayout,
    k: OperandLayout,
    v: OperandLayout,
}

impl FusedAttention {
    fn channels(&self) -> usize {
        self.n_head * FUSED_HEAD_DIM
    }

    fn visible(&self, query: usize, key: usize) -> bool {
        self.causal_offset
            .is_none_or(|offset| key <= query + offset)
    }

    fn geometry(&self, q: &Layout, k: &Layout, v: &Layout) -> Result<AttentionGeometry> {
        let operand = |layout: &Layout, what: &str| -> Result<(usize, usize, OperandLayout)> {
            let (dims, stride) = (layout.dims(), layout.stride());
            if dims.len() != 3 || dims[2] != self.channels() || stride[2] != 1 {
                bail!(
                    "fused attention {what} must be (batch, rows, {}) with unit channel stride, got {dims:?} strides {stride:?}",
                    self.channels()
                );
            }
            Ok((
                dims[0],
                dims[1],
                OperandLayout {
                    offset: layout.start_offset(),
                    batch_stride: stride[0],
                    row_stride: stride[1],
                },
            ))
        };
        let (batch, q_len, q_layout) = operand(q, "queries")?;
        let (k_batch, kv_len, k_layout) = operand(k, "keys")?;
        let (v_batch, v_len, v_layout) = operand(v, "values")?;
        if k_batch != batch || v_batch != batch || v_len != kv_len || q_len == 0 || kv_len == 0 {
            bail!(
                "fused attention operands disagree: q {batch}x{q_len}, k {k_batch}x{kv_len}, v {v_batch}x{v_len}"
            );
        }
        Ok(AttentionGeometry {
            batch,
            q_len,
            kv_len,
            q: q_layout,
            k: k_layout,
            v: v_layout,
        })
    }
}

impl CustomOp3 for FusedAttention {
    fn name(&self) -> &'static str {
        "whisper_sdpa_f16"
    }

    fn cpu_fwd(
        &self,
        q: &CpuStorage,
        q_layout: &Layout,
        k: &CpuStorage,
        k_layout: &Layout,
        v: &CpuStorage,
        v_layout: &Layout,
    ) -> Result<(CpuStorage, Shape)> {
        let g = self.geometry(q_layout, k_layout, v_layout)?;
        let (qs, ks, vs) = (
            storage_f32(q, "queries")?,
            storage_f32(k, "keys")?,
            storage_f32(v, "values")?,
        );
        let channels = self.channels();
        let at = |operand: OperandLayout, b: usize, row: usize, h: usize| {
            operand.offset
                + b * operand.batch_stride
                + row * operand.row_stride
                + h * FUSED_HEAD_DIM
        };
        let mut out = vec![0_f32; g.batch * g.q_len * channels];
        let mut weights = vec![0_f32; g.kv_len];
        for b in 0..g.batch {
            for h in 0..self.n_head {
                for i in 0..g.q_len {
                    let q_row = &qs[at(g.q, b, i, h)..at(g.q, b, i, h) + FUSED_HEAD_DIM];
                    let mut max = f32::NEG_INFINITY;
                    for (j, weight) in weights.iter_mut().enumerate() {
                        *weight = f32::NEG_INFINITY;
                        if !self.visible(i, j) {
                            continue;
                        }
                        let k_row = &ks[at(g.k, b, j, h)..at(g.k, b, j, h) + FUSED_HEAD_DIM];
                        let score = q_row
                            .iter()
                            .zip(k_row)
                            .map(|(q, k)| q * self.scale * k)
                            .sum::<f32>();
                        *weight = score;
                        max = max.max(score);
                    }
                    let mut total = 0_f32;
                    for weight in weights.iter_mut() {
                        *weight = if weight.is_finite() {
                            (*weight - max).exp()
                        } else {
                            0.0
                        };
                        total += *weight;
                    }
                    let base = (b * g.q_len + i) * channels + h * FUSED_HEAD_DIM;
                    if total <= 0.0 {
                        continue;
                    }
                    for (j, weight) in weights.iter().enumerate() {
                        if *weight == 0.0 {
                            continue;
                        }
                        let v_row = &vs[at(g.v, b, j, h)..at(g.v, b, j, h) + FUSED_HEAD_DIM];
                        for (d, value) in v_row.iter().enumerate() {
                            out[base + d] += weight * value;
                        }
                    }
                    for value in &mut out[base..base + FUSED_HEAD_DIM] {
                        *value /= total;
                    }
                }
            }
        }
        Ok((
            cpu_output(out, q.dtype())?,
            Shape::from((g.batch, g.q_len, channels)),
        ))
    }

    fn metal_fwd(
        &self,
        q: &MetalStorage,
        q_layout: &Layout,
        k: &MetalStorage,
        k_layout: &Layout,
        v: &MetalStorage,
        v_layout: &Layout,
    ) -> Result<(MetalStorage, Shape)> {
        if [q.dtype(), k.dtype(), v.dtype()] != [DType::F16; 3] {
            bail!(
                "whisper_sdpa_f16 runs F16 operands, got {:?}/{:?}/{:?}",
                q.dtype(),
                k.dtype(),
                v.dtype()
            );
        }
        let g = self.geometry(q_layout, k_layout, v_layout)?;
        let device = q.device();
        let pipelines = pipelines(device)?;
        let channels = self.channels();
        let elements = g.batch * g.q_len * channels;
        let output = device.new_buffer(elements, DType::F16, "whisper-sdpa")?;
        // Field order of `SdpaParams` in whisper_fused.metal; `scale` is the
        // last field and travels as its IEEE-754 bits.
        let params: [u32; 13] = [
            u32_param(g.batch, "batch")?,
            u32_param(self.n_head, "heads")?,
            u32_param(g.q_len, "query rows")?,
            u32_param(g.kv_len, "key rows")?,
            u32_param(g.q.batch_stride, "query batch stride")?,
            u32_param(g.q.row_stride, "query row stride")?,
            u32_param(g.k.batch_stride, "key batch stride")?,
            u32_param(g.k.row_stride, "key row stride")?,
            u32_param(g.v.batch_stride, "value batch stride")?,
            u32_param(g.v.row_stride, "value row stride")?,
            u32::from(self.causal_offset.is_some()),
            u32_param(self.causal_offset.unwrap_or(0), "causal offset")?,
            self.scale.to_bits(),
        ];
        let (pipeline, rows_per_group, threads) = if g.q_len == 1 {
            (&pipelines.sdpa_vector, 1, SDPA_VECTOR_THREADS)
        } else {
            (&pipelines.sdpa_tiled, SDPA_TILE_ROWS, SDPA_TILE_THREADS)
        };
        let half = DType::F16.size_in_bytes();
        {
            let encoder = device.command_encoder()?;
            let encoder: &ComputeCommandEncoder = encoder.as_ref();
            encoder.set_compute_pipeline_state(pipeline);
            encoder.set_input_buffer(0, Some(q.buffer()), g.q.offset * half);
            encoder.set_input_buffer(1, Some(k.buffer()), g.k.offset * half);
            encoder.set_input_buffer(2, Some(v.buffer()), g.v.offset * half);
            encoder.set_output_buffer(3, Some(&*output), 0);
            encoder.set_bytes(4, &params);
            encoder.dispatch_thread_groups(
                MTLSize {
                    width: g.q_len.div_ceil(rows_per_group),
                    height: self.n_head,
                    depth: g.batch,
                },
                MTLSize {
                    width: threads,
                    height: 1,
                    depth: 1,
                },
            );
        }
        Ok((
            MetalStorage::new(output, device.clone(), elements, DType::F16),
            Shape::from((g.batch, g.q_len, channels)),
        ))
    }
}
