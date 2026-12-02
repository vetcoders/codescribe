// Fused Metal kernels for the Whisper graph.
//
// Compiled once per Metal device from source by `metal_kernels.rs`; the Rust
// side mirrors every parameter struct below with `#[repr(C)]` and every kernel
// has an exact CPU reference there (`cpu_fwd`).
//
// Two families live here:
//
// * MLX affine quantized projections. A packed weight row holds `32 / bits`
//   codes per `uint`, least significant bits first. Every `group_size`
//   consecutive input columns share one `scales` and one `biases` entry and
//   the weight is `scale * code + bias`. Codes are decoded in registers or in
//   threadgroup memory inside the matmul; no dequantized matrix ever exists in
//   device memory.
// * Scaled dot-product attention over `(batch, rows, heads * 64)` activations
//   with an optional causal rule `key <= query + causal_offset`. Online softmax
//   keeps the `(heads, q_len, kv_len)` score matrix out of device memory.
//
// Fast math is the compile default, so no kernel relies on infinities: masked
// keys are skipped and the running maximum starts at a finite sentinel.

#include <metal_stdlib>
#include <metal_simdgroup>
#include <metal_simdgroup_matrix>

using namespace metal;

// ---------------------------------------------------------------------------
// Affine quantized projections
// ---------------------------------------------------------------------------

struct AffineParams {
    uint rows;          // activation rows (M)
    uint in_features;   // K
    uint out_features;  // N
    uint bits;          // 4 or 8
    uint group_size;    // 32, 64 or 128
    uint has_bias;      // 1 when buffer(4) holds the layer bias
};

struct GatherParams {
    uint rows;          // token ids to gather
    uint in_features;   // embedding width
    uint vocab;         // embedding rows
    uint bits;
    uint group_size;
};

constant constexpr uint QMV_SIMDGROUPS = 8;   // output features per threadgroup
constant constexpr uint QMM_BM = 32;          // activation rows per tile
constant constexpr uint QMM_BN = 32;          // output features per tile
constant constexpr uint QMM_BK = 32;          // input columns per step
constant constexpr uint QMM_THREADS = 128;    // four simdgroups in a 2 x 2 grid

// y[m, n] = sum_k x[m, k] * (scale[n, g] * code[n, k] + bias[n, g]) + bias[n]
// for one activation row. One simdgroup owns one output feature: lanes stride
// over the packed words of its weight row and the partial sums meet in
// `simd_sum`.
kernel void whisper_affine_qmv_f16(
    device const half *x [[buffer(0)]],
    device const uint *weight [[buffer(1)]],
    device const half *scales [[buffer(2)]],
    device const half *biases [[buffer(3)]],
    device const half *bias [[buffer(4)]],
    device half *out [[buffer(5)]],
    constant AffineParams &p [[buffer(6)]],
    uint3 group_id [[threadgroup_position_in_grid]],
    uint simd_group [[simdgroup_index_in_threadgroup]],
    uint simd_lane [[thread_index_in_simdgroup]])
{
    const uint n = group_id.x * QMV_SIMDGROUPS + simd_group;
    const uint m = group_id.y;
    // Uniform per simdgroup, so `simd_sum` below never sees a partial group.
    if (n >= p.out_features || m >= p.rows) {
        return;
    }
    const uint per_word = 32u / p.bits;
    const uint words = p.in_features / per_word;
    const uint groups = p.in_features / p.group_size;
    const uint mask = (1u << p.bits) - 1u;
    device const uint *w_row = weight + (ulong)n * words;
    device const half *s_row = scales + (ulong)n * groups;
    device const half *b_row = biases + (ulong)n * groups;
    device const half *x_row = x + (ulong)m * p.in_features;

    float acc = 0.0f;
    for (uint w = simd_lane; w < words; w += 32u) {
        const uint word = w_row[w];
        const uint k0 = w * per_word;
        // `group_size` is a multiple of `per_word`: a word never spans groups.
        const uint g = k0 / p.group_size;
        float dot = 0.0f;
        float sum = 0.0f;
        for (uint i = 0; i < per_word; ++i) {
            const float xv = float(x_row[k0 + i]);
            dot += xv * float((word >> (i * p.bits)) & mask);
            sum += xv;
        }
        acc += float(s_row[g]) * dot + float(b_row[g]) * sum;
    }
    acc = simd_sum(acc);
    if (simd_lane == 0) {
        if (p.has_bias != 0u) {
            acc += float(bias[n]);
        }
        out[(ulong)m * p.out_features + n] = half(acc);
    }
}

// The same product for many activation rows (encoder frames, prompt prefill).
// Each 32 x 32 output tile streams 32-column slices of X and of the packed
// weight through threadgroup memory; the weight slice is decoded there, one
// packed word per thread step, and multiplied with simdgroup matrices.
kernel void whisper_affine_qmm_f16(
    device const half *x [[buffer(0)]],
    device const uint *weight [[buffer(1)]],
    device const half *scales [[buffer(2)]],
    device const half *biases [[buffer(3)]],
    device const half *bias [[buffer(4)]],
    device half *out [[buffer(5)]],
    constant AffineParams &p [[buffer(6)]],
    uint3 group_id [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint simd_group [[simdgroup_index_in_threadgroup]])
{
    threadgroup float xs[QMM_BM * QMM_BK];
    threadgroup float ws[QMM_BN * QMM_BK];

    const uint m0 = group_id.y * QMM_BM;
    const uint n0 = group_id.x * QMM_BN;
    const uint per_word = 32u / p.bits;
    const uint words = p.in_features / per_word;
    const uint groups = p.in_features / p.group_size;
    const uint mask = (1u << p.bits) - 1u;
    const uint words_per_tile = QMM_BK / per_word;

    // Simdgroup (row, column) block of 16 x 16 inside the 32 x 32 tile.
    const uint sm = (simd_group / 2u) * 16u;
    const uint sn = (simd_group % 2u) * 16u;
    simdgroup_float8x8 acc[4];
    for (uint f = 0; f < 4; ++f) {
        acc[f] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    }

    for (uint k0 = 0; k0 < p.in_features; k0 += QMM_BK) {
        for (uint e = tid; e < QMM_BM * QMM_BK; e += QMM_THREADS) {
            const uint r = e / QMM_BK;
            const uint c = e % QMM_BK;
            const uint m = m0 + r;
            xs[e] = m < p.rows ? float(x[(ulong)m * p.in_features + k0 + c]) : 0.0f;
        }
        for (uint e = tid; e < QMM_BN * words_per_tile; e += QMM_THREADS) {
            const uint r = e / words_per_tile;
            const uint wc = e % words_per_tile;
            const uint n = n0 + r;
            const uint k = k0 + wc * per_word;
            threadgroup float *dst = ws + r * QMM_BK + wc * per_word;
            if (n < p.out_features) {
                const uint word = weight[(ulong)n * words + k / per_word];
                const uint g = k / p.group_size;
                const float scale = float(scales[(ulong)n * groups + g]);
                const float shift = float(biases[(ulong)n * groups + g]);
                for (uint i = 0; i < per_word; ++i) {
                    dst[i] = scale * float((word >> (i * p.bits)) & mask) + shift;
                }
            } else {
                for (uint i = 0; i < per_word; ++i) {
                    dst[i] = 0.0f;
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < QMM_BK; kk += 8u) {
            simdgroup_float8x8 a[2];
            simdgroup_float8x8 b[2];
            for (uint i = 0; i < 2; ++i) {
                simdgroup_load(a[i], xs + (sm + i * 8u) * QMM_BK + kk, QMM_BK);
            }
            for (uint j = 0; j < 2; ++j) {
                // ws holds W rows (output features); transposed it is the
                // (k, n) operand of X * W^T.
                simdgroup_load(b[j], ws + (sn + j * 8u) * QMM_BK + kk, QMM_BK, ulong2(0, 0), true);
            }
            for (uint i = 0; i < 2; ++i) {
                for (uint j = 0; j < 2; ++j) {
                    simdgroup_multiply_accumulate(acc[i * 2 + j], a[i], b[j], acc[i * 2 + j]);
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    // Stage the tile through `xs` (BM x BN floats) so partial tiles can be
    // written with bounds checks and the layer bias.
    for (uint i = 0; i < 2; ++i) {
        for (uint j = 0; j < 2; ++j) {
            simdgroup_store(acc[i * 2 + j], xs + (sm + i * 8u) * QMM_BN + sn + j * 8u, QMM_BN);
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint e = tid; e < QMM_BM * QMM_BN; e += QMM_THREADS) {
        const uint r = e / QMM_BN;
        const uint c = e % QMM_BN;
        const uint m = m0 + r;
        const uint n = n0 + c;
        if (m < p.rows && n < p.out_features) {
            float value = xs[e];
            if (p.has_bias != 0u) {
                value += float(bias[n]);
            }
            out[(ulong)m * p.out_features + n] = half(value);
        }
    }
}

// Embedding rows of an affine quantized token table, decoded for the ids
// requested. Ids past the table are clamped to its last row: the decoder
// validates prompt ids against the vocabulary before they reach the GPU, and
// an unchecked id must not read outside the weight buffer.
kernel void whisper_affine_embed_f16(
    device const uint *ids [[buffer(0)]],
    device const uint *weight [[buffer(1)]],
    device const half *scales [[buffer(2)]],
    device const half *biases [[buffer(3)]],
    device half *out [[buffer(4)]],
    constant GatherParams &p [[buffer(5)]],
    uint2 position [[thread_position_in_grid]])
{
    const uint k = position.x;
    const uint r = position.y;
    if (k >= p.in_features || r >= p.rows) {
        return;
    }
    const uint row = min(ids[r], p.vocab - 1u);
    const uint per_word = 32u / p.bits;
    const uint words = p.in_features / per_word;
    const uint groups = p.in_features / p.group_size;
    const uint mask = (1u << p.bits) - 1u;
    const uint word = weight[(ulong)row * words + k / per_word];
    const uint code = (word >> ((k % per_word) * p.bits)) & mask;
    const uint g = k / p.group_size;
    const float scale = float(scales[(ulong)row * groups + g]);
    const float shift = float(biases[(ulong)row * groups + g]);
    out[(ulong)r * p.in_features + k] = half(scale * float(code) + shift);
}

// ---------------------------------------------------------------------------
// Scaled dot-product attention, head width 64
// ---------------------------------------------------------------------------

struct SdpaParams {
    uint batch;
    uint heads;
    uint q_len;
    uint kv_len;
    uint q_batch_stride;   // elements between batch items
    uint q_row_stride;     // elements between rows (positions)
    uint k_batch_stride;
    uint k_row_stride;
    uint v_batch_stride;
    uint v_row_stride;
    uint causal;           // 1: key j is visible to query i iff j <= i + causal_offset
    uint causal_offset;
    float scale;           // 1 / sqrt(head_dim)
};

constant constexpr uint SDPA_HEAD_DIM = 64;
constant constexpr uint SDPA_VEC_SIMDGROUPS = 8;   // 256 threads per query row
constant constexpr uint SDPA_BQ = 32;              // query rows per tile
constant constexpr uint SDPA_BK = 32;              // keys per block
constant constexpr uint SDPA_TILE_SIMDGROUPS = 4;  // eight query rows each
constant constexpr uint SDPA_TILE_THREADS = 128;
constant constexpr float SDPA_FLOOR = -1.0e30f;    // finite "no score yet"

inline bool sdpa_visible(constant SdpaParams &p, uint query, uint key) {
    return key < p.kv_len && (p.causal == 0u || key <= query + p.causal_offset);
}

// One query row per threadgroup (the autoregressive decoder step). Eight
// simdgroups split the keys; each keeps a running maximum, normaliser and
// weighted value in registers (two of the 64 dimensions per lane), and the
// partial states are merged once at the end.
kernel void whisper_sdpa_f16_vector(
    device const half *q [[buffer(0)]],
    device const half *k [[buffer(1)]],
    device const half *v [[buffer(2)]],
    device half *out [[buffer(3)]],
    constant SdpaParams &p [[buffer(4)]],
    uint3 group_id [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint simd_group [[simdgroup_index_in_threadgroup]],
    uint simd_lane [[thread_index_in_simdgroup]])
{
    threadgroup float part_max[SDPA_VEC_SIMDGROUPS];
    threadgroup float part_sum[SDPA_VEC_SIMDGROUPS];
    threadgroup float part_out[SDPA_VEC_SIMDGROUPS * SDPA_HEAD_DIM];

    const uint i = group_id.x;
    const uint h = group_id.y;
    const uint b = group_id.z;
    const uint d0 = simd_lane * 2u;
    device const half *q_row =
        q + (ulong)b * p.q_batch_stride + (ulong)i * p.q_row_stride + h * SDPA_HEAD_DIM;
    device const half *k_head = k + (ulong)b * p.k_batch_stride + h * SDPA_HEAD_DIM;
    device const half *v_head = v + (ulong)b * p.v_batch_stride + h * SDPA_HEAD_DIM;
    const float q0 = float(q_row[d0]) * p.scale;
    const float q1 = float(q_row[d0 + 1u]) * p.scale;

    float row_max = SDPA_FLOOR;
    float row_sum = 0.0f;
    float o0 = 0.0f;
    float o1 = 0.0f;
    for (uint j = simd_group; j < p.kv_len; j += SDPA_VEC_SIMDGROUPS) {
        // `j` is uniform across the simdgroup, so is this branch.
        if (!sdpa_visible(p, i, j)) {
            continue;
        }
        device const half *k_row = k_head + (ulong)j * p.k_row_stride;
        const float score = simd_sum(q0 * float(k_row[d0]) + q1 * float(k_row[d0 + 1u]));
        const float next_max = max(row_max, score);
        const float correction = exp(row_max - next_max);
        const float weight = exp(score - next_max);
        device const half *v_row = v_head + (ulong)j * p.v_row_stride;
        o0 = o0 * correction + weight * float(v_row[d0]);
        o1 = o1 * correction + weight * float(v_row[d0 + 1u]);
        row_sum = row_sum * correction + weight;
        row_max = next_max;
    }
    if (simd_lane == 0) {
        part_max[simd_group] = row_max;
        part_sum[simd_group] = row_sum;
    }
    part_out[simd_group * SDPA_HEAD_DIM + d0] = o0;
    part_out[simd_group * SDPA_HEAD_DIM + d0 + 1u] = o1;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid < SDPA_HEAD_DIM) {
        float global_max = SDPA_FLOOR;
        for (uint s = 0; s < SDPA_VEC_SIMDGROUPS; ++s) {
            global_max = max(global_max, part_max[s]);
        }
        float total = 0.0f;
        float value = 0.0f;
        for (uint s = 0; s < SDPA_VEC_SIMDGROUPS; ++s) {
            const float c = exp(part_max[s] - global_max);
            total += part_sum[s] * c;
            value += part_out[s * SDPA_HEAD_DIM + tid] * c;
        }
        const ulong row = (ulong)b * p.q_len + i;
        out[row * (p.heads * SDPA_HEAD_DIM) + h * SDPA_HEAD_DIM + tid] =
            half(total > 0.0f ? value / total : 0.0f);
    }
}

// 32 query rows per threadgroup (encoder self-attention, decoder prefill),
// FlashAttention style: key/value blocks of 32 stream through threadgroup
// memory, scores exist only as one 8 x 32 block per simdgroup, and the output
// rows are rescaled by a diagonal matrix whenever the running maximum moves.
kernel void whisper_sdpa_f16(
    device const half *q [[buffer(0)]],
    device const half *k [[buffer(1)]],
    device const half *v [[buffer(2)]],
    device half *out [[buffer(3)]],
    constant SdpaParams &p [[buffer(4)]],
    uint3 group_id [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint simd_group [[simdgroup_index_in_threadgroup]],
    uint simd_lane [[thread_index_in_simdgroup]])
{
    // Q staging, then the K | V block, then O staging.
    threadgroup float tile[2 * SDPA_BK * SDPA_HEAD_DIM];
    threadgroup float scores[SDPA_TILE_SIMDGROUPS * 8 * SDPA_BK];
    threadgroup float diagonal[SDPA_TILE_SIMDGROUPS * 64];

    const uint D = SDPA_HEAD_DIM;
    const uint q0 = group_id.x * SDPA_BQ;
    const uint h = group_id.y;
    const uint b = group_id.z;
    threadgroup float *s_tile = scores + simd_group * 8u * SDPA_BK;
    threadgroup float *diag = diagonal + simd_group * 64u;
    threadgroup float *k_tile = tile;
    threadgroup float *v_tile = tile + SDPA_BK * D;

    for (uint e = tid; e < SDPA_BQ * D; e += SDPA_TILE_THREADS) {
        const uint r = e / D;
        const uint c = e % D;
        const uint i = q0 + r;
        tile[e] = i < p.q_len
            ? float(q[(ulong)b * p.q_batch_stride + (ulong)i * p.q_row_stride + h * D + c])
            : 0.0f;
    }
    for (uint e = simd_lane; e < 64u; e += 32u) {
        diag[e] = 0.0f;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    simdgroup_float8x8 q_frag[8];
    simdgroup_float8x8 o_frag[8];
    for (uint c = 0; c < 8; ++c) {
        simdgroup_load(q_frag[c], tile + (simd_group * 8u) * D + c * 8u, D);
        o_frag[c] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    }
    const simdgroup_float8x8 zero = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

    // Each lane owns 8 scores of one row: row = lane / 4, columns (lane % 4) * 8.
    const uint row = simd_lane / 4u;
    const uint col0 = (simd_lane % 4u) * 8u;
    const uint query = q0 + simd_group * 8u + row;
    float row_max = SDPA_FLOOR;
    float row_sum = 0.0f;

    // Keys past the last one any row of this tile may see are never loaded.
    uint kv_end = p.kv_len;
    if (p.causal != 0u) {
        const uint last_query = min(q0 + SDPA_BQ, p.q_len) - 1u;
        kv_end = min(kv_end, last_query + p.causal_offset + 1u);
    }

    for (uint k0 = 0; k0 < kv_end; k0 += SDPA_BK) {
        // Every simdgroup is done with the previous block (or with Q staging).
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint e = tid; e < SDPA_BK * D; e += SDPA_TILE_THREADS) {
            const uint r = e / D;
            const uint c = e % D;
            const uint j = k0 + r;
            const bool inside = j < p.kv_len;
            k_tile[e] = inside
                ? float(k[(ulong)b * p.k_batch_stride + (ulong)j * p.k_row_stride + h * D + c])
                : 0.0f;
            v_tile[e] = inside
                ? float(v[(ulong)b * p.v_batch_stride + (ulong)j * p.v_row_stride + h * D + c])
                : 0.0f;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // S = Q K^T for this simdgroup's 8 rows and the block's 32 keys.
        for (uint jb = 0; jb < 4; ++jb) {
            simdgroup_float8x8 s = zero;
            for (uint c = 0; c < 8; ++c) {
                simdgroup_float8x8 kt;
                simdgroup_load(kt, k_tile + (jb * 8u) * D + c * 8u, D, ulong2(0, 0), true);
                simdgroup_multiply_accumulate(s, q_frag[c], kt, s);
            }
            simdgroup_store(s, s_tile + jb * 8u, SDPA_BK);
        }
        simdgroup_barrier(mem_flags::mem_threadgroup);

        float values[8];
        bool visible[8];
        float block_max = SDPA_FLOOR;
        for (uint t = 0; t < 8; ++t) {
            visible[t] = sdpa_visible(p, query, k0 + col0 + t);
            values[t] = s_tile[row * SDPA_BK + col0 + t] * p.scale;
            if (visible[t]) {
                block_max = max(block_max, values[t]);
            }
        }
        // The four lanes of a row differ only in their two lowest lane bits.
        block_max = max(block_max, simd_shuffle_xor(block_max, ushort(1)));
        block_max = max(block_max, simd_shuffle_xor(block_max, ushort(2)));
        const float next_max = max(row_max, block_max);
        const float correction = exp(row_max - next_max);
        float block_sum = 0.0f;
        for (uint t = 0; t < 8; ++t) {
            const float weight = visible[t] ? exp(values[t] - next_max) : 0.0f;
            s_tile[row * SDPA_BK + col0 + t] = weight;
            block_sum += weight;
        }
        block_sum += simd_shuffle_xor(block_sum, ushort(1));
        block_sum += simd_shuffle_xor(block_sum, ushort(2));
        row_sum = row_sum * correction + block_sum;
        row_max = next_max;
        if (simd_lane % 4u == 0u) {
            diag[row * 8u + row] = correction;
        }
        simdgroup_barrier(mem_flags::mem_threadgroup);

        // O = diag(correction) * O + P * V
        simdgroup_float8x8 rescale;
        simdgroup_load(rescale, diag, 8);
        for (uint c = 0; c < 8; ++c) {
            simdgroup_float8x8 rescaled;
            simdgroup_multiply_accumulate(rescaled, rescale, o_frag[c], zero);
            o_frag[c] = rescaled;
        }
        for (uint jb = 0; jb < 4; ++jb) {
            simdgroup_float8x8 pf;
            simdgroup_load(pf, s_tile + jb * 8u, SDPA_BK);
            for (uint c = 0; c < 8; ++c) {
                simdgroup_float8x8 vf;
                simdgroup_load(vf, v_tile + (jb * 8u) * D + c * 8u, D);
                simdgroup_multiply_accumulate(o_frag[c], pf, vf, o_frag[c]);
            }
        }
        simdgroup_barrier(mem_flags::mem_threadgroup);
    }

    // O = diag(1 / row_sum) * O, staged through `tile` once every simdgroup
    // has finished reading the last K | V block.
    if (simd_lane % 4u == 0u) {
        diag[row * 8u + row] = row_sum > 0.0f ? 1.0f / row_sum : 0.0f;
    }
    simdgroup_barrier(mem_flags::mem_threadgroup);
    simdgroup_float8x8 inverse;
    simdgroup_load(inverse, diag, 8);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    threadgroup float *o_tile = tile + simd_group * 8u * D;
    for (uint c = 0; c < 8; ++c) {
        simdgroup_float8x8 normalized;
        simdgroup_multiply_accumulate(normalized, inverse, o_frag[c], zero);
        simdgroup_store(normalized, o_tile + c * 8u, D);
    }
    simdgroup_barrier(mem_flags::mem_threadgroup);
    for (uint e = simd_lane; e < 8u * D; e += 32u) {
        const uint r = e / D;
        const uint c = e % D;
        const uint i = q0 + simd_group * 8u + r;
        if (i < p.q_len) {
            out[((ulong)b * p.q_len + i) * (p.heads * D) + h * D + c] = half(o_tile[e]);
        }
    }
}
