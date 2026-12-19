#!/bin/bash
# 日月端到端回归：遍历 示例/*.心，用自举编译器 日月.exe 编译并运行，
# 与 示例/<名>.期望 比对（无 .期望 的用例只要编译成功且退出码为 0 即通过）。
# 结果同时打印到控制台并固化到 阶段/回归.log；末尾按门禁判定退出码。
# 支持 Windows(MSYS2/MinGW) 与 Linux 两个宿主：工具链一律取自 riyue 源码树
# 构建的本地化 LLVM（Windows → llvm-build，Linux → llvm-build-linux）。
cd "$(dirname "$0")" || exit 9

case "$(uname -s)" in
    Linux)
        export PATH=/usr/bin:/bin:$PATH
        LLVM_BIN=/mnt/d/src/riyue/rylang/llvm/llvm-build-linux/bin
        RT_LIBS="-lpthread -ldl -lm"
        OUT_EXE=./out_t
        SELFTEST_EXE=./_rt_selftest.exe
        C_SHARED_FLAGS="-fPIC"
        ;;
    *)
        LLVM_BIN=/d/src/riyue/rylang/llvm/llvm-build/bin
        export PATH="$LLVM_BIN:/usr/bin:/bin:/mingw64/bin:$PATH"
        export MSYS_NO_PATHCONV=1
        RT_LIBS="-lws2_32 -lm"
        OUT_EXE=./out_t.exe
        SELFTEST_EXE=./_rt_selftest.exe
        C_SHARED_FLAGS=""
        # 原生 clang 只认 Windows 风格路径：把 TMP/TEMP 指到仓库根下的 ASCII 临时目录。
        # rysys 环境没有 cygpath，用 pwd -W 取 Windows 形式路径。
        mkdir -p _tmp
        export TMP="$(cd _tmp && pwd -W)"
        export TEMP="$TMP"
        export TMPDIR="$PWD/_tmp"
        # rysys 映射的 /usr/bin/timeout 属于 Cygwin，跨这一跳会剥掉 TMP/TEMP/TMPDIR/
        # COMSPEC/OS。保留系统 timeout（自身不派生 sleep），在它内部用 env 显式补回
        # 这些变量；不要自研 bash 看门狗，rysys 下 kill 无法可靠回收其子进程。
        timeout() {
            local secs="$1"; shift
            /usr/bin/timeout "$secs" /usr/bin/env \
                "TMP=$TMP" "TEMP=$TEMP" "TMPDIR=$TMPDIR" \
                "PATH=$PATH" "OS=${OS:-Windows_NT}" \
                "COMSPEC=${COMSPEC:-C:\\Windows\\System32\\cmd.exe}" \
                "MSYS_NO_PATHCONV=1" "MSYS2_ARG_CONV_EXCL=*" "$@"
        }
        ;;
esac

# rysys 自带 busybox（构建产物 ../usr/bin 下的 diff / cmp applet）：追加到 PATH 末尾，
# 只在宿主没装 diffutils 时被用到；该目录不存在时静默跳过。
if [ -x ../usr/bin/diff ] && [ -x ../usr/bin/cmp ]; then
    PATH="$PATH:$(cd ../usr/bin && pwd -W)"
    export PATH
fi

# rysys（D:\msys2）默认不带 diffutils：缺少 diff/cmp 时补齐最小实现，
# 否则依赖它们的断言会假失败（跳转、库发射一致性），析构IR 则会静默假通过。
# 判定一律走 sha256sum（rysys 自带 coreutils），不做逐行差异。
if ! command -v cmp > /dev/null 2>&1; then
    cmp() {
        local a="" b="" arg h1="" h2=""
        for arg in "$@"; do
            case "$arg" in
                -*) ;;
                *) if [ -z "$a" ]; then a=$arg; else b=$arg; fi ;;
            esac
        done
        read -r h1 _ < <(sha256sum "$a" 2>/dev/null)
        read -r h2 _ < <(sha256sum "$b" 2>/dev/null)
        [ -n "$h1" ] && [ "$h1" = "$h2" ]
    }
fi
if ! command -v diff > /dev/null 2>&1; then
    diff() {
        # 只支撑 -q / -u 的「是否相同」判定；-u 无法产出逐行差异，仅提示。
        local a="" b="" arg u=0
        for arg in "$@"; do
            case "$arg" in
                -u) u=1 ;;
                -*) ;;
                *) if [ -z "$a" ]; then a=$arg; else b=$arg; fi ;;
            esac
        done
        cmp "$a" "$b" && return 0
        [ "$u" = "1" ] && echo "（未安装 diffutils：$a 与 $b 不同，无法输出逐行差异）"
        return 1
    }
fi

# C 互操作的目标文件必须与日月产物使用同一套 libc。日月默认链接 musl（产物零 msvcrt
# 导入），而宿主 clang 编出的 .o 会引用 mingw 的 __mingw_printf；两者混链必然未定义符号。
# 故默认 musl 时改用 musl 头 + x86_64-pc-riyue 目标编译 C 侧对象；RY_LIBC=newlib 时维持原样。
C_INTEROP_CFLAGS=""
if [ "$(uname -s)" != "Linux" ] && [ "${RY_LIBC:-}" != "newlib" ]; then
    for cand in ../../rysys/构建/musl-riyue/musl ../rysys/构建/musl-riyue/musl rysys/构建/musl-riyue/musl; do
        if [ -f "$cand/lib/libc.a" ]; then
            C_INTEROP_CFLAGS="--target=x86_64-pc-riyue -nostdinc -D_WIN32 -I$cand/include -I$cand/win32"
            break
        fi
    done
    if [ -z "$C_INTEROP_CFLAGS" ]; then
        echo "WARN: 未找到 musl 安装树，C 互操作自测按宿主 clang 编译（可能与 musl 产物链接失败）"
    fi
fi

# 门禁：全量跑时 Pass 不得低于用例总数，Fail 必须为 0（当前 示例/*.心 共 235 个 + 库发射一致性 1 项 = 236）。
# 约束：本脚本必须单独串行运行——不得与其他编译/回归任务并发（两份 LLVM 工具链
# 同时压提交内存会触发 MSYS2 fork 半残 + 整机 bugcheck 0xEF，见 守卫 注释）。
#
# 用法：
#   ./run_tests.sh               全量：含专项自测，门禁 Pass >= MIN_PASS 且 Fail = 0
#   ./run_tests.sh --分片 1/8    只跑第 1 片：示例按文件名排序切块，跳过专项自测，
#                                门禁 = 本片全过（Pass = 本片用例数、Fail = 0）
#
# 分片用意：单次风险面从 225 例收缩到 1/N；配合 限流运行.ps1 的 Job Object 硬上限
# （串行执行时作业上限≈单用例上限），一片里的用例作恶只会拖垮这一片，不会拖垮整机。
MIN_PASS=236
LOG=阶段/回归.log

# 分片参数（变量名用 ASCII：bash 的变量名不保证支持多字节，函数名可以）
SHARD_INDEX=0
SHARD_TOTAL=1
while [ $# -gt 0 ]; do
    case "$1" in
        --分片)
            shift
            SHARD_ARG=${1:-}
            case "$SHARD_ARG" in
                [0-9]*/[0-9]*) ;;
                *) echo "用法: $0 [--分片 K/N]" >&2; exit 2 ;;
            esac
            SHARD_INDEX=${SHARD_ARG%%/*}
            SHARD_TOTAL=${SHARD_ARG##*/}
            if [ "$SHARD_TOTAL" -lt 1 ] || [ "$SHARD_INDEX" -lt 1 ] || [ "$SHARD_INDEX" -gt "$SHARD_TOTAL" ]; then
                echo "分片参数非法: $SHARD_ARG（要求 1 <= K <= N）" >&2
                exit 2
            fi
            shift
            ;;
        -h|--帮助)
            echo "用法: $0 [--分片 K/N]"
            exit 0
            ;;
        *)
            echo "未知参数: $1（用法: $0 [--分片 K/N]）" >&2
            exit 2
            ;;
    esac
done
if [ "$SHARD_TOTAL" -gt 1 ]; then
    LOG=阶段/回归_$SHARD_INDEX-$SHARD_TOTAL.log
fi

PASS=0
FAIL=0
FAIL_LIST=""
# 历史：自举前端曾在 30-50KB 源码上超线性变慢（O(n²)）。根因是 读取文件 的缓冲区被
# 登记为「静态缓冲」，字符码/子串 对静态缓冲一律从串首扫描。2026-12-15 修复后
# 64KB 源码仅数秒；1800s 仅作为死循环兜底保留。
TIMEOUT_COMPILE=1800
TIMEOUT_RUN=30
COMPILE_RETRY=2

# 清理编译残留的产物，避免文件锁导致后续编译卡住。
# Windows 不再调用 PowerShell/System32；rysys 的进程枚举在脚本管道里会挂起，
# 超时回收交给系统 timeout，这里只做零进程开销的字面量产物删除。
清理产物() {
    rm -f out_t out_t.exe out_t.ll out_t.s out_t.o
}

清理残留() {
    清理产物
}

# 提交内存守卫：LLVM 工具链在个别重用例上会短时吃满提交额度，耗尽后 MSYS2 fork
# 只拷贝一半（0xC000012D / Win32 error 299），关键系统进程被牵连 → bugcheck 0xEF。
# 每 MEM_GUARD_EVERY 例探一次剩余提交内存：< WARN_MB 提示并喘息，< FLOOR_MB 立即中止。
MEM_GUARD_EVERY=20
MEM_WARN_MB=2000
MEM_FLOOR_MB=800
CASE_NO=0

守卫() {
    if [ "$(uname -s)" = "Linux" ]; then
        清理产物
        return 0
    fi
    AVAIL=$(/usr/bin/awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null)
    清理产物
    [ -z "$AVAIL" ] && return 0
    AVAIL_MB=$((AVAIL / 1024))
    if [ "$AVAIL_MB" -lt "$MEM_FLOOR_MB" ]; then
        echo "ABORT: 提交内存仅剩 ${AVAIL_MB}MB（< ${MEM_FLOOR_MB}MB），中止以免拖垮系统"
        return 1
    fi
    if [ "$AVAIL_MB" -lt "$MEM_WARN_MB" ]; then
        echo "WARN: 提交内存仅剩 ${AVAIL_MB}MB，暂停 5 秒等待系统回收"
        sleep 5
    fi
    return 0
}

# K7 故障注入自测（C 级）：底层读错误必须返回 NULL，而不是半截数据。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
运行时读取自测() {
    "$LLVM_BIN/clang" -fuse-ld=lld \
        -finput-charset=UTF-8 -fexec-charset=UTF-8 -O1 \
        测试/运行时读取自测.c -o _rt_selftest.exe $RT_LIBS 2> 阶段/.rt_selftest_cmp
    if [ $? -ne 0 ]; then
        echo "FAIL: 运行时读取自测（编译失败）"
        sed 's/\r//' 阶段/.rt_selftest_cmp
        rm -f _rt_selftest.exe
        return 1
    fi
    $SELFTEST_EXE > 阶段/.rt_selftest_out 2>&1
    rc=$?
    sed 's/\r//' 阶段/.rt_selftest_out
    rm -f _rt_selftest.exe
    [ $rc -eq 0 ] && return 0
    echo "FAIL: 运行时读取自测（退出码 $rc）"
    return 1
}

# C 互操作自测（阶段10 续43）：用本地化 clang 把 C 侧编成 `_cinterop.dll`（Linux 为同名
# ELF 共享库），供 示例/C互操作测试.心 以 `外部 函数` 调用，验证 clang + 日月联合编译路径。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
构建C互操作库() {
    "$LLVM_BIN/clang" -fuse-ld=lld -finput-charset=UTF-8 -fexec-charset=UTF-8 -O2 $C_SHARED_FLAGS -shared \
        示例/C互操作/工具.c -o _cinterop.dll 2> 阶段/.cinterop_cmp
    if [ $? -ne 0 ]; then
        echo "FAIL: C互操作库（编译失败）"
        sed 's/\r//' 阶段/.cinterop_cmp
        return 1
    fi
    return 0
}

# 链接期附加输入自测（阶段10 续45）：clang 单独编出 .o、llvm-ar 打包成 .a，再用
# `--附加对象=` / `--附加库=` 把两者与 日月 产物一并交给链接器（`--链接库=` 拼 -l）。
# 示例/C互操作/链接用例.心 不定义这两个符号，靠链接期附加输入解析，验证「C → .o/.a → 日月」
# 的混合链接入口。计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
链接互操作自测() {
    "$LLVM_BIN/clang" $C_INTEROP_CFLAGS -finput-charset=UTF-8 -fexec-charset=UTF-8 -O2 -c \
        示例/C互操作/链接加法.c -o _clink_add.o 2> 阶段/.clink_cmp \
        && "$LLVM_BIN/clang" $C_INTEROP_CFLAGS -finput-charset=UTF-8 -fexec-charset=UTF-8 -O2 -c \
            示例/C互操作/链接乘法.c -o _clink_mul.o 2>> 阶段/.clink_cmp \
        && "$LLVM_BIN/llvm-ar" rcs _clink.a _clink_mul.o 2>> 阶段/.clink_cmp \
        && "$LLVM_BIN/clang" $C_INTEROP_CFLAGS -finput-charset=UTF-8 -fexec-charset=UTF-8 -O2 -c \
            示例/C互操作/链接减法.c -o _clink_sub.o 2>> 阶段/.clink_cmp \
        && mkdir -p _clink_lib \
        && "$LLVM_BIN/llvm-ar" rcs _clink_lib/libclink_sub.a _clink_sub.o 2>> 阶段/.clink_cmp
    if [ $? -ne 0 ]; then
        echo "FAIL: 链接互操作（附加对象/归档构建失败）"
        sed 's/\r//' 阶段/.clink_cmp
        rm -f _clink_add.o _clink_mul.o _clink_sub.o _clink.a
        rm -rf _clink_lib
        return 1
    fi
    清理残留
    timeout $TIMEOUT_COMPILE ./日月.exe 示例/C互操作/链接用例.心 out_t \
        --附加对象=./_clink_add.o --附加库=./_clink.a \
        --库路径=./_clink_lib --链接库=clink_sub --链接库=m > /dev/null 2> 阶段/.clink_cmp
    rc=$?
    if [ $rc -ne 0 ]; then
        echo "FAIL: 链接互操作（编译失败，退出码 $rc）"
        sed 's/\r//' 阶段/.clink_cmp
        rm -f _clink_add.o _clink_mul.o _clink_sub.o _clink.a
        rm -rf _clink_lib
        return 1
    fi
    actual=$(timeout $TIMEOUT_RUN $OUT_EXE 2>/dev/null | sed 's/\r//')
    expected=$(cat 示例/C互操作/链接用例.期望)
    rm -f _clink_add.o _clink_mul.o _clink_sub.o _clink.a
    rm -rf _clink_lib
    if [ "$actual" != "$expected" ]; then
        echo "FAIL: 链接互操作（输出不匹配）"
        return 1
    fi
    echo "OK: 链接互操作（--附加对象 / --附加库 / --链接库 / --库路径）"
    return 0
}

# C 头文件导入自测（阶段10 续50）：用 工具/头文件导入.心 从 示例/C互操作/演示库.h
# 生成 `.心` 声明（#define 常量 → 枚举、enum → 枚举、函数原型 → 外部 函数），再由
# 示例/C互操作/头文件用例.心 导入并运行，验证「C 头文件 → 心声明 → 运行期 FFI」链路。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
头文件导入自测() {
    清理残留
    timeout $TIMEOUT_COMPILE ./日月.exe 工具/头文件导入.心 out_t > /dev/null 2> 阶段/.hdr_cmp
    if [ $? -ne 0 ]; then
        echo "FAIL: 头文件导入（工具编译失败）"
        sed 's/\r//' 阶段/.hdr_cmp
        return 1
    fi
    rm -f 阶段/.hdr导入.心
    $OUT_EXE 示例/C互操作/演示库.h 阶段/.hdr导入.心 > /dev/null 2>> 阶段/.hdr_cmp
    if [ $? -ne 0 ] || [ ! -f 阶段/.hdr导入.心 ]; then
        echo "FAIL: 头文件导入（声明生成失败）"
        sed 's/\r//' 阶段/.hdr_cmp
        return 1
    fi
    清理残留
    timeout $TIMEOUT_COMPILE ./日月.exe 示例/C互操作/头文件用例.心 out_t > /dev/null 2> 阶段/.hdr_cmp
    rc=$?
    if [ $rc -ne 0 ]; then
        echo "FAIL: 头文件导入（用例编译失败，退出码 $rc）"
        sed 's/\r//' 阶段/.hdr_cmp
        rm -f 阶段/.hdr导入.心
        return 1
    fi
    actual=$(timeout $TIMEOUT_RUN $OUT_EXE 2>/dev/null | sed 's/\r//')
    expected=$(cat 示例/C互操作/头文件用例.期望)
    rm -f 阶段/.hdr导入.心
    if [ "$actual" != "$expected" ]; then
        echo "FAIL: 头文件导入（输出不匹配）"
        return 1
    fi
    echo "OK: 头文件导入（#define 常量 / enum / 函数原型 → 外部 函数）"
    return 0
}

# 结构体按值自测（阶段10 续52）：C 聚合 ABI 走「链接期直调」——clang 把 工具.c 编成
# `_cstruct.o`，日月把结构体形参按 Win64/SysV 一致规则折算为同宽整数实参，直接调用
# C 符号（不再经运行期 `外部调用N` 的固定标量转发）。验证 8 字节结构体 {int,int}。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
结构体按值自测() {
    "$LLVM_BIN/clang" -finput-charset=UTF-8 -fexec-charset=UTF-8 -O2 -c \
        示例/C互操作/工具.c -o _cstruct.o 2> 阶段/.cstruct_cmp
    if [ $? -ne 0 ]; then
        echo "FAIL: 结构体按值（C 侧编译失败）"
        sed 's/\r//' 阶段/.cstruct_cmp
        rm -f _cstruct.o
        return 1
    fi
    清理残留
    timeout $TIMEOUT_COMPILE ./日月.exe 示例/C互操作/结构体按值用例.心 out_t \
        --附加对象=./_cstruct.o > /dev/null 2> 阶段/.cstruct_cmp
    rc=$?
    if [ $rc -ne 0 ]; then
        echo "FAIL: 结构体按值（用例编译失败，退出码 $rc）"
        sed 's/\r//' 阶段/.cstruct_cmp
        rm -f _cstruct.o
        return 1
    fi
    actual=$(timeout $TIMEOUT_RUN $OUT_EXE 2>/dev/null | sed 's/\r//')
    expected=$(cat 示例/C互操作/结构体按值用例.期望)
    rm -f _cstruct.o
    if [ "$actual" != "$expected" ]; then
        echo "FAIL: 结构体按值（输出不匹配）"
        return 1
    fi
    echo "OK: 结构体按值（C 聚合 ABI 链接期直调）"
    return 0
}

# 档位（C++29 profiles 式，阶段10 续66/续67）自测：安全档的结构性禁用与 `免检` 豁免。
# 判据：安全档下违规用例（C013 命令执行 / C015 文件系统写 / C016 网络）须报对应错误码且不产生产物；
# 登记 免检 后须降级为审计行并正常产出；默认（标准）档对同一用例不设限；非法档位取值须报 C014。
档位自测() {
    rm -f 阶段/.档位_禁.ll 阶段/.档位_免.ll 阶段/.档位_常.ll 阶段/.档位_错.ll
    rm -f 阶段/.档位_写.ll 阶段/.档位_写免.ll 阶段/.档位_网.ll 阶段/.档位_网免.ll
    timeout $TIMEOUT_COMPILE ./日月.exe --档位=安全 示例/档位/安全档禁令.心 阶段/.档位_禁.ll \
        > /dev/null 2> 阶段/.档位_禁.err
    if [ -f 阶段/.档位_禁.ll ]; then
        echo "FAIL: 档位（安全档禁令仍产生产物）"
        return 1
    fi
    if ! grep -q -F "错误[C013]" 阶段/.档位_禁.err; then
        echo "FAIL: 档位（安全档禁令未报 C013）"
        sed 's/\r//' 阶段/.档位_禁.err
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./日月.exe --档位=安全 示例/档位/安全档免检.心 阶段/.档位_免.ll \
        > /dev/null 2> 阶段/.档位_免.err
    if [ ! -f 阶段/.档位_免.ll ]; then
        echo "FAIL: 档位（免检后未产出）"
        sed 's/\r//' 阶段/.档位_免.err
        return 1
    fi
    if ! grep -q -F "审计[C013]" 阶段/.档位_免.err; then
        echo "FAIL: 档位（免检未输出审计行）"
        return 1
    fi
    # 续67：C015 文件系统写禁用 + 免检豁免
    timeout $TIMEOUT_COMPILE ./日月.exe --档位=安全 示例/档位/安全档文件写.心 阶段/.档位_写.ll \
        > /dev/null 2> 阶段/.档位_写.err
    if [ -f 阶段/.档位_写.ll ]; then
        echo "FAIL: 档位（安全档文件写仍产生产物）"
        return 1
    fi
    if ! grep -q -F "错误[C015]" 阶段/.档位_写.err; then
        echo "FAIL: 档位（安全档文件写未报 C015）"
        sed 's/\r//' 阶段/.档位_写.err
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./日月.exe --档位=安全 示例/档位/安全档文件写免检.心 阶段/.档位_写免.ll \
        > /dev/null 2> 阶段/.档位_写免.err
    if [ ! -f 阶段/.档位_写免.ll ]; then
        echo "FAIL: 档位（C015 免检后未产出）"
        sed 's/\r//' 阶段/.档位_写免.err
        return 1
    fi
    if ! grep -q -F "审计[C015]" 阶段/.档位_写免.err; then
        echo "FAIL: 档位（C015 免检未输出审计行）"
        return 1
    fi
    # 续67：C016 网络禁用 + 免检豁免
    timeout $TIMEOUT_COMPILE ./日月.exe --档位=安全 示例/档位/安全档联网.心 阶段/.档位_网.ll \
        > /dev/null 2> 阶段/.档位_网.err
    if [ -f 阶段/.档位_网.ll ]; then
        echo "FAIL: 档位（安全档联网仍产生产物）"
        return 1
    fi
    if ! grep -q -F "错误[C016]" 阶段/.档位_网.err; then
        echo "FAIL: 档位（安全档联网未报 C016）"
        sed 's/\r//' 阶段/.档位_网.err
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./日月.exe --档位=安全 示例/档位/安全档联网免检.心 阶段/.档位_网免.ll \
        > /dev/null 2> 阶段/.档位_网免.err
    if [ ! -f 阶段/.档位_网免.ll ]; then
        echo "FAIL: 档位（C016 免检后未产出）"
        sed 's/\r//' 阶段/.档位_网免.err
        return 1
    fi
    if ! grep -q -F "审计[C016]" 阶段/.档位_网免.err; then
        echo "FAIL: 档位（C016 免检未输出审计行）"
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./日月.exe 示例/档位/安全档禁令.心 阶段/.档位_常.ll \
        > /dev/null 2> 阶段/.档位_常.err
    if [ ! -f 阶段/.档位_常.ll ]; then
        echo "FAIL: 档位（标准档误禁）"
        sed 's/\r//' 阶段/.档位_常.err
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./日月.exe --档位=错 示例/档位/安全档禁令.心 阶段/.档位_错.ll \
        > /dev/null 2> 阶段/.档位_错.err
    if ! grep -q -F "错误[C014]" 阶段/.档位_错.err; then
        echo "FAIL: 档位（非法取值未报 C014）"
        return 1
    fi
    rm -f 阶段/.档位_禁.ll 阶段/.档位_免.ll 阶段/.档位_常.ll 阶段/.档位_错.ll
    rm -f 阶段/.档位_写.ll 阶段/.档位_写免.ll 阶段/.档位_网.ll 阶段/.档位_网免.ll
    echo "OK: 档位（安全档 C012/C013/C015/C016 禁用 + 函数内免检豁免）"
    return 0
}

# LTO / PGO 自测（R10 10B）：宿主可执行文件两条后端路径各跑一遍。
# PGO 走「生成 → 运行采样 → llvm-profdata 合并 → 使用」完整链路；
# 采样目录必须为 ASCII（clang 按 ANSI 代码页解释中文路径会生成乱码目录）。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
# 跑完的标准输出比对逻辑同上。
LTO与PGO自测() {
    rm -f out_t out_t.exe
    rm -rf _pgo_smoke
    expected=$(cat 示例/定宽测试.期望)
    # LTO / PGO 走 clang 驱动的插桩与位码链接，插桩运行时是 msvcrt 侧产物；
    # musl 静态链没有对应运行时（编译期报 C014），故本自测固定 RY_LIBC=newlib。

    RY_LIBC=newlib timeout $TIMEOUT_COMPILE ./日月.exe --LTO 示例/定宽测试.心 out_t > /dev/null 2> 阶段/.lto_cmp
    if [ $? -ne 0 ]; then
        echo "FAIL: LTO（编译失败）"
        sed 's/\r//' 阶段/.lto_cmp | head -5
        清理产物
        return 1
    fi
    actual=$(timeout $TIMEOUT_RUN $OUT_EXE 2>/dev/null | sed 's/\r//')
    if [ "$actual" != "$expected" ]; then
        echo "FAIL: LTO（输出不匹配）"
        清理产物
        return 1
    fi

    mkdir -p _pgo_smoke
    timeout $TIMEOUT_COMPILE RY_LIBC=newlib ./日月.exe --PGO生成=_pgo_smoke 示例/定宽测试.心 out_t > /dev/null 2> 阶段/.pgo_cmp
    if [ $? -ne 0 ]; then
        echo "FAIL: PGO 生成（编译失败）"
        sed 's/\r//' 阶段/.pgo_cmp | head -5
        清理产物
        rm -rf _pgo_smoke
        return 1
    fi
    timeout $TIMEOUT_RUN $OUT_EXE > /dev/null 2>&1
    if [ $? -ne 0 ]; then
        echo "FAIL: PGO 生成（采样运行失败）"
        清理产物
        rm -rf _pgo_smoke
        return 1
    fi
    "$LLVM_BIN/llvm-profdata" merge -o _pgo_smoke/merged.profdata _pgo_smoke/*.profraw > 阶段/.pgo_merge 2>&1
    if [ $? -ne 0 ] || [ ! -f _pgo_smoke/merged.profdata ]; then
        echo "FAIL: PGO（llvm-profdata 合并失败）"
        sed 's/\r//' 阶段/.pgo_merge | head -5
        清理产物
        rm -rf _pgo_smoke
        return 1
    fi
    rm -f out_t out_t.exe
    timeout $TIMEOUT_COMPILE RY_LIBC=newlib ./日月.exe --PGO使用=_pgo_smoke/merged.profdata 示例/定宽测试.心 out_t > /dev/null 2> 阶段/.pgo_cmp
    if [ $? -ne 0 ]; then
        echo "FAIL: PGO 使用（编译失败）"
        sed 's/\r//' 阶段/.pgo_cmp | head -5
        清理产物
        rm -rf _pgo_smoke
        return 1
    fi
    actual=$(timeout $TIMEOUT_RUN $OUT_EXE 2>/dev/null | sed 's/\r//')
    rm -rf _pgo_smoke
    清理产物
    if [ "$actual" != "$expected" ]; then
        echo "FAIL: PGO 使用（输出不匹配）"
        return 1
    fi
    echo "OK: LTO / PGO（生成 → profdata 合并 → 使用）"
    return 0
}

# S1 裸机（freestanding）产物链自测：--裸机 / --入口= / --链接脚本= 直出可烧录 ELF。
# 判据：ELF 可执行（无 INTERP / DYNAMIC）、入口 = _start、.text 起点 = 链接脚本指定值、
# 无未定义符号（证明未链入 libc / 宿主运行时）。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
裸机自测() {
    rm -f 阶段/.裸机.elf 阶段/.裸机.err
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/最小.心 阶段/.裸机.elf \
        --裸机 --入口=_start --链接脚本=测试/裸机/链接.ld \
        --目标=x86_64-unknown-linux-gnu > /dev/null 2> 阶段/.裸机.err
    if [ ! -f 阶段/.裸机.elf ]; then
        echo "FAIL: 裸机（未产出 ELF）"
        sed 's/\r//' 阶段/.裸机.err
        return 1
    fi
    if ! llvm-readelf -h 阶段/.裸机.elf | grep -q -F "EXEC (Executable file)"; then
        echo "FAIL: 裸机（产物不是 ELF 可执行文件）"
        llvm-readelf -h 阶段/.裸机.elf | sed 's/\r//'
        return 1
    fi
    if llvm-readelf -l 阶段/.裸机.elf | grep -q -E "INTERP|DYNAMIC"; then
        echo "FAIL: 裸机（产物含动态链接段）"
        return 1
    fi
    if ! llvm-readelf -S 阶段/.裸机.elf | grep -F ".text" | grep -q -F "0000000000100000"; then
        echo "FAIL: 裸机（.text 未落在链接脚本指定的 0x100000）"
        llvm-readelf -S 阶段/.裸机.elf | grep -F ".text" | sed 's/\r//'
        return 1
    fi
    entry=$(llvm-readelf -h 阶段/.裸机.elf | sed -n 's/.*Entry point address: *0x\([0-9A-Fa-f]*\).*/\1/p')
    start=$(llvm-nm 阶段/.裸机.elf | awk '$3 == "_start" { print $1; exit }')
    if [ -z "$entry" ] || [ -z "$start" ] || [ $((0x$entry)) -ne $((0x$start)) ]; then
        echo "FAIL: 裸机（入口不是 _start：entry=$entry start=$start）"
        return 1
    fi
    if [ -n "$(llvm-nm --undefined-only 阶段/.裸机.elf)" ]; then
        echo "FAIL: 裸机（存在未定义符号，疑似链入 libc / 运行时）"
        llvm-nm --undefined-only 阶段/.裸机.elf | sed 's/\r//'
        return 1
    fi
    rm -f 阶段/.裸机.elf 阶段/.裸机.err

    # S2：ISA 原语探针（易失读 / 栅栏 / 周期计数）在裸机产物中同样不得引入外部符号。
    rm -f 阶段/.裸机原语.elf 阶段/.裸机原语.err
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/原语.心 阶段/.裸机原语.elf \
        --裸机 --入口=_start --目标=x86_64-unknown-linux-gnu > /dev/null 2> 阶段/.裸机原语.err
    if [ ! -f 阶段/.裸机原语.elf ]; then
        echo "FAIL: 裸机原语（未产出 ELF）"
        sed 's/\r//' 阶段/.裸机原语.err
        return 1
    fi
    if [ -n "$(llvm-nm --undefined-only 阶段/.裸机原语.elf)" ]; then
        echo "FAIL: 裸机原语（存在未定义符号，ISA 原语未完全内联）"
        llvm-nm --undefined-only 阶段/.裸机原语.elf | sed 's/\r//'
        return 1
    fi
    rm -f 阶段/.裸机原语.elf 阶段/.裸机原语.err

    # S5：启动代码生成（--启动）——编译器发射 _start（清 .bss → 调用 主程序 → 停机自旋），
    # 链接脚本提供 __bss_start / __bss_end；用户不再手写 _start。
    rm -f 阶段/.裸机启动.elf 阶段/.裸机启动.err
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/启动.心 阶段/.裸机启动.elf \
        --启动 --链接脚本=测试/裸机/启动.ld --目标=x86_64-unknown-linux-gnu > /dev/null 2> 阶段/.裸机启动.err
    if [ ! -f 阶段/.裸机启动.elf ]; then
        echo "FAIL: 裸机启动（未产出 ELF）"
        sed 's/\r//' 阶段/.裸机启动.err
        return 1
    fi
    if ! llvm-readelf -h 阶段/.裸机启动.elf | grep -q -F "EXEC (Executable file)"; then
        echo "FAIL: 裸机启动（产物不是 ELF 可执行文件）"
        return 1
    fi
    entry=$(llvm-readelf -h 阶段/.裸机启动.elf | sed -n 's/.*Entry point address: *0x\([0-9A-Fa-f]*\).*/\1/p')
    start=$(llvm-nm 阶段/.裸机启动.elf | awk '$3 == "_start" { print $1; exit }')
    if [ -z "$entry" ] || [ -z "$start" ] || [ $((0x$entry)) -ne $((0x$start)) ]; then
        echo "FAIL: 裸机启动（入口不是编译器生成的 _start：entry=$entry start=$start）"
        return 1
    fi
    if ! llvm-nm 阶段/.裸机启动.elf | grep -q -F "主程序"; then
        echo "FAIL: 裸机启动（产物缺少用户入口 主程序）"
        return 1
    fi
    if [ -n "$(llvm-nm --undefined-only 阶段/.裸机启动.elf)" ]; then
        echo "FAIL: 裸机启动（存在未定义符号，__bss_start / __bss_end 未被链接脚本提供？）"
        llvm-nm --undefined-only 阶段/.裸机启动.elf | sed 's/\r//'
        return 1
    fi
    if ! llvm-readelf -S 阶段/.裸机启动.elf | grep -q -F ".bss"; then
        echo "FAIL: 裸机启动（产物缺少 .bss 段）"
        return 1
    fi
    rm -f 阶段/.裸机启动.elf 阶段/.裸机启动.err

    # S7：ISR 上下文 ABI——无参 `@中断` 函数本体走普通 ABI（可被普通代码调用），
    # 编译器另发射 `<名>_中断入口` 包装（x86_intrcc，返回 iretq）。
    rm -f 阶段/.裸机中断.elf 阶段/.裸机中断.err 阶段/.裸机中断.dis 阶段/.裸机中断.ll
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/中断.心 阶段/.裸机中断.ll \
        --目标=x86_64-unknown-linux-gnu > /dev/null 2> 阶段/.裸机中断.err
    if [ ! -f 阶段/.裸机中断.ll ]; then
        echo "FAIL: 裸机中断（未产出 .ll）"
        sed 's/\r//' 阶段/.裸机中断.err
        return 1
    fi
    if ! grep -q -F "x86_intrcc 空类型 @时钟中断_中断入口()" 阶段/.裸机中断.ll; then
        echo "FAIL: 裸机中断（缺少 x86_intrcc 包装 时钟中断_中断入口）"
        grep -F "定义" 阶段/.裸机中断.ll | sed 's/\r//'
        return 1
    fi
    if grep -q -F "x86_intrcc 空类型 @时钟中断()" 阶段/.裸机中断.ll; then
        echo "FAIL: 裸机中断（无参 @中断 本体不应直接使用 x86_intrcc）"
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/中断.心 阶段/.裸机中断.elf \
        --启动 --链接脚本=测试/裸机/启动.ld --目标=x86_64-unknown-linux-gnu > /dev/null 2>> 阶段/.裸机中断.err
    if [ ! -f 阶段/.裸机中断.elf ]; then
        echo "FAIL: 裸机中断（未产出 ELF）"
        sed 's/\r//' 阶段/.裸机中断.err
        return 1
    fi
    if ! llvm-nm 阶段/.裸机中断.elf | grep -q -F "时钟中断"; then
        echo "FAIL: 裸机中断（产物缺少 @中断 函数 时钟中断）"
        return 1
    fi
    if ! llvm-nm 阶段/.裸机中断.elf | grep -q -F "时钟中断_中断入口"; then
        echo "FAIL: 裸机中断（产物缺少 ISR 包装 时钟中断_中断入口）"
        return 1
    fi
    llvm-objdump -d 阶段/.裸机中断.elf 2>/dev/null | sed 's/\r//' > 阶段/.裸机中断.dis
    if ! grep -q -F "iretq" 阶段/.裸机中断.dis; then
        echo "FAIL: 裸机中断（ISR 包装未生成 x86_intrcc / iretq）"
        return 1
    fi
    if [ -n "$(llvm-nm --undefined-only 阶段/.裸机中断.elf)" ]; then
        echo "FAIL: 裸机中断（存在未定义符号）"
        llvm-nm --undefined-only 阶段/.裸机中断.elf | sed 's/\r//'
        return 1
    fi
    rm -f 阶段/.裸机中断.elf 阶段/.裸机中断.err 阶段/.裸机中断.dis 阶段/.裸机中断.ll

    # S7：中断向量表 / 门安装——`安装中断门(向量号, &中断函数)` 按 x86_64 中断门布局
    # 写入编译器发射的 中断向量表（256×16 字节、16 字节对齐、外部可见，供 lidt 存根引用）。
    rm -f 阶段/.裸机中断表.ll 阶段/.裸机中断表.elf 阶段/.裸机中断表.err 阶段/.裸机中断表.dis
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/中断表.心 阶段/.裸机中断表.ll \
        --裸机 --目标=x86_64-unknown-linux-gnu > /dev/null 2> 阶段/.裸机中断表.err
    if [ ! -f 阶段/.裸机中断表.ll ]; then
        echo "FAIL: 裸机中断表（未产出 .ll）"
        sed 's/\r//' 阶段/.裸机中断表.err
        return 1
    fi
    if ! grep -q -F "@中断向量表 = 全局 [256 个 [16 个 整数8]] 零初始化, 对齐 16" 阶段/.裸机中断表.ll; then
        echo "FAIL: 裸机中断表（未发射 256×16 字节、16 字节对齐的门表）"
        grep -F "中断向量表" 阶段/.裸机中断表.ll | sed 's/\r//'
        return 1
    fi
    if ! grep -q -F "定义 内部 空类型 @安装中断门(整数32 %向量, 指针 %处理)" 阶段/.裸机中断表.ll; then
        echo "FAIL: 裸机中断表（缺少 安装中断门 定义）"
        return 1
    fi
    if ! grep -q -F "156130651144192" 阶段/.裸机中断表.ll || ! grep -q -F "524288" 阶段/.裸机中断表.ll; then
        echo "FAIL: 裸机中断表（门描述符常量缺失：段选择子 0x08 / 类型属性 0x8E）"
        return 1
    fi
    if ! grep -q -F "调用 空类型 (整数32, 指针) @安装中断门(" 阶段/.裸机中断表.ll; then
        echo "FAIL: 裸机中断表（主程序未调用 安装中断门）"
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/中断表.心 阶段/.裸机中断表.elf \
        --启动 --链接脚本=测试/裸机/启动.ld --目标=x86_64-unknown-linux-gnu > /dev/null 2>> 阶段/.裸机中断表.err
    if [ ! -f 阶段/.裸机中断表.elf ]; then
        echo "FAIL: 裸机中断表（未产出 ELF）"
        sed 's/\r//' 阶段/.裸机中断表.err
        return 1
    fi
    if ! llvm-nm -S 阶段/.裸机中断表.elf | grep -q -E "0000000000001000 [A-Za-z] 中断向量表$"; then
        echo "FAIL: 裸机中断表（产物缺少 4096 字节的 中断向量表 符号）"
        llvm-nm -S 阶段/.裸机中断表.elf | sed 's/\r//'
        return 1
    fi
    llvm-objdump -d 阶段/.裸机中断表.elf 2>/dev/null | sed 's/\r//' > 阶段/.裸机中断表.dis
    if ! grep -q -F "iretq" 阶段/.裸机中断表.dis; then
        echo "FAIL: 裸机中断表（中断入口未生成 x86_intrcc / iretq）"
        return 1
    fi
    if [ -n "$(llvm-nm --undefined-only 阶段/.裸机中断表.elf)" ]; then
        echo "FAIL: 裸机中断表（存在未定义符号）"
        llvm-nm --undefined-only 阶段/.裸机中断表.elf | sed 's/\r//'
        return 1
    fi
    rm -f 阶段/.裸机中断表.ll 阶段/.裸机中断表.elf 阶段/.裸机中断表.err 阶段/.裸机中断表.dis
    echo "OK: 裸机（ELF 入口 / 段布局 / 无 libc / ISA 原语 / 启动代码 / 中断包装 ABI / 中断向量表）"
    return 0
}

# S7 调用约定标注自测：`@约定("名")` → LLVM CallingConv（c / stdcall / fastcall / thiscall / vectorcall）。
# 判据：① 自举链 .ll 的定义行与调用行均带同一 cc 关键字（x86-32 下不一致会导致误清栈）；
#       ② 产物运行输出 78（16 + 26 + 36，参数与返回值仍正确）；
#       ③ 未知约定名报 C022 且不产生产物；④ 宿主链 引导.exe 对同一探针同样发射 cc 关键字。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
调用约定自测() {
    rm -f 阶段/.cc_自举.ll 阶段/.cc_自举.exe 阶段/.cc_自举.exe.ll 阶段/.cc_自举.exe.bc 阶段/.cc_自举.err
    rm -f 阶段/.cc_宿主.ll 阶段/.cc_宿主.err 阶段/.cc_错.心 阶段/.cc_错.ll 阶段/.cc_错.err
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/ABI/调用约定.心 阶段/.cc_自举.ll > /dev/null 2> 阶段/.cc_自举.err
    if [ ! -f 阶段/.cc_自举.ll ]; then
        echo "FAIL: 调用约定（自举链未产出 .ll）"
        sed 's/\r//' 阶段/.cc_自举.err
        return 1
    fi
    for kw in x86_stdcallcc x86_fastcallcc x86_vectorcallcc; do
        if ! grep -q -E "^定义 .*$kw " 阶段/.cc_自举.ll; then
            echo "FAIL: 调用约定（自举链定义行缺少 $kw）"
            grep -F "定义" 阶段/.cc_自举.ll | sed 's/\r//'
            return 1
        fi
        if ! grep -q -F "调用 $kw " 阶段/.cc_自举.ll; then
            echo "FAIL: 调用约定（自举链调用行缺少 $kw）"
            grep -F "调用" 阶段/.cc_自举.ll | sed 's/\r//'
            return 1
        fi
    done
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/ABI/调用约定.心 阶段/.cc_自举.exe > /dev/null 2>> 阶段/.cc_自举.err
    if [ ! -f 阶段/.cc_自举.exe ]; then
        echo "FAIL: 调用约定（自举链未产出可执行文件）"
        sed 's/\r//' 阶段/.cc_自举.err
        return 1
    fi
    actual=$(timeout $TIMEOUT_RUN 阶段/.cc_自举.exe 2>/dev/null | sed 's/\r//')
    if [ "$actual" != "78" ]; then
        echo "FAIL: 调用约定（自举链输出不匹配：$actual）"
        return 1
    fi
    cat > 阶段/.cc_错.心 <<'EOF'
@约定("巴比")
函数 (基:整数)甲(0 = 结果:整数) {
    基 + 1 = 结果;
}

函数 主程序 {
    (1)甲 = 值;
    (值)打印;
}
EOF
    timeout $TIMEOUT_COMPILE ./日月.exe 阶段/.cc_错.心 阶段/.cc_错.ll > /dev/null 2> 阶段/.cc_错.err
    if [ -f 阶段/.cc_错.ll ]; then
        echo "FAIL: 调用约定（未知约定名仍产生产物）"
        return 1
    fi
    if ! grep -q -F "错误[C022]" 阶段/.cc_错.err; then
        echo "FAIL: 调用约定（未知约定名未报 C022）"
        sed 's/\r//' 阶段/.cc_错.err
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./引导.exe 测试/ABI/调用约定.心 阶段/.cc_宿主.ll > /dev/null 2> 阶段/.cc_宿主.err
    if [ ! -f 阶段/.cc_宿主.ll ]; then
        echo "FAIL: 调用约定（宿主链未产出 .ll）"
        sed 's/\r//' 阶段/.cc_宿主.err
        return 1
    fi
    for kw in x86_stdcallcc x86_fastcallcc x86_vectorcallcc; do
        if ! grep -q -E "^定义 .*$kw " 阶段/.cc_宿主.ll; then
            echo "FAIL: 调用约定（宿主链定义行缺少 $kw）"
            grep -F "定义" 阶段/.cc_宿主.ll | sed 's/\r//'
            return 1
        fi
        if ! grep -q -F "调用 $kw " 阶段/.cc_宿主.ll; then
            echo "FAIL: 调用约定（宿主链调用行缺少 $kw）"
            grep -F "调用" 阶段/.cc_宿主.ll | sed 's/\r//'
            return 1
        fi
    done
    rm -f 阶段/.cc_自举.ll 阶段/.cc_自举.exe 阶段/.cc_自举.exe.ll 阶段/.cc_自举.exe.bc 阶段/.cc_自举.err
    rm -f 阶段/.cc_宿主.ll 阶段/.cc_宿主.err 阶段/.cc_错.心 阶段/.cc_错.ll 阶段/.cc_错.err
    echo "OK: 调用约定（自举链 + 宿主链：定义/调用点 cc 一致 + C022）"
    return 0
}

# S7 栈对齐控制自测：`@栈对齐(N)` → LLVM `alignstack(N)`（强制函数序言对齐栈指针）。
# 判据：① 自举链 .ll 的定义行内联 alignstack(32) / alignstack(64)；
#       ② 宿主链 .ll 的属性组含 对齐栈=32 / 对齐栈=64（本仓库 LLVM 中文 IR）；
#       ③ 双链产物运行输出 42 / 42（对齐标注不影响参数与返回值语义）；
#       ④ 非法对齐值（24）双链均报 C025 且不产生产物。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
栈对齐自测() {
    rm -f 阶段/.sa_自举.ll 阶段/.sa_自举.exe 阶段/.sa_自举.exe.ll 阶段/.sa_自举.exe.bc 阶段/.sa_自举.err 阶段/.sa_自举.out
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/ABI/栈对齐.心 阶段/.sa_自举.ll > /dev/null 2> 阶段/.sa_自举.err
    if [ ! -f 阶段/.sa_自举.ll ]; then
        echo "FAIL: 栈对齐（自举链未产出 .ll）"
        sed 's/\r//' 阶段/.sa_自举.err
        return 1
    fi
    for n in 32 64; do
        if ! grep -q -E "^定义 .*alignstack\($n\)" 阶段/.sa_自举.ll; then
            echo "FAIL: 栈对齐（自举链定义行缺少 alignstack($n)）"
            grep -F "定义" 阶段/.sa_自举.ll | sed 's/\r//' | head -5
            return 1
        fi
    done
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/ABI/栈对齐.心 阶段/.sa_自举.exe > /dev/null 2>> 阶段/.sa_自举.err
    if [ ! -f 阶段/.sa_自举.exe ]; then
        echo "FAIL: 栈对齐（自举链未产出可执行文件）"
        sed 's/\r//' 阶段/.sa_自举.err
        return 1
    fi
    actual=$(timeout $TIMEOUT_RUN 阶段/.sa_自举.exe 2>/dev/null | sed 's/\r//' | tr '\n' ',')
    if [ "$actual" != "42,42," ]; then
        echo "FAIL: 栈对齐（自举链输出不匹配：$actual）"
        return 1
    fi
    cat > 阶段/.sa_错.心 <<'EOF'
@栈对齐(24)
函数 (基:整数)甲(0 = 结果:整数) {
    基 + 1 = 结果;
}

函数 主程序 {
    (1)甲 = 值;
    (值)打印;
}
EOF
    timeout $TIMEOUT_COMPILE ./日月.exe 阶段/.sa_错.心 阶段/.sa_错.ll > /dev/null 2> 阶段/.sa_错.err
    if [ -f 阶段/.sa_错.ll ]; then
        echo "FAIL: 栈对齐（自举链非法对齐值仍产生产物）"
        return 1
    fi
    if ! grep -q -F "错误[C025]" 阶段/.sa_错.err; then
        echo "FAIL: 栈对齐（自举链非法对齐值未报 C025）"
        sed 's/\r//' 阶段/.sa_错.err
        return 1
    fi
    rm -f 阶段/.sa_宿主.ll 阶段/.sa_宿主.err 阶段/.sa_宿主.exe 阶段/.sa_宿主.out
    timeout $TIMEOUT_COMPILE ./引导.exe 测试/ABI/栈对齐.心 阶段/.sa_宿主.ll > /dev/null 2> 阶段/.sa_宿主.err
    if [ ! -f 阶段/.sa_宿主.ll ]; then
        echo "FAIL: 栈对齐（宿主链未产出 .ll）"
        sed 's/\r//' 阶段/.sa_宿主.err
        return 1
    fi
    for n in 32 64; do
        if ! grep -q -F "对齐栈=$n" 阶段/.sa_宿主.ll; then
            echo "FAIL: 栈对齐（宿主链属性组缺少 对齐栈=$n）"
            grep -F "属性组" 阶段/.sa_宿主.ll | sed 's/\r//' | head -5
            return 1
        fi
    done
    timeout $TIMEOUT_COMPILE ./引导.exe 测试/ABI/栈对齐.心 阶段/.sa_宿主.exe > /dev/null 2>> 阶段/.sa_宿主.err
    if [ ! -f 阶段/.sa_宿主.exe ]; then
        echo "FAIL: 栈对齐（宿主链未产出可执行文件）"
        sed 's/\r//' 阶段/.sa_宿主.err
        return 1
    fi
    actual=$(timeout $TIMEOUT_RUN 阶段/.sa_宿主.exe 2>/dev/null | sed 's/\r//' | tr '\n' ',')
    if [ "$actual" != "42,42," ]; then
        echo "FAIL: 栈对齐（宿主链输出不匹配：$actual）"
        return 1
    fi
    rm -f 阶段/.sa_宿主.ll 阶段/.sa_宿主.err 阶段/.sa_宿主.exe 阶段/.sa_宿主.out
    rm -f 阶段/.sa_自举.ll 阶段/.sa_自举.exe 阶段/.sa_自举.exe.ll 阶段/.sa_自举.exe.bc 阶段/.sa_自举.err 阶段/.sa_自举.out
    rm -f 阶段/.sa_错.心 阶段/.sa_错.ll 阶段/.sa_错.err
    echo "OK: 栈对齐（双链 alignstack 定义行 + 运行 42/42 + C025）"
    return 0
}

# S7 ABI 稳定性自测（§8.19 第 1 条）：导出符号名 = 源码名逐字一致，无名字改编。
# 判据：把 示例/动态库/导出.心 编成动态库，导出表含 库加法 / 打招呼 两个原名。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
ABI导出自测() {
    if [ "$(uname -s)" = "Linux" ]; then
        rm -f 阶段/.abi_demo.so 阶段/.abi_demo.err 阶段/.abi_导出.txt
        timeout $TIMEOUT_COMPILE ./日月.exe 示例/动态库/导出.心 阶段/.abi_demo.so > /dev/null 2> 阶段/.abi_demo.err
        if [ ! -f 阶段/.abi_demo.so ]; then
            echo "FAIL: ABI导出（未产出 .so）"
            sed 's/\r//' 阶段/.abi_demo.err
            return 1
        fi
        llvm-readelf --dyn-syms 阶段/.abi_demo.so 2>/dev/null | sed 's/\r//' > 阶段/.abi_导出.txt
    else
        rm -f 阶段/.abi_demo.dll 阶段/.abi_demo.err 阶段/.abi_导出.txt
        timeout $TIMEOUT_COMPILE ./日月.exe 示例/动态库/导出.心 阶段/.abi_demo.dll > /dev/null 2> 阶段/.abi_demo.err
        if [ ! -f 阶段/.abi_demo.dll ]; then
            echo "FAIL: ABI导出（未产出 .dll）"
            sed 's/\r//' 阶段/.abi_demo.err
            return 1
        fi
        llvm-readobj --coff-exports 阶段/.abi_demo.dll 2>/dev/null | sed 's/\r//' > 阶段/.abi_导出.txt
    fi
    for sym in 库加法 打招呼; do
        if ! grep -q -F "$sym" 阶段/.abi_导出.txt; then
            echo "FAIL: ABI导出（导出表缺少未改编符号 $sym）"
            cat 阶段/.abi_导出.txt
            return 1
        fi
    done
    rm -f 阶段/.abi_demo.dll 阶段/.abi_demo.so 阶段/.abi_demo.err 阶段/.abi_导出.txt
    echo "OK: ABI 导出（符号名逐字一致，无改编）"
    return 0
}

# S7 非局部跳转自测（setjmp / 长跳转）：
# 判据：① 自举链 日月.exe 编译 示例/跳转测试.心 并运行，输出与 .期望 一致（长跳穿两层帧返回 42）；
#       ② 宿主链 引导.exe 对同一探针输出一致（双链语义同步）；
#       ③ 裸机 x86_64：.ll 含 module asm（ry_savejmp / ry_longjmp）、ELF 两符号可见且无未定义符号；
#       ④ 裸机非 x86 目标使用 设跳点 报 C024 且不产生产物。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
跳转自测() {
    rm -f 阶段/.jmp_自举.exe 阶段/.jmp_自举.err 阶段/.jmp_自举.out
    timeout $TIMEOUT_COMPILE ./日月.exe 示例/跳转测试.心 阶段/.jmp_自举.exe > /dev/null 2> 阶段/.jmp_自举.err
    if [ ! -f 阶段/.jmp_自举.exe ]; then
        echo "FAIL: 跳转（自举链未产出可执行文件）"
        sed 's/\r//' 阶段/.jmp_自举.err
        return 1
    fi
    timeout $TIMEOUT_RUN 阶段/.jmp_自举.exe 2>/dev/null | sed 's/\r//' > 阶段/.jmp_自举.out
    if ! diff -q 阶段/.jmp_自举.out 示例/跳转测试.期望 > /dev/null 2>&1; then
        echo "FAIL: 跳转（自举链输出不匹配）"
        cat 阶段/.jmp_自举.out
        return 1
    fi

    rm -f 阶段/.jmp_宿主.exe 阶段/.jmp_宿主.err 阶段/.jmp_宿主.out
    timeout $TIMEOUT_COMPILE ./引导.exe 示例/跳转测试.心 阶段/.jmp_宿主.exe > /dev/null 2> 阶段/.jmp_宿主.err
    if [ ! -f 阶段/.jmp_宿主.exe ]; then
        echo "FAIL: 跳转（宿主链未产出可执行文件）"
        sed 's/\r//' 阶段/.jmp_宿主.err
        return 1
    fi
    timeout $TIMEOUT_RUN 阶段/.jmp_宿主.exe 2>/dev/null | sed 's/\r//' > 阶段/.jmp_宿主.out
    if ! diff -q 阶段/.jmp_宿主.out 示例/跳转测试.期望 > /dev/null 2>&1; then
        echo "FAIL: 跳转（宿主链输出不匹配）"
        cat 阶段/.jmp_宿主.out
        return 1
    fi

    rm -f 阶段/.jmp_裸机.ll 阶段/.jmp_裸机.elf 阶段/.jmp_裸机.err
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/跳转.心 阶段/.jmp_裸机.ll \
        --裸机 --目标=x86_64-unknown-linux-gnu > /dev/null 2> 阶段/.jmp_裸机.err
    if [ ! -f 阶段/.jmp_裸机.ll ]; then
        echo "FAIL: 跳转（裸机链未产出 .ll）"
        sed 's/\r//' 阶段/.jmp_裸机.err
        return 1
    fi
    if ! grep -q -F "module asm \".globl ry_savejmp\"" 阶段/.jmp_裸机.ll \
        || ! grep -q -F "module asm \".globl ry_longjmp\"" 阶段/.jmp_裸机.ll; then
        echo "FAIL: 跳转（裸机 .ll 缺少内联汇编 ry_savejmp / ry_longjmp）"
        grep -F "module asm" 阶段/.jmp_裸机.ll | sed 's/\r//'
        return 1
    fi
    if ! grep -q -F "调用 整数32 (指针) @ry_savejmp(" 阶段/.jmp_裸机.ll; then
        echo "FAIL: 跳转（裸机主程序未调用 ry_savejmp）"
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/跳转.心 阶段/.jmp_裸机.elf \
        --启动 --链接脚本=测试/裸机/启动.ld --目标=x86_64-unknown-linux-gnu > /dev/null 2>> 阶段/.jmp_裸机.err
    if [ ! -f 阶段/.jmp_裸机.elf ]; then
        echo "FAIL: 跳转（裸机未产出 ELF）"
        sed 's/\r//' 阶段/.jmp_裸机.err
        return 1
    fi
    if ! llvm-nm 阶段/.jmp_裸机.elf | grep -q -F "ry_savejmp" \
        || ! llvm-nm 阶段/.jmp_裸机.elf | grep -q -F "ry_longjmp"; then
        echo "FAIL: 跳转（裸机 ELF 缺少 ry_savejmp / ry_longjmp）"
        return 1
    fi
    if [ -n "$(llvm-nm --undefined-only 阶段/.jmp_裸机.elf)" ]; then
        echo "FAIL: 跳转（裸机 ELF 存在未定义符号）"
        llvm-nm --undefined-only 阶段/.jmp_裸机.elf | sed 's/\r//'
        return 1
    fi

    rm -f 阶段/.jmp_错.ll 阶段/.jmp_错.err
    timeout $TIMEOUT_COMPILE ./日月.exe 测试/裸机/跳转.心 阶段/.jmp_错.ll \
        --裸机 --目标=aarch64-unknown-linux-gnu > /dev/null 2> 阶段/.jmp_错.err
    if [ -f 阶段/.jmp_错.ll ]; then
        echo "FAIL: 跳转（裸机非 x86 仍产生产物）"
        return 1
    fi
    if ! grep -q -F "错误[C024]" 阶段/.jmp_错.err; then
        echo "FAIL: 跳转（裸机非 x86 未报 C024）"
        sed 's/\r//' 阶段/.jmp_错.err
        return 1
    fi

    rm -f 阶段/.jmp_自举.exe 阶段/.jmp_自举.err 阶段/.jmp_自举.out
    rm -f 阶段/.jmp_宿主.exe 阶段/.jmp_宿主.err 阶段/.jmp_宿主.out
    rm -f 阶段/.jmp_裸机.ll 阶段/.jmp_裸机.elf 阶段/.jmp_裸机.err
    rm -f 阶段/.jmp_错.ll 阶段/.jmp_错.err
    echo "OK: 跳转（双链 setjmp/长跳 + 裸机内联汇编 + C024）"
    return 0
}

# S2：ISA 原语双链自测——宿主链 引导.exe 对同一探针的输出须与 .期望 一致
# （自举链 日月.exe 由 示例/ISA原语测试.心 的常规用例覆盖）。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
ISA原语双链自测() {
    rm -f 阶段/.isa_宿主.exe 阶段/.isa_宿主.err 阶段/.isa_宿主.out
    timeout $TIMEOUT_COMPILE ./引导.exe 示例/ISA原语测试.心 阶段/.isa_宿主.exe \
        > /dev/null 2> 阶段/.isa_宿主.err
    if [ ! -f 阶段/.isa_宿主.exe ]; then
        echo "FAIL: ISA原语（宿主链未产出可执行文件）"
        sed 's/\r//' 阶段/.isa_宿主.err
        return 1
    fi
    timeout $TIMEOUT_RUN 阶段/.isa_宿主.exe > 阶段/.isa_宿主.out 2>&1
    rc_run=$?
    if [ $rc_run -eq 124 ]; then
        echo "FAIL: ISA原语（宿主链运行超时）"
        return 1
    fi
    actual=$(sed 's/\r//' 阶段/.isa_宿主.out)
    expected=$(sed 's/\r//' 示例/ISA原语测试.期望)
    rm -f 阶段/.isa_宿主.exe 阶段/.isa_宿主.err 阶段/.isa_宿主.out
    if [ "$actual" != "$expected" ]; then
        echo "FAIL: ISA原语（宿主链输出不匹配）"
        return 1
    fi
    echo "OK: ISA原语（双链一致）"
    return 0
}

# 错误诊断自测（改进计划 Task 3.4）：语义 / 语法 / 入口 / 导入 / 档位五类错误
# 须给出带错误码的诊断，且编译失败时不留中间产物。判据在 测试/错误诊断测试.sh。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
错误诊断自测() {
    if "$BASH" 测试/错误诊断测试.sh > 阶段/.errdiag.log 2>&1; then
        grep '^OK: 错误诊断' 阶段/.errdiag.log | sed 's/\r//'
        return 0
    fi
    echo "FAIL: 错误诊断（用例未全部通过）"
    sed 's/\r//' 阶段/.errdiag.log | grep -E '^(FAIL|    实际输出)' | head -10
    return 1
}

# R9 析构 IR 差异自测：同一程序「不声明析构 / 声明空析构」两版 IR 的差异
# 只允许出现在析构函数定义与其调用点（未声明析构的结构体不得产生额外代码）。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
析构IR自测() {
    cat > 阶段/.ds_no.心 <<'EOF'
结构体 只 {
    值: 整数;
}

函数 主程序 {
    只 { 值: 7 } = 甲;
    (甲.值)打印;
}
EOF
    cat > 阶段/.ds_yes.心 <<'EOF'
结构体 只 {
    值: 整数;

    析构() { }
}

函数 主程序 {
    只 { 值: 7 } = 甲;
    (甲.值)打印;
}
EOF
    if ! timeout $TIMEOUT_COMPILE ./日月.exe 阶段/.ds_no.心 阶段/.ds_no > 阶段/.ds_no_cmp 2>&1; then
        echo "FAIL: 析构IR（无析构版编译失败）"
        sed 's/\r//' 阶段/.ds_no_cmp | head -5
        rm -f 阶段/.ds_no* 阶段/.ds_yes*
        return 1
    fi
    if ! timeout $TIMEOUT_COMPILE ./日月.exe 阶段/.ds_yes.心 阶段/.ds_yes > 阶段/.ds_yes_cmp 2>&1; then
        echo "FAIL: 析构IR（含析构版编译失败）"
        sed 's/\r//' 阶段/.ds_yes_cmp | head -5
        rm -f 阶段/.ds_no* 阶段/.ds_yes*
        return 1
    fi
    if diff -q 阶段/.ds_no.ll 阶段/.ds_yes.ll > /dev/null 2>&1; then
        echo "FAIL: 析构IR（两版 IR 完全相同，析构未产生代码）"
        rm -f 阶段/.ds_no* 阶段/.ds_yes*
        return 1
    fi
    diff -u 阶段/.ds_no.ll 阶段/.ds_yes.ll > 阶段/.ds_diff 2>&1
    # 允许的差异行：析构函数定义 / 其自参存储 / 调用点的实参加载与调用。
    # 空行也允许：函数体缓冲统一带一个换行，析构定义体内因此会出现空行（与其它函数一致）。
    p_ds='^[+-](定义 内部 空类型 @[^ ]*_析构[(]指针 %[^ ]*_in[)] [{]|入口:|%[^ ]* = 分配 指针, 对齐 8|存储 指针 %[^ ]*_in, 指针 %[^ ]*, 对齐 8|返回 空类型|[}]|  %tmp[0-9]+ = 加载 指针, 指针 %[^ ]*, 对齐 8|调用 空类型 [(]指针[)] @[^ ]*_析构[(]指针 %tmp[0-9]+[)])|^[+-]$'
    BAD=$(/usr/bin/grep -E '^[+-]' 阶段/.ds_diff | /usr/bin/grep -vE '^(---|\+\+\+)' \
        | /usr/bin/grep -vE "$p_ds")
    rm -f 阶段/.ds_no* 阶段/.ds_yes* 阶段/.ds_diff
    if [ -n "$BAD" ]; then
        echo "FAIL: 析构IR（出现析构调用之外的差异）"
        echo "$BAD" | head -10
        return 1
    fi
    echo "OK: 析构IR差异仅限析构调用"
    return 0
}

# b7 库驱动发射一致性：直接编译 → 导出 AST 库 → 由库发射，三份 .ll 必须字节一致。
# 覆盖无导入小样（简单测试/闭包）、多特性语法（新语法全面测试）、含导入（JSON测试）。
# 依赖 rydb 命令行（D:\src\riyue\rydb\构建\命令行.exe）；缺失时跳过，不计入通过数。
# 临时文件放仓库根（ASCII 路径）：clang 按 ANSI 代码页解释中文目录名会产出乱码目录。
库发射一致性自测() {
    RYDB_CLI=/d/src/riyue/rydb/构建/命令行.exe
    if [ ! -f "$RYDB_CLI" ]; then
        echo "SKIP: 库发射一致性（缺少 $RYDB_CLI）"
        return 0
    fi
    LGS="简单测试 闭包 新语法全面测试 JSON测试"
    BAD=""
    I=0
    for n in $LGS; do
        I=$((I + 1))
        f="示例/$n.心"
        [ -f "$f" ] || continue
        a="_lg${I}_a.ll"; b="_lg${I}_b.ll"; db="_lg${I}.rydb"
        rm -f "$a" "$b" "_lg${I}_exp.ll" "$db" "$db".*
        timeout $TIMEOUT_COMPILE ./日月.exe "$f" "$a" 2>/dev/null 1>/dev/null
        ra=$?
        timeout $TIMEOUT_COMPILE ./日月.exe "$f" "_lg${I}_exp.ll" "--导出AST库=$db" 2>/dev/null 1>/dev/null
        re=$?
        timeout $TIMEOUT_COMPILE ./日月.exe "$b" "--库发射=$db" 2>/dev/null 1>/dev/null
        rb=$?
        if [ $ra -ne 0 ] || [ $re -ne 0 ] || [ $rb -ne 0 ]; then
            echo "FAIL: 库发射 $n (direct=$ra export=$re emit=$rb)"
            BAD="$BAD $n(rc)"
        elif ! cmp -s "$a" "$b"; then
            echo "FAIL: 库发射 $n (.ll 与直接编译不一致)"
            BAD="$BAD $n(diff)"
        fi
        rm -f "$a" "$b" "_lg${I}_exp.ll" "$db" "$db".*
    done
    if [ -z "$BAD" ]; then
        echo "OK: 库发射一致性（直接编译 = 导出库→库发射：$LGS）"
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 库发射:$BAD"
    fi
}

# V0 契约运行时断言自测（2026-12-19）：`@前置` 为假时，双链产物都必须打印
# `错误[C026]: 契约失败: …` 并以退出码 1 中止。
# 计入门禁（失败即 Fail+1），但不计入 Pass（Pass 只统计 示例/*.心）。
契约断言自测() {
    rm -f 阶段/.qa_失败.心 阶段/.qa_自举.exe 阶段/.qa_自举.exe.ll 阶段/.qa_自举.exe.bc 阶段/.qa_自举.err 阶段/.qa_自举.out
    rm -f 阶段/.qa_宿主.exe 阶段/.qa_宿主.exe.ll 阶段/.qa_宿主.exe.bc 阶段/.qa_宿主.err 阶段/.qa_宿主.out
    cat > 阶段/.qa_失败.心 <<'EOF'
@前置{1 > 2}
函数 (值:整数)受检(空) {
    (值)打印;
}

函数 主程序 {
    (7)受检;
}
EOF
    timeout $TIMEOUT_COMPILE ./日月.exe 阶段/.qa_失败.心 阶段/.qa_自举.exe > /dev/null 2> 阶段/.qa_自举.err
    if [ ! -f 阶段/.qa_自举.exe ]; then
        echo "FAIL: 契约断言（自举链未产出可执行文件）"
        sed 's/\r//' 阶段/.qa_自举.err | head -5
        return 1
    fi
    timeout $TIMEOUT_RUN 阶段/.qa_自举.exe > /dev/null 2> 阶段/.qa_自举.out
    qa_rc=$?
    if [ "$qa_rc" -ne 1 ]; then
        echo "FAIL: 契约断言（自举链退出码 $qa_rc，期望 1）"
        sed 's/\r//' 阶段/.qa_自举.out | head -5
        return 1
    fi
    if ! grep -q -F "错误[C026]" 阶段/.qa_自举.out; then
        echo "FAIL: 契约断言（自举链未输出 C026）"
        sed 's/\r//' 阶段/.qa_自举.out | head -5
        return 1
    fi
    timeout $TIMEOUT_COMPILE ./引导.exe 阶段/.qa_失败.心 阶段/.qa_宿主.exe > /dev/null 2> 阶段/.qa_宿主.err
    if [ ! -f 阶段/.qa_宿主.exe ]; then
        echo "FAIL: 契约断言（宿主链未产出可执行文件）"
        sed 's/\r//' 阶段/.qa_宿主.err | head -5
        return 1
    fi
    timeout $TIMEOUT_RUN 阶段/.qa_宿主.exe > /dev/null 2> 阶段/.qa_宿主.out
    qa_rc=$?
    if [ "$qa_rc" -ne 1 ]; then
        echo "FAIL: 契约断言（宿主链退出码 $qa_rc，期望 1）"
        sed 's/\r//' 阶段/.qa_宿主.out | head -5
        return 1
    fi
    if ! grep -q -F "错误[C026]" 阶段/.qa_宿主.out; then
        echo "FAIL: 契约断言（宿主链未输出 C026）"
        sed 's/\r//' 阶段/.qa_宿主.out | head -5
        return 1
    fi
    rm -f 阶段/.qa_失败.心 阶段/.qa_自举.exe 阶段/.qa_自举.exe.ll 阶段/.qa_自举.exe.bc 阶段/.qa_自举.err 阶段/.qa_自举.out
    rm -f 阶段/.qa_宿主.exe 阶段/.qa_宿主.exe.ll 阶段/.qa_宿主.exe.bc 阶段/.qa_宿主.err 阶段/.qa_宿主.out
    echo "OK: 契约断言（双链：C026 + 退出码 1）"
    return 0
}

专项自测() {
    # 前置构建：示例/C互操作测试.心 运行期要加载 ./_cinterop.dll，分片模式也必须先
    # 构建，否则该用例必然失败（缺的是依赖，不是用例本身）。
    if ! 构建C互操作库; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST C互操作库(cmp)"
    fi
    if [ "$SHARD_TOTAL" -gt 1 ]; then
        return 0
    fi

    if ! 运行时读取自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 运行时读取自测"
    fi
    if ! 链接互操作自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 链接互操作"
    fi
    if ! 头文件导入自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 头文件导入"
    fi
    if ! 结构体按值自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 结构体按值"
    fi
    if ! 档位自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 档位"
    fi
    if ! 错误诊断自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 错误诊断"
    fi
    if ! 析构IR自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 析构IR"
    fi
    if ! 裸机自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 裸机"
    fi
    if ! 调用约定自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 调用约定"
    fi
    if ! 栈对齐自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 栈对齐"
    fi
    if ! 契约断言自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 契约断言"
    fi
    if ! ABI导出自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST ABI导出"
    fi
    if ! 跳转自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST 跳转"
    fi
    if ! ISA原语双链自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST ISA双链"
    fi
    if ! LTO与PGO自测; then
        FAIL=$((FAIL + 1))
        FAIL_LIST="$FAIL_LIST LTO/PGO"
    fi
    库发射一致性自测
}

运行回归() {
    # 全量模式：前置构建 + 全套专项自测；分片模式只做前置构建（C 互操作库），
    # 其余全局检查（链接、头文件、结构体按值、档位、错误诊断）每片重复跑既无
    # 意义又最吃内存，故跳过。
    专项自测

    CASES=(示例/*.心)
    N_CASES=${#CASES[@]}
    FROM=1
    TO=$N_CASES
    EXPECT_PASS=$MIN_PASS
    if [ "$SHARD_TOTAL" -gt 1 ]; then
        CHUNK=$(( (N_CASES + SHARD_TOTAL - 1) / SHARD_TOTAL ))
        FROM=$(( (SHARD_INDEX - 1) * CHUNK + 1 ))
        TO=$(( FROM + CHUNK - 1 ))
        [ "$TO" -gt "$N_CASES" ] && TO=$N_CASES
        if [ "$FROM" -gt "$N_CASES" ]; then
            echo "分片 $SHARD_INDEX/$SHARD_TOTAL 无对应用例（用例总数 $N_CASES），请检查分片参数" >&2
            return 1
        fi
        EXPECT_PASS=$((TO - FROM + 1))
        echo "分片 $SHARD_INDEX/$SHARD_TOTAL：用例序号 $FROM..$TO（$EXPECT_PASS 例），已跳过其余专项自测"
    fi

    IDX=0
    for f in "${CASES[@]}"; do
        IDX=$((IDX + 1))
        [ "$IDX" -lt "$FROM" ] && continue
        [ "$IDX" -gt "$TO" ] && break
        name=$(basename "$f" .心)
        # 该用例自身还要编译并执行 6 个子用例（每个子编译都启动 日月 / llvm-as / llc / ld），
        # 慢宿主（杀软扫描 / 进程启动慢）上 30 秒会误判超时；单列放宽（仍有限，可捕获真挂起）。
        case_run_timeout=$TIMEOUT_RUN
        case "$name" in
            测试运行器闭环测试) case_run_timeout=300 ;;
        esac
        CASE_NO=$((CASE_NO + 1))
        if [ $((CASE_NO % MEM_GUARD_EVERY)) -eq 0 ]; then
            if ! 守卫; then
                FAIL=$((FAIL + 1))
                FAIL_LIST="$FAIL_LIST $name(oom_abort)"
                break
            fi
        else
            清理产物
        fi
        timeout $TIMEOUT_COMPILE ./日月.exe "$f" out_t 2>/dev/null 1>/dev/null
        rc=$?
        retry=0
        while [ $rc -eq 124 ] && [ $retry -lt $COMPILE_RETRY ]; do
            清理残留
            retry=$((retry + 1))
            echo "RETRY: $name (compile, $retry/$COMPILE_RETRY)"
            timeout $TIMEOUT_COMPILE ./日月.exe "$f" out_t 2>/dev/null 1>/dev/null
            rc=$?
        done
        if [ $rc -eq 124 ]; then
            echo "TIMEOUT: $name (compile)"
            FAIL=$((FAIL + 1))
            FAIL_LIST="$FAIL_LIST $name(cmp_timeout)"
            清理残留
            continue
        fi
        if [ $rc -ne 0 ]; then
            echo "FAIL: $name (compile)"
            FAIL=$((FAIL + 1))
            FAIL_LIST="$FAIL_LIST $name(cmp)"
            清理残留
            continue
        fi
        if [ -f "示例/${name}.期望错" ]; then
            # 期望运行期「被拦截并中止」（如越界）：编译须成功、退出码须非零、
            # 且 stderr（去 \r / 去空行）须等于 .期望错 内容。
            timeout $case_run_timeout $OUT_EXE > 阶段/.rt_out 2> 阶段/.rt_err
            rc_run=$?
            actual_err=$(sed 's/\r//' 阶段/.rt_err | sed '/^[[:space:]]*$/d')
            expected_err=$(cat "示例/${name}.期望错")
            if [ $rc_run -eq 124 ]; then
                echo "TIMEOUT: $name (run)"
                FAIL=$((FAIL + 1))
                FAIL_LIST="$FAIL_LIST $name(rt_timeout)"
            elif [ $rc_run -eq 0 ]; then
                echo "FAIL: $name (期望运行期中止，但正常退出)"
                FAIL=$((FAIL + 1))
                FAIL_LIST="$FAIL_LIST $name(rt_ok)"
            elif [ "$actual_err" != "$expected_err" ]; then
                echo "FAIL: $name (运行时诊断不匹配)"
                FAIL=$((FAIL + 1))
                FAIL_LIST="$FAIL_LIST $name(rt_err)"
            else
                echo "OK: $name (运行期越界被拦截)"
                PASS=$((PASS + 1))
            fi
        elif [ -f "示例/${name}.期望" ]; then
            actual=$(timeout $case_run_timeout $OUT_EXE 2>/dev/null | sed 's/\r//')
            rc_run=$?
            if [ $rc_run -eq 124 ]; then
                echo "TIMEOUT: $name (run)"
                FAIL=$((FAIL + 1))
                FAIL_LIST="$FAIL_LIST $name(rt_timeout)"
            else
                expected=$(cat "示例/${name}.期望")
                if [ "$actual" = "$expected" ]; then
                    echo "OK: $name (output match)"
                    PASS=$((PASS + 1))
                else
                    echo "FAIL: $name (output mismatch)"
                    FAIL=$((FAIL + 1))
                    FAIL_LIST="$FAIL_LIST $name(out)"
                fi
            fi
        else
            timeout $case_run_timeout $OUT_EXE 2>/dev/null 1>/dev/null
            rc2=$?
            if [ $rc2 -eq 124 ]; then
                echo "TIMEOUT: $name (run)"
                FAIL=$((FAIL + 1))
                FAIL_LIST="$FAIL_LIST $name(rt_timeout)"
            elif [ $rc2 -eq 0 ]; then
                echo "OK: $name"
                PASS=$((PASS + 1))
            else
                echo "FAIL: $name (runtime)"
                FAIL=$((FAIL + 1))
                FAIL_LIST="$FAIL_LIST $name(rt)"
            fi
        fi
        清理产物
    done

    rm -f out_t out_t.exe out_t.ll out_t.s out_t.o
    rm -f _cinterop.dll
    rm -f _clink_add.o _clink_mul.o _clink_sub.o _clink.a
    rm -rf _clink_lib
    rm -rf _pgo_smoke
    rm -f _lg*_a.ll _lg*_b.ll _lg*_exp.ll
    rm -f _lg*.rydb _lg*.rydb.*

    echo ""
    echo "=== Result ==="
    echo "Pass: $PASS  Fail: $FAIL"
    if [ $FAIL -gt 0 ]; then
        echo "Failed:$FAIL_LIST"
    fi
    if [ "$FAIL" -eq 0 ] && [ "$PASS" -ge "$EXPECT_PASS" ]; then
        echo "门禁: 通过 (Pass=$PASS >= $EXPECT_PASS, Fail=0)"
        return 0
    fi
    echo "门禁: 未通过 (Pass=$PASS, Fail=$FAIL；要求 Pass>=$EXPECT_PASS 且 Fail=0)"
    return 1
}

mkdir -p 阶段
: > "$LOG"

# R11 并发自锁：同一时刻只允许一个回归实例。两份 LLVM 工具链并发压提交内存会触发
# MSYS2 fork 半残乃至整机 bugcheck，故用 mkdir 的原子性做互斥锁；持有者 PID 失活
# （kill -0 失败）视为上次异常退出，自动清理后接管。
LOCK=阶段/.运行锁
if [ -d "$LOCK" ]; then
    OWNER=$(cat "$LOCK/pid" 2>/dev/null | tr -dc '0-9')
    if [ -n "$OWNER" ] && kill -0 "$OWNER" 2>/dev/null; then
        echo "ABORT: 已有回归在运行（PID $OWNER，锁 $LOCK）；禁止并发编译"
        exit 3
    fi
    rm -f "$LOCK/pid"
    rmdir "$LOCK" 2>/dev/null
fi
if ! mkdir "$LOCK" 2>/dev/null; then
    echo "ABORT: 无法获取运行锁 $LOCK（可能有另一实例刚启动）"
    exit 3
fi
echo "$$" > "$LOCK/pid"
释放锁() {
    rm -f "$LOCK/pid"
    rmdir "$LOCK" 2>/dev/null
}
trap 释放锁 EXIT INT TERM

# 跑前清场 + 提交内存预检：避免上一轮残留的 日月/out_t 占着文件锁与提交内存；
# 提交内存不足时宁可不开跑，也不要让 MSYS2 fork 失败把整机拖垮。
if ! 守卫; then
    echo "门禁: 未通过 (启动时提交内存不足，未开跑)"
    exit 9
fi
set -o pipefail
运行回归 2>&1 | tee "$LOG"
RC=$?
清理残留
exit "$RC"
