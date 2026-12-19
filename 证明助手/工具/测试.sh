#!/bin/bash
# 日月证明助手 · W1-1 内核测试
# 构建并运行断言式内核测试；失败用例已由程序以退出码 1 报告。
set -e
cd "$(dirname "$0")/../.." || exit 9

export MSYS2_ARG_CONV_EXCL='*'
export PATH="/d/src/riyue/rylang/llvm/llvm-build/bin:/d/msys2/mingw64/bin:/usr/bin:/bin:/c/Windows/System32"

bash 证明助手/工具/构建.sh

case "$(uname -s)" in
    Linux) TEST_EXE=./证明助手/构建/内核测试 ;;
    *)     TEST_EXE=./证明助手/构建/内核测试.exe ;;
esac

"$TEST_EXE"
