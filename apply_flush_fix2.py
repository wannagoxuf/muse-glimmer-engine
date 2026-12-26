# -*- coding: utf-8 -*-
"""落盘修复补丁 v2（叠加在 v1 上）：双 compat 白名单，救回 4ce4 的 12GB 业务缓存。
- 新签名 = basename 版（compat_add_file，v1 已改）；legacy 签名 = 全路径版（当前参数算出 = 4ce4）
- refresh 同时认两种前缀；read_header 用文件名自带的前缀自校验（兼容两种来源）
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

# -------------------------------------------------- 1) compat 拆双版本
patch("tools/server/server-slot-sched.cpp", [
    (
"""// a file is known by its name, size and time, reading a model to hash it takes too long.
// the directory prefix is deliberately left out: reaching the same files through another path
// (a moved models directory, a symlinked prod root) must not invalidate the on-disk cache.
static void compat_add_file(std::string & buf, const std::string & path) {
    std::error_code ec;
    compat_add(buf, path.empty() ? std::string() : fs::path(path).filename().string());
    compat_add(buf, (uint64_t) (path.empty() ? 0 : fs::file_size(path, ec)));
    compat_add(buf, (int64_t)  (path.empty() ? 0 : fs::last_write_time(path, ec).time_since_epoch().count()));
}

std::string server_prompt_cache_disk_compat(const common_params & params, uint64_t id_tgt, std::optional<uint64_t> id_dft) {""",
"""// a file is known by its name, size and time, reading a model to hash it takes too long.
// the directory prefix is deliberately left out of the current signature: reaching the same files
// through another path (a moved models directory, a symlinked prod root) must not invalidate the
// on-disk cache. full_paths = true gives the pre-12-26 signature, so the caches written before the
// change (same files reached through the same paths) stay readable.
static void compat_add_file_impl(std::string & buf, const std::string & path, bool full_paths) {
    std::error_code ec;
    compat_add(buf, path.empty() ? std::string() : (full_paths ? path : fs::path(path).filename().string()));
    compat_add(buf, (uint64_t) (path.empty() ? 0 : fs::file_size(path, ec)));
    compat_add(buf, (int64_t)  (path.empty() ? 0 : fs::last_write_time(path, ec).time_since_epoch().count()));
}

static void compat_add_file(std::string & buf, const std::string & path) {
    compat_add_file_impl(buf, path, false);
}

static std::string server_prompt_cache_disk_compat_impl(const common_params & params, uint64_t id_tgt, std::optional<uint64_t> id_dft, bool full_paths) {""",
    ),
    (
"""    for (const auto & lora : params.lora_adapters) {
        compat_add_file(buf, lora.path);
        compat_add(buf, lora.scale);
    }

    for (const auto & cvec : params.control_vectors) {
        compat_add_file(buf, cvec.fname);
        compat_add(buf, cvec.strength);
    }
    compat_add(buf, params.control_vector_layer_start);
    compat_add(buf, params.control_vector_layer_end);

    compat_add(buf, (uint8_t) params.swa_full);

    return hash_sha256_hex(buf.data(), buf.size()).substr(0, 16);
}""",
"""    for (const auto & lora : params.lora_adapters) {
        compat_add_file_impl(buf, lora.path, full_paths);
        compat_add(buf, lora.scale);
    }

    for (const auto & cvec : params.control_vectors) {
        compat_add_file_impl(buf, cvec.fname, full_paths);
        compat_add(buf, cvec.strength);
    }
    compat_add(buf, params.control_vector_layer_start);
    compat_add(buf, params.control_vector_layer_end);

    compat_add(buf, (uint8_t) params.swa_full);

    return hash_sha256_hex(buf.data(), buf.size()).substr(0, 16);
}

std::string server_prompt_cache_disk_compat(const common_params & params, uint64_t id_tgt, std::optional<uint64_t> id_dft) {
    return server_prompt_cache_disk_compat_impl(params, id_tgt, id_dft, false);
}

// the signature the files were written with before the path was dropped from it; those files stay
// readable as long as they were made with these parameters through these very paths
std::string server_prompt_cache_disk_compat_legacy(const common_params & params, uint64_t id_tgt, std::optional<uint64_t> id_dft) {
    return server_prompt_cache_disk_compat_impl(params, id_tgt, id_dft, true);
}""",
    ),
    # -------------------------------------------------- 2) 构造函数加 legacy
    (
"""server_prompt_cache_disk::server_prompt_cache_disk(const std::string & dir, const std::string & compat, size_t limit_size, bool has_mtmd)
        : dir(dir), compat(compat), limit_size(limit_size), has_mtmd(has_mtmd), lock_path((this->dir / ".lock").string()) {""",
"""server_prompt_cache_disk::server_prompt_cache_disk(const std::string & dir, const std::string & compat, const std::string & compat_legacy, size_t limit_size, bool has_mtmd)
        : dir(dir), compat(compat), compat_legacy(compat_legacy), limit_size(limit_size), has_mtmd(has_mtmd), lock_path((this->dir / ".lock").string()) {""",
    ),
    # -------------------------------------------------- 3) refresh 白名单双前缀
    (
"""        if (string_starts_with(name, compat + "-")) {""",
"""        // both the current signature and the pre-12-26 one (files written through the very same
        // paths before the directory prefix was dropped from the signature)
        if (string_starts_with(name, compat + "-") || string_starts_with(name, compat_legacy + "-")) {""",
    ),
    # -------------------------------------------------- 4) read_header 用文件名前缀自校验
    (
"""                try {
                    std::ifstream in(file.path(), std::ios::binary);
                    read_header(in, compat, has_mtmd, entry);""",
"""                try {
                    std::ifstream in(file.path(), std::ios::binary);
                    read_header(in, name.substr(0, 16), has_mtmd, entry);""",
    ),
])

# -------------------------------------------------- 5) 头文件
patch("tools/server/server-slot-sched.h", [
    (
"""std::string server_prompt_cache_disk_compat(const common_params & params, uint64_t id_tgt, std::optional<uint64_t> id_dft);""",
"""std::string server_prompt_cache_disk_compat(const common_params & params, uint64_t id_tgt, std::optional<uint64_t> id_dft);

// the pre-12-26 signature (full paths); files written with it through the same paths stay readable
std::string server_prompt_cache_disk_compat_legacy(const common_params & params, uint64_t id_tgt, std::optional<uint64_t> id_dft);""",
    ),
])

# -------------------------------------------------- 6) server-context 构造点
patch("tools/server/server-context.cpp", [
    (
"""                prompt_cache->disk = std::make_unique<server_prompt_cache_disk>(
                        params_base.cache_disk_path, server_prompt_cache_disk_compat(params_base, id_tgt, id_dft), limit_size, mctx != nullptr);""",
"""                prompt_cache->disk = std::make_unique<server_prompt_cache_disk>(
                        params_base.cache_disk_path, server_prompt_cache_disk_compat(params_base, id_tgt, id_dft),
                        server_prompt_cache_disk_compat_legacy(params_base, id_tgt, id_dft), limit_size, mctx != nullptr);""",
    ),
])

print("ALL OK")
