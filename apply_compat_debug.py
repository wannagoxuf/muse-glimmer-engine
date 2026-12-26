# -*- coding: utf-8 -*-
"""诊断补丁：启动时打印 compat/compat_legacy 与目录里的文件前缀分布，定案 legacy 不匹配的原因。"""
import io

ROOT = "/D/home/wannago/work/glimmer-turbo-tp2-m22/llama.cpp/"

def patch(path, subs):
    p = ROOT + path
    s = io.open(p, encoding="utf-8").read()
    for i, (old, new) in enumerate(subs):
        assert s.count(old) == 1, "anchor %d in %s: count=%d\n---\n%s" % (i, path, s.count(old), old[:200])
        s = s.replace(old, new)
    io.open(p, "w", encoding="utf-8", newline="\n").write(s)
    print("patched %s (%d subs)" % (path, len(subs)))

patch("tools/server/server-slot-sched.cpp", [
    (
"""    common_file_lock lock(lock_path);
    if (!lock.acquire()) {
        return;
    }
    refresh();""",
"""    common_file_lock lock(lock_path);
    if (!lock.acquire()) {
        return;
    }
    {
        // [compat-debug] one line per distinct file-name prefix, to see which signatures are on disk
        std::map<std::string, int> prefixes;
        std::error_code ec;
        for (const auto & file : fs::directory_iterator(dir, ec)) {
            if (!file.is_regular_file(ec)) {
                continue;
            }
            const std::string name = file.path().filename().string();
            if (name.size() > 16) {
                prefixes[name.substr(0, 16)]++;
            }
        }
        SRV_WRN(" [compat-debug] compat=%s legacy=%s dir=%s\\n", compat.c_str(), compat_legacy.c_str(), this->dir.string().c_str());
        for (const auto & kv : prefixes) {
            SRV_WRN(" [compat-debug]   prefix %s: %d files\\n", kv.first.c_str(), kv.second);
        }
    }
    refresh();""",
    ),
])

patch("tools/server/server-slot-sched.cpp", [
    (
"""#include <algorithm>
#include <cstdint>""",
"""#include <algorithm>
#include <cstdint>
#include <map>""",
    ),
])

print("ALL OK")
