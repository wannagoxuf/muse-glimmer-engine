// M33b 池化 host 侧单元验证（不占 GPU）
// 编译：g++ -std=c++17 -I . -I common -I ggml/include -I src m33b_pool_test.cpp -L build/bin -lllama-common -o m33b_pool_test
#include "common/common.h"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>

static double now_s() {
    using namespace std::chrono;
    return duration<double>(steady_clock::now().time_since_epoch()).count();
}

int main() {
    const size_t MiB = 1024ull * 1024;
    const size_t GiB = 1024ull * MiB;
    int fails = 0;
    auto check = [&](bool ok, const char * name) {
        printf("[%s] %s\n", ok ? "PASS" : "FAIL", name);
        if (!ok) {
            fails++;
        }
    };

    // T1 首次 take：新 mmap + MADV_HUGEPAGE + memset 预触，4.5 GiB 应在秒级内（fault 路径会到 6-8 s）
    double t0 = now_s();
    uint8_t * a = common_state_pool_take((size_t) (4.5 * GiB));
    double t1 = now_s();
    check(a != nullptr, "T1a take(4.5GiB) non-null");
    printf("       first take (mmap+touch 4.5GiB): %.3f s (expect < 1.5 s)\n", t1 - t0);
    check((t1 - t0) < 1.5, "T1b first-take within 1.5 s (pre-touch works)");

    // T2 热页写：向返回的缓冲写满 4.5 GiB，应达到 GB/s 级（fault-bound 会掉到 <1 GB/s）
    t0 = now_s();
    memset(a, 0xAB, (size_t) (4.5 * GiB));
    t1 = now_s();
    double gbs = (4.5 * GiB) / (t1 - t0) / GiB;
    printf("       warm-page memset: %.2f GB/s (expect > 3)\n", gbs);
    check(gbs > 3.0, "T2 memset into pooled buffer > 3 GB/s");

    // T3 give 后 take 更小尺寸（4.2 GiB）→ 应命中同一块（n/4 容差内，a 复用，指针相同）
    common_state_pool_give(a, (size_t) (4.5 * GiB));
    uint8_t * b = common_state_pool_take((size_t) (4.2 * GiB));
    printf("       reuse: a=%p b=%p %s\n", (void*) a, (void*) b, a == b ? "(same block)" : "(different)");
    check(a == b, "T3 smaller take reuses the pooled block");

    // T4 大块不被小请求吃掉：give 大块，take 81.5 MiB（checkpoint 量级）→ 新块，非 a/b
    common_state_pool_give(b, (size_t) (4.2 * GiB));
    uint8_t * c = common_state_pool_take(81 * MiB + 512 * 1024);
    check(c != nullptr && c != b, "T4 small checkpoint take does not pin the big archive block");

    // T5 give 按元素数（4.2G）但块头记真实尺寸（4.5G）→ 块仍能服务 4.5G 请求（不缩水）
    uint8_t * d = common_state_pool_take((size_t) (4.5 * GiB));
    printf("       full-size reuse: b=%p d=%p %s\n", (void*) b, (void*) d, b == d ? "(same block)" : "(different)");
    check(d == b, "T5 give-with-element-count keeps the block reusable at full size");
    common_state_pool_give(c, 81 * MiB + 512 * 1024);
    common_state_pool_give(d, (size_t) (4.5 * GiB));

    printf("\n%s (%d fail)\n", fails == 0 ? "ALL PASS" : "HAS FAILURES", fails);
    return fails == 0 ? 0 : 1;
}
