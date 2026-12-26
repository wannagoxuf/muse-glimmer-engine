# -*- coding: utf-8 -*-
"""M25 B2: 草稿树批的 KQ mask 也搬到设备端（扩展 GGML_OP_ATTN_MASK_BUILD，flags bit4=树批）。

- ggml.h / ggml.c：a 表尾段加树表（每 token 4 个 I32：pos/cell/祖先位图 0-31/32-63），断言与契约注释
- smallops.cu：kernel 加树分支（每块把「列→树 token」预扫进共享内存，行内查祖先位图），op 入口传 n_tokens
- llama-graph.cpp：门控允许树批（≤64 token、非 2D、单序列）、flags bit4、can_reuse 与构图尺寸公式
- llama-kv-cache.cpp：set_input_attn_mask_gpu 填树表；verify 参考生成补 tree 隐藏
- llama-context.cpp：form_count 扩到 [32][8]（flags 现在占 5 位）
"""
import io

ROOT = "/D/home/wannago/work/glimmer-turbo-tp2-m22/llama.cpp/"

def patch(path, subs):
    p = ROOT + path
    s = io.open(p, encoding="utf-8").read()
    for i, (old, new) in enumerate(subs):
        assert s.count(old) == 1, "anchor %d in %s: count=%d\n---\n%s" % (i, path, s.count(old), old[:200])
        s = s.replace(old, new)
    io.open(p, "w", encoding="utf-8", newline="\n").write(s)
    print("patched %-42s (%d subs)" % (path, len(subs)))

# ---------------------------------------------------------------- 1) ggml.h 契约注释
patch("ggml/include/ggml.h", [
    (
"""    //              sequences of the batch; when flags bit 1 again [n_tokens] x 2: x then y of the token
    //   cell_seq [n_seqs * ((n_kv + 31)/32)] I32: one occupancy bitset per sequence of the batch
    //              (bit c set when cell c carries the sequence)
    //   result [n_rows, n_tokens/n_slices, 1, n_slices] F16: 0 where the token sees the column, -INF elsewhere
    // op_params: 0 = n_kv, 1 = n_tokens, 2 = n_seqs, 3 = n_swa, 4 = swa_type,
    //            5 = flags (bit 0: causal, bit 1: M-RoPE 2D, bit 2: non-causal SWA_FULL,
    //            bit 3: every slice holds the cells of a single sequence, the bitsets are not read)""",
"""    //              sequences of the batch; when flags bit 1 again [n_tokens] x 2: x then y of the token;
    //            when flags bit 4 (draft tree, at most 64 tokens, never with bit 1) [n_tokens] x 4:
    //              position of the token, cell of the token (the mask column hidden for the tokens it is
    //              not an ancestor of), ancestor bits 0-31, ancestor bits 32-63
    //   cell_seq [n_seqs * ((n_kv + 31)/32)] I32: one occupancy bitset per sequence of the batch
    //              (bit c set when cell c carries the sequence)
    //   result [n_rows, n_tokens/n_slices, 1, n_slices] F16: 0 where the token sees the column, -INF elsewhere
    // op_params: 0 = n_kv, 1 = n_tokens, 2 = n_seqs, 3 = n_swa, 4 = swa_type,
    //            5 = flags (bit 0: causal, bit 1: M-RoPE 2D, bit 2: non-causal SWA_FULL,
    //            bit 3: every slice holds the cells of a single sequence, the bitsets are not read,
    //            bit 4: the batch is a draft tree, the a table ends with the tree table)""",
    ),
])

# ---------------------------------------------------------------- 2) ggml.c 断言
patch("ggml/src/ggml.c", [
    (
"""    const int64_t is_2d = (flags >> 1) & 1;

    GGML_ASSERT(a->ne[0] == n_kv*(1 + 2*is_2d) + n_seqs + 2*n_tokens*(1 + is_2d));
    GGML_ASSERT(cell_seq->ne[0] == n_seqs * ((n_kv + 31)/32));""",
"""    const int64_t is_2d = (flags >> 1) & 1;

    GGML_ASSERT(!(flags & 16) || (!is_2d && n_tokens <= 64));
    GGML_ASSERT(a->ne[0] == n_kv*(1 + 2*is_2d) + n_seqs + 2*n_tokens*(1 + is_2d) + ((flags & 16) ? 4*n_tokens : 0));
    GGML_ASSERT(cell_seq->ne[0] == n_seqs * ((n_kv + 31)/32));""",
    ),
])

# ---------------------------------------------------------------- 3) smallops.cu kernel + op 入口
patch("ggml/src/ggml-cuda/smallops.cu", [
    # 3a. kernel 头注释
    (
"""// set_input_attn_mask_impl (llama-kv-cache.cpp): padding / empty cell / foreign sequence / causal /
// M-RoPE 2D tie-break / SWA. The gate at the llama-graph call site keeps the host path for the forms
// the kernel does not implement: draft trees, attention scopes, alibi.""",
"""// set_input_attn_mask_impl (llama-kv-cache.cpp): padding / empty cell / foreign sequence / causal /
// M-RoPE 2D tie-break / SWA, then the tree of flags bit 4 (a verbatim port of set_input_attn_mask_tree:
// a tree cell is visible only to its ancestors). The gate at the llama-graph call site keeps the host
// path for the forms the kernel does not implement: draft trees of more than 64 tokens, attention
// scopes, alibi.""",
    ),
    # 3b. 签名加 n_tree + 共享数组
    (
"""        const int off_x, const int off_y, const int off_posmin, const int off_tok, const int off_tok2d,
        const int n_swa, const int swa_type, const int flags) {
    __shared__ int s_j[TPB];
    __shared__ int s_p0[TPB];
    __shared__ int s_x[TPB];
    __shared__ int s_y[TPB];""",
"""        const int off_x, const int off_y, const int off_posmin, const int off_tok, const int off_tok2d,
        const int n_swa, const int swa_type, const int flags, const int n_tree) {
    __shared__ int s_j[TPB];
    __shared__ int s_p0[TPB];
    __shared__ int s_x[TPB];
    __shared__ int s_y[TPB];
    __shared__ int s_tk[TPB];   // flags bit 4: the tree token whose cell this column holds, or -1""",
    ),
    # 3c. tree 变量 + 树列扫描
    (
"""    const bool swa_full = (flags & 4) != 0;
    const bool single   = (flags & 8) != 0;

    int j = -1;
    if (c < n_rows) {
        j = rows[s*n_rows + c];
    }
    const bool live = j >= 0 && a[j] >= 0;   // not padding, not an empty cell

    s_j[tx]  = live ? j : -1;
    s_p0[tx] = live ? a[j] : -1;
    s_x[tx]  = live && is_2d ? a[off_x + j] : 0;
    s_y[tx]  = live && is_2d ? a[off_y + j] : 0;
    __syncthreads();""",
"""    const bool swa_full = (flags & 4) != 0;
    const bool single   = (flags & 8) != 0;
    const bool tree     = (flags & 16) != 0;

    int j = -1;
    if (c < n_rows) {
        j = rows[s*n_rows + c];
    }
    const bool live = j >= 0 && a[j] >= 0;   // not padding, not an empty cell

    s_j[tx]  = live ? j : -1;
    s_p0[tx] = live ? a[j] : -1;
    s_x[tx]  = live && is_2d ? a[off_x + j] : 0;
    s_y[tx]  = live && is_2d ? a[off_y + j] : 0;
    s_tk[tx] = -1;
    if (tree && live) {
        // the tree table rides behind the token table (off_tok2d, the batch is never 2D then):
        // position, cell, ancestor bits 0-31 and 32-63 of every token
        const int off_tree = off_tok2d;
        for (int k = 0; k < n_tree; ++k) {
            if (a[off_tree + 4*k + 1] == j) {
                s_tk[tx] = k;
                break;
            }
        }
    }
    __syncthreads();""",
    ),
    # 3d. token 循环内的树判定
    (
"""            if (!keep) {
                result = -INFINITY;
            }
        }

        if (c < n_rows) {
            out[(int64_t) i*ld + c] = result;
        }""",
"""            if (!keep) {
                result = -INFINITY;
            }
        }

        if (tree && cj >= 0 && s_tk[tx] >= 0) {
            // a tree cell is visible only to its ancestors (set_input_attn_mask_tree on the host)
            const int tk    = s_tk[tx];
            const int wsel  = tk < 32 ? a[off_tok2d + 4*i + 2] : a[off_tok2d + 4*i + 3];
            if (!((wsel >> (tk & 31)) & 1)) {
                result = -INFINITY;
            }
        }

        if (c < n_rows) {
            out[(int64_t) i*ld + c] = result;
        }""",
    ),
    # 3e. op 入口传 n_tokens
    (
"""        off_x, off_y, off_posmin, off_tok, off_tok2d,
        ggml_get_op_params_i32(dst, 3), ggml_get_op_params_i32(dst, 4), ggml_get_op_params_i32(dst, 5));
    CUDA_CHECK(cudaGetLastError());
}

int ggml_cuda_try_fuse_smallops""",
"""        off_x, off_y, off_posmin, off_tok, off_tok2d,
        ggml_get_op_params_i32(dst, 3), ggml_get_op_params_i32(dst, 4), ggml_get_op_params_i32(dst, 5), n_tokens);
    CUDA_CHECK(cudaGetLastError());
}

int ggml_cuda_try_fuse_smallops""",
    ),
])

# ---------------------------------------------------------------- 4) llama-graph.cpp
patch("src/llama-graph.cpp", [
    # 4a. 文件头注释
    (
"""// CPU and uploading it. Default off; the gate at build_attn_inp_attn_mask restricts the op to the
// forms the CUDA kernel implements (flash attention over K/V row lists, no draft tree, no attention
// scopes, no alibi).""",
"""// CPU and uploading it. Default off; the gate at build_attn_inp_attn_mask restricts the op to the
// forms the CUDA kernel implements (flash attention over K/V row lists, no attention scopes, no
// alibi; draft trees in the form the kernel implements, M25 B2).""",
    ),
    # 4b. 门控
    (
"""// Whether the KQ mask of this ubatch is built on the device (the caller is on the K/V row list path).
// The gate must stay in sync with smallops_attn_mask_build: the F16 mask of flash attention, no draft
// tree (the host path also hides the non-ancestors of the tree), no attention scopes, no alibi.
static bool llm_graph_mask_on_gpu(
        const llama_kv_cache_context * mctx,
        const llama_ubatch & ubatch,
        const llama_cparams & cparams) {
    return llm_graph_use_gpu_mask() && cparams.flash_attn && !ubatch.tree_parent && !ubatch.attn_scope &&
        !mctx->get_use_alibi();
}""",
"""// Whether the KQ mask of this ubatch is built on the device (the caller is on the K/V row list path).
// The gate must stay in sync with smallops_attn_mask_build: the F16 mask of flash attention, no
// attention scopes, no alibi; draft trees only in the form the kernel implements (at most 64 tokens,
// no M-RoPE 2D, a single sequence — flags bit 4, the kernel then also hides the non-ancestors).
static bool llm_graph_mask_on_gpu(
        const llama_kv_cache_context * mctx,
        const llama_ubatch & ubatch,
        const llama_cparams & cparams) {
    return llm_graph_use_gpu_mask() && cparams.flash_attn && !ubatch.attn_scope && !mctx->get_use_alibi() &&
        (!ubatch.tree_parent || (ubatch.n_tokens <= 64 && !ubatch.is_pos_2d() && ubatch.n_seqs_unq == 1));
}""",
    ),
    # 4c. flags 注释 + 本体
    (
"""    return (causal ? 1 : 0) | (is_2d ? 2 : 0) |
        (mctx->get_non_causal_type() == LLAMA_NON_CAUSAL_TYPE_SWA_FULL ? 4 : 0) | (single_seq ? 8 : 0);
}""",
"""    // bit 4: the batch is a draft tree in the form the kernel implements (same condition as the gate)
    const bool tree = ubatch.tree_parent && ubatch.n_tokens <= 64 && !is_2d && ubatch.n_seqs_unq == 1;

    return (causal ? 1 : 0) | (is_2d ? 2 : 0) |
        (mctx->get_non_causal_type() == LLAMA_NON_CAUSAL_TYPE_SWA_FULL ? 4 : 0) | (single_seq ? 8 : 0) |
        (tree ? 16 : 0);
}""",
    ),
    # 4d. can_reuse 尺寸公式
    (
"""    if (attn_mask.gpu_raw) {
        const int64_t n_kv   = mctx->get_n_kv();
        const int64_t n_seqs = ubatch.n_seqs_unq;
        const int64_t n_2d   = ubatch.is_pos_2d() ? 1 : 0;

        res &= attn_mask.gpu_raw->ne[0]  == n_kv*(1 + 2*n_2d) + n_seqs + 2*n_tokens*(1 + n_2d);
        res &= attn_mask.gpu_seqs->ne[0] == n_seqs * ((n_kv + 31)/32);
        // the flags are baked into the node: a batch with another form (f.ex. several sequences in one slice) needs its own graph
        res &= attn_mask.gpu_flags == llm_graph_mask_flags(mctx, ubatch, cparams);
    }""",
"""    if (attn_mask.gpu_raw) {
        const int64_t n_kv   = mctx->get_n_kv();
        const int64_t n_seqs = ubatch.n_seqs_unq;
        const int64_t n_2d   = ubatch.is_pos_2d() ? 1 : 0;
        const int32_t flags  = llm_graph_mask_flags(mctx, ubatch, cparams);

        res &= attn_mask.gpu_raw->ne[0]  == n_kv*(1 + 2*n_2d) + n_seqs + 2*n_tokens*(1 + n_2d) + ((flags & 16) ? 4*n_tokens : 0);
        res &= attn_mask.gpu_seqs->ne[0] == n_seqs * ((n_kv + 31)/32);
        // the flags are baked into the node: a batch with another form (f.ex. several sequences in one slice) needs its own graph
        res &= attn_mask.gpu_flags == flags;
    }""",
    ),
    # 4e. 构图注释 + 尺寸
    (
"""        //   - flash attention (the F16 mask); the host path keeps F32
        //   - no draft tree, no attention scopes, no alibi
        // The window type is passed to the kernel, every llama_swa_type is implemented.""",
"""        //   - flash attention (the F16 mask); the host path keeps F32
        //   - draft trees only in the form the kernel implements (flags bit 4), no attention scopes, no alibi
        // The window type is passed to the kernel, every llama_swa_type is implemented.""",
    ),
    (
"""            attn_mask.gpu_raw  = ggml_new_tensor_1d(ctx, GGML_TYPE_I32, n_kv*(1 + 2*is_2d) + n_seqs + 2*n_tokens*(1 + is_2d));""",
"""            attn_mask.gpu_raw  = ggml_new_tensor_1d(ctx, GGML_TYPE_I32,
                    n_kv*(1 + 2*is_2d) + n_seqs + 2*n_tokens*(1 + is_2d) + ((flags & 16) ? 4*n_tokens : 0));""",
    ),
])

# ---------------------------------------------------------------- 5) llama-kv-cache.cpp
patch("src/llama-kv-cache.cpp", [
    # 5a. 树表填充（插在 2D 段之后）
    (
"""    // with M-RoPE 2D [n_tokens] x 2: x, y of the token
    if (is_2d) {
        int32_t * t2 = tok + 2*n_tokens;
        for (uint32_t i = 0; i < ubatch->n_tokens; ++i) {
            const llama_seq_id seq_id = ubatch->seq_id[i][0];
            const uint32_t      iq     = attn_mask.block_uniform ? seq_first[seq_id] : i;

            t2[2*i + 0] = ubatch->pos[iq + 2*ubatch->n_tokens];
            t2[2*i + 1] = ubatch->pos[iq + ubatch->n_tokens];
        }
    }""",
"""    // with M-RoPE 2D [n_tokens] x 2: x, y of the token
    if (is_2d) {
        int32_t * t2 = tok + 2*n_tokens;
        for (uint32_t i = 0; i < ubatch->n_tokens; ++i) {
            const llama_seq_id seq_id = ubatch->seq_id[i][0];
            const uint32_t      iq     = attn_mask.block_uniform ? seq_first[seq_id] : i;

            t2[2*i + 0] = ubatch->pos[iq + 2*ubatch->n_tokens];
            t2[2*i + 1] = ubatch->pos[iq + ubatch->n_tokens];
        }
    }

    // draft tree [n_tokens] x 4: position of the token, cell of the token (the mask column hidden for
    // the tokens it is not an ancestor of), ancestor bits 0-31 and 32-63 — the same table the host path
    // fills for ggml_tree_mask (see set_input_attn_mask). The gate only lets trees of at most 64 tokens
    // through, the kernel reads the table when flags bit 4 is set.
    if (ubatch->tree_parent) {
        GGML_ASSERT(!is_2d && n_tokens <= 64 && last_cells.size() == (size_t) n_tokens);

        int32_t * tr = a + n_kv*(1 + 2*is_2d) + n_seqs + 2*n_tokens*(1 + is_2d);

        uint64_t anc[64];
        for (uint32_t i = 0; i < ubatch->n_tokens; ++i) {
            const int32_t p = ubatch->tree_parent[i];
            GGML_ASSERT(ubatch->pos[i] >= ubatch->pos[0]);
            anc[i] = (p >= 0 ? anc[p] : 0) | 1ull << i;

            tr[4*i + 0] = ubatch->pos[i];
            tr[4*i + 1] = last_cells[i].second;
            tr[4*i + 2] = (int32_t) (uint32_t) anc[i];
            tr[4*i + 3] = (int32_t) (uint32_t) (anc[i] >> 32);
        }
    }""",
    ),
    # 5b. verify 参考补 tree 隐藏
    (
"""        set_input_attn_mask_impl<ggml_fp16_t>(args, (ggml_fp16_t *) ref.data.data(), (attn_mask.gpu_flags & 1) != 0);
        llama_mask_verify_push(std::move(ref));""",
"""        set_input_attn_mask_impl<ggml_fp16_t>(args, (ggml_fp16_t *) ref.data.data(), (attn_mask.gpu_flags & 1) != 0);
        if (ubatch->tree_parent) {
            set_input_attn_mask_tree<ggml_fp16_t>(args, last_cells, (ggml_fp16_t *) ref.data.data());
        }
        llama_mask_verify_push(std::move(ref));""",
    ),
])

# ---------------------------------------------------------------- 6) llama-context.cpp form_count 扩位
patch("src/llama-context.cpp", [
    (
"""    static int64_t form_count[16][8] = {};   // [flags & 15][n_slices]: which mask forms were checked""",
"""    static int64_t form_count[32][8] = {};   // [flags & 31][n_slices]: which mask forms were checked""",
    ),
    (
"""        form_count[((const int32_t *) t->op_params)[5] & 15][t->ne[3] < 8 ? t->ne[3] : 7]++;""",
"""        form_count[((const int32_t *) t->op_params)[5] & 31][t->ne[3] < 8 ? t->ne[3] : 7]++;""",
    ),
    (
"""        for (int f = 0; f < 16; ++f) {""",
"""        for (int f = 0; f < 32; ++f) {""",
    ),
])

print("ALL OK")
