#!/bin/bash
# 日月证明助手 · W1-1 内核测试
# 构建并运行断言式内核测试；失败用例已由程序以退出码 1 报告。
set -e
cd "$(dirname "$0")/../.." || exit 9

export MSYS2_ARG_CONV_EXCL='*'
export PATH="/d/src/riyue/rylang/llvm/llvm-build/bin:/d/msys2/mingw64/bin:/usr/bin:/bin:/c/Windows/System32"

bash 证明助手/工具/构建.sh

case "$(uname -s)" in
    Linux)
        TEST_KERNEL=./证明助手/构建/内核测试
        TEST_IND=./证明助手/构建/归纳测试
        TEST_EQ=./证明助手/构建/等式测试
        TEST_ELAB=./证明助手/构建/月证测试
        TEST_TAC=./证明助手/构建/策略测试
        TEST_PROG=./证明助手/构建/程序测试
        TEST_LIST=./证明助手/构建/列表测试
        TEST_ORD=./证明助手/构建/顺序测试
        TEST_SORT=./证明助手/构建/排序测试
        TEST_CHECK=./证明助手/构建/检查器测试
        TEST_OBJ=./证明助手/构建/对象测试
        CHECKER=./证明助手/构建/独立检查器
        REPORT=./证明助手/构建/可信基报告
        ;;
    *)
        TEST_KERNEL=./证明助手/构建/内核测试.exe
        TEST_IND=./证明助手/构建/归纳测试.exe
        TEST_EQ=./证明助手/构建/等式测试.exe
        TEST_ELAB=./证明助手/构建/月证测试.exe
        TEST_TAC=./证明助手/构建/策略测试.exe
        TEST_PROG=./证明助手/构建/程序测试.exe
        TEST_LIST=./证明助手/构建/列表测试.exe
        TEST_ORD=./证明助手/构建/顺序测试.exe
        TEST_SORT=./证明助手/构建/排序测试.exe
        TEST_CHECK=./证明助手/构建/检查器测试.exe
        TEST_OBJ=./证明助手/构建/对象测试.exe
        CHECKER=./证明助手/构建/独立检查器.exe
        REPORT=./证明助手/构建/可信基报告.exe
        ;;
esac

RC=0
"$TEST_KERNEL" || RC=1
"$TEST_IND" || RC=1
"$TEST_EQ" || RC=1
"$TEST_ELAB" || RC=1
"$TEST_TAC" || RC=1
"$TEST_PROG" || RC=1
"$TEST_LIST" || RC=1
"$TEST_ORD" || RC=1
"$TEST_SORT" || RC=1
"$TEST_CHECK" || RC=1
"$TEST_OBJ" || RC=1

# 独立检查器（单独进程，只链接内核 + 对象格式）：好对象必须通过，坏对象必须拒绝
"$CHECKER" 证明助手/构建/对象.日月证 || RC=1
if "$CHECKER" 证明助手/构建/对象_坏.日月证; then
    echo "失败: 独立检查器接受了被篡改的对象文件" >&2
    RC=1
fi

# 可信基行数报告：打印各层行数，可信层超出 3000 行预算则失败
"$REPORT" || RC=1
exit $RC
