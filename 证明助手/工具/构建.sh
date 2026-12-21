#!/bin/bash
# 日月证明助手 · W1-1 内核构建
# 用自举链 日月.exe（仓库根）编译 证明助手/测试/内核测试.心 → 证明助手/构建/内核测试.exe。
# 必须在仓库根运行：日月.exe 的 musl 安装树探测依赖 exe 目录/相对 cwd。
set -e
cd "$(dirname "$0")/../.." || exit 9

export MSYS2_ARG_CONV_EXCL='*'
export PATH="/d/src/riyue/rylang/llvm/llvm-build/bin:/d/msys2/mingw64/bin:/usr/bin:/bin:/c/Windows/System32"

if [ ! -x ./日月.exe ]; then
    echo "错误: 缺少仓库根 日月.exe（先构建自举编译器）" >&2
    exit 1
fi

mkdir -p 证明助手/构建
./日月.exe 证明助手/测试/内核测试.心 证明助手/构建/内核测试
./日月.exe 证明助手/测试/归纳测试.心 证明助手/构建/归纳测试
./日月.exe 证明助手/测试/等式测试.心 证明助手/构建/等式测试
./日月.exe 证明助手/测试/月证测试.心 证明助手/构建/月证测试
./日月.exe 证明助手/测试/策略测试.心 证明助手/构建/策略测试
./日月.exe 证明助手/测试/程序测试.心 证明助手/构建/程序测试
./日月.exe 证明助手/测试/列表测试.心 证明助手/构建/列表测试
echo "构建完成: 内核测试 / 归纳测试 / 等式测试 / 月证测试 / 策略测试 / 程序测试 / 列表测试"
