#!/bin/bash
# 错误诊断测试（改进计划 Task 3.4）
#
# 断言：语义 / 语法 / 入口 / 导入 / 档位 五类错误都给出**带错误码**的诊断，
#       且编译失败时**不产出中间产物**（避免「报错却仍生成半成品」）。
# 覆盖错误码：C001 未声明标识符、C003 解析失败（含选择性导入名单非法）、
#             C004 无法读取输入文件、C005 找不到模块 / 循环导入 / 导入别名
#             （未定义别名、未导出成员、重复别名，R13；
#               类型位置引用未导出类型，R15）、C014 未知档位、
#             C008 交叉 / WASI 未支持调用（R10 10D）、
#             C018 实参个数不匹配（少传 / 多传）、C007 遍历非数组（R12）、
#             未声明函数调用报 C001（R12）、C020 结构体成员名拼错（R12）、
#             C021 声明点未知类型名（R12）、
#             C019 析构声明错误（带参数 / 声明返回值 / 重复声明，R9）、
#             C017 嵌套过深（500 层合法须正常产出；1200 层超解析阀须报 C017 且不产物）。
# 依赖：仓库根的 日月.exe（`make 日月.exe`）。由 run_tests.sh 的「错误诊断自测」调用，
#       也可单独执行：`bash 测试/错误诊断测试.sh`（退出码非 0 即失败）。
cd "$(dirname "$0")/.." || exit 9
# 单独执行时也需要关闭 MSYS 的路径转换：日月.exe 是原生 Windows 程序，
# 否则「阶段/.错误诊断/xxx.心」会被改写成「阶段D:/msys2/...」。
export MSYS_NO_PATHCONV=1

# rysys 兼容：/usr/bin/timeout 属于 Cygwin，跨这一跳会剥掉 TMP/TEMP/TMPDIR/COMSPEC/OS。
# 保留系统 timeout（自身不派生 sleep），在它内部用 env 显式补回这些变量；
# 不要自研 bash 看门狗，rysys 下 kill 无法可靠回收其子进程。
case "$(uname -s)" in
    Linux) ;;
    *)
        mkdir -p _tmp
        export TMP="$(cd _tmp && pwd -W)"
        export TEMP="$TMP"
        export TMPDIR="$PWD/_tmp"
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

WORK=阶段/.错误诊断
rm -rf "$WORK"
mkdir -p "$WORK"

PASS=0
FAIL=0
TMO=120

# check_case NAME SRC EXPECT_CODE OUT_TAG [EXTRA CLI ARGS...]
check_case() {
    name="$1"
    src="$2"
    want="$3"
    out="$WORK/$4.ll"
    shift 4

    rm -f "$out"
    run_logged "$WORK/$4.log" timeout $TMO "${COMPILER:-./日月.exe}" "$@" "$src" "$out"

    if [ -f "$out" ]; then
        echo "FAIL: $name（编译失败却仍产生产物）"
        FAIL=$((FAIL + 1))
        return
    fi
    if ! echo "$got" | grep -q -F "错误[$want]"; then
        echo "FAIL: $name（未报 $want）"
        echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
        FAIL=$((FAIL + 1))
        return
    fi
    echo "OK: $name（$want）"
    PASS=$((PASS + 1))
}

run_logged() {
    local log="$1"; shift
    "$@" > "$log" 2>&1
    local rc=$?
    got=$(/usr/bin/cat "$log" 2>/dev/null | /usr/bin/tr -d '\r')
    return "$rc"
}

echo "=== 错误诊断测试 ==="

printf '%s' '函数 主程序 { (未定义变量)打印; }' > "$WORK/未声明.心"
check_case "未声明标识符" "$WORK/未声明.心" C001 未声明

printf '%s' '函数 主程序 {' > "$WORK/语法残缺.心"
check_case "解析失败" "$WORK/语法残缺.心" C003 语法残缺

check_case "输入文件不存在" "$WORK/不存在.心" C004 不存在

printf '%s' '导入 "阶段/.错误诊断/不存在模块.心"; 函数 主程序 { ("x")打印; }' > "$WORK/缺模块.心"
check_case "找不到模块" "$WORK/缺模块.心" C005 缺模块

printf '%s' '导入 "阶段/.错误诊断/乙.心"; 函数 主程序 { ("甲")打印; }' > "$WORK/甲.心"
printf '%s' '导入 "阶段/.错误诊断/甲.心"; 函数 辅助 { ("乙")打印; }' > "$WORK/乙.心"
check_case "循环导入" "$WORK/甲.心" C005 循环

printf '%s' '导入 "示例/选择性导入/工具模块.心" { 1 }; 函数 主程序 { ("x")打印; }' > "$WORK/导入名单.心"
check_case "选择性导入名单内应为标识符" "$WORK/导入名单.心" C003 导入名单

printf '%s' '函数 主程序 { ("档位")打印; }' > "$WORK/档位.心"
check_case "未知档位取值" "$WORK/档位.心" C014 档位 --档位=怪

# R2（C018）：实参个数必须与形参个数一致——少传、多传都报编译期错误，
# 不再把缺失形参留给栈上垃圾值（ryrtos A3 曾因此伪装成「协程内内核函数失效」）。
printf '%s\n' '函数 (甲:整数, 乙:整数)两数和(0 = 和:整数) { 甲 + 乙 = 和; }' \
              '函数 主程序 { (1)两数和; }' > "$WORK/实参过少.心"
check_case "实参过少" "$WORK/实参过少.心" C018 实参过少

printf '%s\n' '函数 (甲:整数, 乙:整数)两数和(0 = 和:整数) { 甲 + 乙 = 和; }' \
              '函数 主程序 { (1, 2, 3)两数和; }' > "$WORK/实参过多.心"
check_case "实参过多" "$WORK/实参过多.心" C018 实参过多

# R12：静默容错普查 —— ①调用未声明的函数（此前自举链当外部符号发 `调用 空类型`
# 并产出产物）；②遍历非数组（此前自举链只打印 C007 不置失败标志，仍产出产物）。
printf '%s' '函数 主程序 { (1)不存在的函数; }' > "$WORK/未定义函数.心"
check_case "调用未声明函数" "$WORK/未定义函数.心" C001 未定义函数

printf '%s\n' '函数 主程序 { 0 = 非数组; 遍历 (值 : 非数组) { (值)打印; } }' > "$WORK/遍历非数组.心"
check_case "遍历非数组" "$WORK/遍历非数组.心" C007 遍历非数组

# R12 ⑧：结构体成员名拼错 —— 此前宿主链抛「未定义的成员」无错误码、自举链静默
# 产出 `整数32 `（空索引）IR 把错误推给 llvm-as。现须编译期报 C020 且不产物。
printf '%s\n' '结构体 点 { 横: 整数; 纵: 整数; }' \
              '函数 主程序 { 点 { 横: 1, 纵: 2 } = 坐标; (坐标.横错)打印; }' > "$WORK/成员名拼错.心"
check_case "成员名拼错" "$WORK/成员名拼错.心" C020 成员名拼错

# R12 ③④：声明点未知类型名 —— 此前 类型名到局部码 / 类型名到IR 静默退化为
# 双精度 / 指针，拼错的类型名一路带进 IR 才由 llvm 报错。现须在声明点报 C021。
printf '%s\n' '函数 主程序 { 0 = 甲:怪类型; (甲)打印; }' > "$WORK/未知类型名变量.心"
check_case "变量注解未知类型名" "$WORK/未知类型名变量.心" C021 未知类型名变量

printf '%s\n' '结构体 点 { 横: 怪类型; }' \
              '函数 主程序 { ("x")打印; }' > "$WORK/未知类型名成员.心"
check_case "结构体成员未知类型名" "$WORK/未知类型名成员.心" C021 未知类型名成员

# R13：导入别名 —— 未定义别名 / 未导出成员 / 重复别名 三判例都须报 C005，
# 且不得产出产物（别名映射在文本包含前生效，解析阶段就必须拦住）。
printf '%s\n' '导入 "示例/导入别名/模块甲.心" 为 甲;' \
              '函数 主程序 { (丙.版本())打印; }' > "$WORK/别名未定义.心"
check_case "未定义导入别名" "$WORK/别名未定义.心" C005 别名未定义

printf '%s\n' '导入 "示例/导入别名/模块甲.心" 为 甲;' \
              '函数 主程序 { (甲.不存在())打印; }' > "$WORK/别名未导出.心"
check_case "导入别名未导出成员" "$WORK/别名未导出.心" C005 别名未导出

printf '%s\n' '导入 "示例/导入别名/模块甲.心" 为 甲;' \
              '导入 "示例/导入别名/模块乙.心" 为 甲;' \
              '函数 主程序 { (甲.版本())打印; }' > "$WORK/别名重复.心"
check_case "导入别名重复" "$WORK/别名重复.心" C005 别名重复

# R15：别名导入的结构体 / 枚举 / 全局变量 / 类型别名同样受导出集合校验，
# 类型位置引用未导出类型也须在解析/合并期报 C005，且不产产物。
printf '%s\n' '导入 "示例/导入别名/模块丙.心" 为 丙;' \
              '函数 主程序 { 0 = 值:丙.不存在类型; ("x")打印; }' > "$WORK/别名未导出类型.心"
check_case "别名未导出类型" "$WORK/别名未导出类型.心" C005 别名未导出类型

# R9：析构声明约束 —— 带参数 / 声明返回值 / 同一结构体重复声明都须报 C019，
# 且不得产出产物（文法放宽到能解析参数表与返回值表，约束由语义层给出）。
printf '%s\n' '结构体 甲 { 值: 整数; 析构(参数:整数) { } }' \
              '函数 主程序 { ("x")打印; }' > "$WORK/析构带参.心"
check_case "析构不能声明参数" "$WORK/析构带参.心" C019 析构带参

printf '%s\n' '结构体 甲 { 值: 整数; 析构() (0 = 结果:整数) { 0 = 结果; } }' \
              '函数 主程序 { ("x")打印; }' > "$WORK/析构带返回.心"
check_case "析构不能声明返回值" "$WORK/析构带返回.心" C019 析构带返回

printf '%s\n' '结构体 甲 { 值: 整数; 析构() { } 析构() { } }' \
              '函数 主程序 { ("x")打印; }' > "$WORK/析构重复.心"
check_case "同一结构体重复析构" "$WORK/析构重复.心" C019 析构重复

# 深嵌套安全阀（8JT）：300 层嵌套括号必须**不崩溃**——
# 要么正常产出产物（说明未触及 512 的解析深度上界），要么给出带码诊断
# （错误[C0xx]，C003 解析失败 / C017 嵌套过深）；不得以超时或信号退出（128+n）。
# 判据取「有界且可解释」，而非绑定某一个错误码，避免把上界调小后判例失真。
printf '%s' '函数 主程序 { ' > "$WORK/深嵌套.心"
i=0
while [ "$i" -lt 300 ]; do printf '(' >> "$WORK/深嵌套.心"; i=$((i + 1)); done
printf '%s' '1' >> "$WORK/深嵌套.心"
i=0
while [ "$i" -lt 300 ]; do printf ')' >> "$WORK/深嵌套.心"; i=$((i + 1)); done
printf '%s\n' ')打印; }' >> "$WORK/深嵌套.心"

rm -f "$WORK/深嵌套.ll"
run_logged "$WORK/深嵌套.log" timeout $TMO ./日月.exe "$WORK/深嵌套.心" "$WORK/深嵌套.ll"
rc=$?
if [ "$rc" -ge 124 ]; then
    echo "FAIL: 深嵌套 300 层（超时或崩溃退出，退出码 $rc）"
    FAIL=$((FAIL + 1))
elif [ "$rc" -eq 0 ] && [ -f "$WORK/深嵌套.ll" ]; then
    echo "OK: 深嵌套 300 层（正常产出，未触及解析深度上界）"
    PASS=$((PASS + 1))
elif echo "$got" | grep -q -F '错误[C0'; then
    echo "OK: 深嵌套 300 层（安全阀拒绝并报码）"
    PASS=$((PASS + 1))
else
    echo "FAIL: 深嵌套 300 层（失败但无带码诊断，退出码 $rc）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

# 合法 300 层嵌套（正例）：上面的判例断言「有界」，这里断言「不误伤」——
# 300 层括号是合法代码，必须正常编译出 .ll（约 5100 帧，距 16384 阀尚有富余），
# 而不是靠报 C003 兜底。
printf '%s' '函数 主程序 { ' > "$WORK/合法深嵌套.心"
i=0
while [ "$i" -lt 300 ]; do printf '(' >> "$WORK/合法深嵌套.心"; i=$((i + 1)); done
printf '%s' '1' >> "$WORK/合法深嵌套.心"
i=0
while [ "$i" -lt 300 ]; do printf ')' >> "$WORK/合法深嵌套.心"; i=$((i + 1)); done
printf '%s\n' '打印; }' >> "$WORK/合法深嵌套.心"

rm -f "$WORK/合法深嵌套.ll"
run_logged "$WORK/合法深嵌套.log" timeout $TMO ./日月.exe "$WORK/合法深嵌套.心" "$WORK/合法深嵌套.ll"
rc=$?
if [ "$rc" -eq 0 ] && [ -s "$WORK/合法深嵌套.ll" ]; then
    echo "OK: 合法深嵌套 300 层（正常产出 .ll）"
    PASS=$((PASS + 1))
else
    echo "FAIL: 合法深嵌套 300 层（退出码 $rc，未产出 .ll）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

# 解析深度阀（16384）：阀值必须高于「发射层 / AST 遍历 512 层」语义上限的实际
# 穿透量（表达式括号每层约 17 条规则），否则合法嵌套会先被解析阀截断——此前阀值
# 取 8192，约 482 层就静默失败（只报 C003，看不出是深度问题）。500 层在 512 语义
# 上限之内，必须正常产出 .ll。
printf '%s' '函数 主程序 { ' > "$WORK/合法深嵌套500.心"
i=0
while [ "$i" -lt 500 ]; do printf '(' >> "$WORK/合法深嵌套500.心"; i=$((i + 1)); done
printf '%s' '1' >> "$WORK/合法深嵌套500.心"
i=0
while [ "$i" -lt 500 ]; do printf ')' >> "$WORK/合法深嵌套500.心"; i=$((i + 1)); done
printf '%s\n' '打印; }' >> "$WORK/合法深嵌套500.心"

rm -f "$WORK/合法深嵌套500.ll"
run_logged "$WORK/合法深嵌套500.log" timeout $TMO ./日月.exe "$WORK/合法深嵌套500.心" "$WORK/合法深嵌套500.ll"
rc=$?
if [ "$rc" -eq 0 ] && [ -s "$WORK/合法深嵌套500.ll" ]; then
    echo "OK: 合法深嵌套 500 层（正常产出 .ll，解析阀未抢占 512 语义上限）"
    PASS=$((PASS + 1))
else
    echo "FAIL: 合法深嵌套 500 层（退出码 $rc，未产出 .ll）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

# 超过解析深度阀（16384）：必须报 C017（明确「嵌套过深」）、不产产物、不超时/崩溃。
# 此前阀触发时静默置解析失败，只报 C003 解析失败，完全看不出是嵌套过深。
printf '%s' '函数 主程序 { ' > "$WORK/超深嵌套.心"
i=0
while [ "$i" -lt 1200 ]; do printf '(' >> "$WORK/超深嵌套.心"; i=$((i + 1)); done
printf '%s' '1' >> "$WORK/超深嵌套.心"
i=0
while [ "$i" -lt 1200 ]; do printf ')' >> "$WORK/超深嵌套.心"; i=$((i + 1)); done
printf '%s\n' '打印; }' >> "$WORK/超深嵌套.心"

rm -f "$WORK/超深嵌套.ll"
run_logged "$WORK/超深嵌套.log" timeout $TMO ./日月.exe "$WORK/超深嵌套.心" "$WORK/超深嵌套.ll"
rc=$?
if [ "$rc" -ge 124 ]; then
    echo "FAIL: 超深嵌套 1200 层（超时或崩溃退出，退出码 $rc）"
    FAIL=$((FAIL + 1))
elif [ "$rc" -ne 0 ] && [ ! -f "$WORK/超深嵌套.ll" ] && echo "$got" | grep -q -F '错误[C017]' && echo "$got" | grep -q -F '嵌套过深'; then
    echo "OK: 超深嵌套 1200 层（报 C017，不产产物）"
    PASS=$((PASS + 1))
else
    echo "FAIL: 超深嵌套 1200 层（退出码 $rc，诊断或缺产物不符）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

# R16：宿主链（C++ 前端）深度阀。此前宿主链无阀，且括号分支「先试函数调用、
# 失败再回溯」导致每层解析两次（2^N）：50 层即挂起，1200 层栈溢出 0xC00000FD。
# 500 层（语义上限内）必须正常产出可执行文件；1200 层必须快速报 C017、不产产物。
rm -f "$WORK/宿主深度500.exe" "$WORK/宿主深度500.log"
run_logged "$WORK/宿主深度500.log" timeout $TMO ./引导.exe "$WORK/合法深嵌套500.心" "$WORK/宿主深度500.exe"
rc=$?
if [ "$rc" -eq 0 ] && [ -s "$WORK/宿主深度500.exe" ]; then
    echo "OK: 宿主链 500 层嵌套（正常产出可执行文件）"
    PASS=$((PASS + 1))
else
    echo "FAIL: 宿主链 500 层嵌套（退出码 $rc，未产出可执行文件）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

rm -f "$WORK/宿主超深.exe" "$WORK/宿主超深.log"
run_logged "$WORK/宿主超深.log" timeout $TMO ./引导.exe "$WORK/超深嵌套.心" "$WORK/宿主超深.exe"
rc=$?
if [ "$rc" -ge 124 ]; then
    echo "FAIL: 宿主链 1200 层嵌套（超时或崩溃退出，退出码 $rc）"
    FAIL=$((FAIL + 1))
elif [ "$rc" -ne 0 ] && [ ! -f "$WORK/宿主超深.exe" ] && echo "$got" | grep -q -F '错误[C017]' && echo "$got" | grep -q -F '嵌套过深'; then
    echo "OK: 宿主链 1200 层嵌套（报 C017，不产产物，未栈溢出）"
    PASS=$((PASS + 1))
else
    echo "FAIL: 宿主链 1200 层嵌套（退出码 $rc，诊断或缺产物不符）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

# 交叉目标闭环（阶段5G 续）：
#   ① aarch64 Linux 静态 ELF：链入交叉运行时后不得有未定义符号，可执行文件头为 AArch64；
#   ② wasm32-wasip1：产出 WASI 命令模块，_start 可被 Node WASI 实例化并打印「你好」。
# 本机无 qemu，aarch64 只做静态校验；wasm 由 Node 实际运行（无 node 时跳过该断言）。
case "$(uname -s)" in
    Linux) LLVM_BIN=/mnt/d/src/riyue/rylang/llvm/llvm-build-linux/bin ;;
    *)     LLVM_BIN=/d/src/riyue/rylang/llvm/llvm-build/bin
           # 本地化 LLVM 是 MinGW 构建，需 mingw64/bin 提供 libstdc++ 等运行库
           PATH="$LLVM_BIN:/mingw64/bin:$PATH"; export PATH ;;
esac

printf '%s\n' '函数 主程序 { ("2.5")转浮点 = 值; (值)打印; ("你好")打印; }' > "$WORK/交叉宿主.心"

rm -f "$WORK/交叉aarch64"
run_logged "$WORK/交叉aarch64.log" timeout $TMO ./日月.exe --目标=aarch64-unknown-linux-gnu "$WORK/交叉宿主.心" "$WORK/交叉aarch64"
rc=$?
if [ "$rc" -eq 0 ] && [ -f "$WORK/交叉aarch64" ] \
   && "$LLVM_BIN/llvm-readelf" -h "$WORK/交叉aarch64" 2>/dev/null | grep -q 'Machine:.*AArch64' \
   && [ -z "$("$LLVM_BIN/llvm-nm" -u "$WORK/交叉aarch64" 2>/dev/null)" ]; then
    echo "OK: aarch64 交叉可执行（ELF64 AArch64，含转浮点运行时，无未定义符号）"
    PASS=$((PASS + 1))
else
    echo "FAIL: aarch64 交叉可执行（退出码 $rc，未产出可链接产物）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

# Node 可能不在 MSYS 登录 shell 的 PATH 里：回退到本机常见安装位置
NODE=$(command -v node 2>/dev/null)
if [ -z "$NODE" ] && [ -x /d/ProgramData/nodejs/node.exe ]; then NODE=/d/ProgramData/nodejs/node.exe; fi
if [ -z "$NODE" ] && [ -x "/c/Program Files/nodejs/node.exe" ]; then NODE="/c/Program Files/nodejs/node.exe"; fi

rm -f "$WORK/交叉wasi.wasm"
run_logged "$WORK/交叉wasi.log" timeout $TMO ./日月.exe --目标=wasm32-wasip1 "$WORK/交叉宿主.心" "$WORK/交叉wasi.wasm"
rc=$?
if [ "$rc" -ne 0 ] || [ ! -s "$WORK/交叉wasi.wasm" ]; then
    echo "FAIL: wasm32-wasip1 产物（退出码 $rc，未产出 .wasm）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
elif [ -z "$NODE" ]; then
    echo "OK: wasm32-wasip1 产物（已产出；无 node，跳过运行验证）"
    PASS=$((PASS + 1))
else
    printf '%s\n' \
        'const fs=require("node:fs"); const {WASI}=require("node:wasi");' \
        'const w=new WASI({version:"preview1",args:[],env:{},preopens:{".":process.cwd()}});' \
        'process.removeAllListeners("warning");' \
        'const m=new WebAssembly.Module(fs.readFileSync(process.argv[2]));' \
        'w.start(new WebAssembly.Instance(m,w.getImportObject()));' \
        > "$WORK/跑wasi.js"
    # 校验输出中的独立「你好」行；Node 的实验特性警告不参与断言
    run_logged "$WORK/跑wasi.log" timeout $TMO "$NODE" "$WORK/跑wasi.js" "$WORK/交叉wasi.wasm" 2>/dev/null
    got=$(/usr/bin/cat "$WORK/跑wasi.log" 2>/dev/null | /usr/bin/tr -d '\r')
    if echo "$got" | /usr/bin/grep -q -x '你好' && echo "$got" | /usr/bin/grep -q -x '2.5'; then
        echo "OK: wasm32-wasip1 可运行（Node WASI 输出「你好」与转浮点结果）"
        PASS=$((PASS + 1))
    else
        echo "FAIL: wasm32-wasip1 运行输出不符（实际: $(echo "$got" | head -3 | tr '\n' ' ')）"
        FAIL=$((FAIL + 1))
    fi
fi

# R10 10D：WASI 命令模块链入交叉运行时，文件读写/存在/长度等已由
# wasi_snapshot_preview1 支持，必须在编译期产出可运行 .wasm；仅子集之外
# 的能力（如获取当前目录 / 目录遍历 / 网络 / 线程）才报 C008 且不产 .wasm。
printf 'WASI读\n' > "$WORK/wasi数据.txt"
printf '%s\n' "函数 主程序 { (\"$WORK/wasi数据.txt\")读取文件 = 内容; (内容)打印; }" > "$WORK/wasi文件.心"
rm -f "$WORK/wasi文件.wasm"
run_logged "$WORK/wasi文件.log" timeout $TMO ./日月.exe --目标=wasm32-wasip1 "$WORK/wasi文件.心" "$WORK/wasi文件.wasm"
rc=$?
if [ "$rc" -ne 0 ] || [ ! -s "$WORK/wasi文件.wasm" ]; then
    echo "FAIL: WASI 文件读取产物（退出码 $rc，未产出 .wasm）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | tail -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
elif [ -z "$NODE" ]; then
    echo "OK: WASI 文件读取产物（已产出；无 node，跳过运行验证）"
    PASS=$((PASS + 1))
else
    run_logged "$WORK/跑wasi文件.log" timeout $TMO "$NODE" "$WORK/跑wasi.js" "$WORK/wasi文件.wasm" 2>/dev/null
    got=$(/usr/bin/cat "$WORK/跑wasi文件.log" 2>/dev/null | /usr/bin/tr -d '\r')
    if echo "$got" | grep -q 'WASI读'; then
        echo "OK: WASI 文件读取可运行（Node WASI 输出「WASI读」）"
        PASS=$((PASS + 1))
    else
        echo "FAIL: WASI 文件读取运行输出不符（实际: $(echo "$got" | head -3 | tr '\n' ' ')）"
        FAIL=$((FAIL + 1))
    fi
fi

# 子集之外调用（获取当前目录）必须在编译期（链接阶段）报 C008 并非零退出，
# 不得产出 .wasm 留待运行时 trap。
printf '%s\n' '函数 主程序 { ()获取当前目录 = 目录; (目录)打印; }' > "$WORK/wasi未支持.心"
rm -f "$WORK/wasi未支持.wasm"
run_logged "$WORK/wasi未支持.log" timeout $TMO ./日月.exe --目标=wasm32-wasip1 "$WORK/wasi未支持.心" "$WORK/wasi未支持.wasm"
rc=$?
if [ "$rc" -ne 0 ] && [ ! -f "$WORK/wasi未支持.wasm" ] \
   && echo "$got" | grep -q -F '错误[C008]'; then
    echo "OK: WASI 子集外调用（获取当前目录 → C008，不产 .wasm）"
    PASS=$((PASS + 1))
else
    echo "FAIL: WASI 子集外调用（退出码 $rc，产物或诊断不符）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | tail -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

# R10 10C：不支持的交叉产物（aarch64-windows 可执行文件；当前仅支持其动态库）须报 C008，
# 并指向「提供目标 sysroot」的手动链接指引（语法规范.md §十四）。
printf '%s\n' '函数 主程序 { ("你好")打印; }' > "$WORK/交叉不支持.心"
rm -f "$WORK/交叉不支持"
run_logged "$WORK/交叉不支持.log" timeout $TMO ./日月.exe --目标=aarch64-w64-windows-gnu "$WORK/交叉不支持.心" "$WORK/交叉不支持"
rc=$?
if [ "$rc" -ne 0 ] && [ ! -f "$WORK/交叉不支持" ] \
   && echo "$got" | grep -q -F '错误[C008]' \
   && echo "$got" | grep -q 'sysroot'; then
    echo "OK: 不支持的交叉产物（C008 + sysroot 指引）"
    PASS=$((PASS + 1))
else
    echo "FAIL: 不支持的交叉产物（退出码 $rc，诊断未含 sysroot 指引）"
    echo "    实际输出: $(echo "$got" | sed 's/\r//' | tail -3 | tr '\n' ' ')"
    FAIL=$((FAIL + 1))
fi

# R10 双链收口：--LTO / --PGO / --BOLT 此前只有自举链解析，宿主链把未识别开关
# 当成输入文件（报「无法打开文件: --BOLT」）。现要求宿主链对三者都给 C014，
# 对未知开关明确报「未知参数」，且都不产出产物。
if [ -x ./引导.exe ]; then
    printf '%s\n' '函数 主程序 { ("x")打印; }' > "$WORK/宿主参数.心"
    COMPILER=./引导.exe check_case "宿主链 --BOLT" "$WORK/宿主参数.心" C014 宿主BOLT --BOLT
    COMPILER=./引导.exe check_case "宿主链 --BOLT=profile" "$WORK/宿主参数.心" C014 宿主BOLT配置 "--BOLT=阶段/.错误诊断/p.prof"
    COMPILER=./引导.exe check_case "宿主链 --LTO" "$WORK/宿主参数.心" C014 宿主LTO --LTO
    COMPILER=./引导.exe check_case "宿主链 --PGO生成" "$WORK/宿主参数.心" C014 宿主PGO "--PGO生成=阶段/.错误诊断/pgo"

    rm -f "$WORK/宿主未知.ll"
    run_logged "$WORK/宿主参数.log" timeout $TMO ./引导.exe --不存在的开关 "$WORK/宿主参数.心" "$WORK/宿主未知.ll"
    if [ ! -f "$WORK/宿主未知.ll" ] && echo "$got" | grep -q '未知参数: --不存在的开关'; then
        echo "OK: 宿主链未知参数（明确报错，不产物）"
        PASS=$((PASS + 1))
    else
        echo "FAIL: 宿主链未知参数（未报错或产生产物）"
        echo "    实际输出: $(echo "$got" | sed 's/\r//' | head -3 | tr '\n' ' ')"
        FAIL=$((FAIL + 1))
    fi
else
    echo "SKIP: 宿主链参数判例（引导.exe 不存在）"
fi

echo ""
echo "错误诊断: 通过 $PASS  失败 $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
echo "OK: 错误诊断（C001/C003/C004/C005/C008/C014/C018/C019/C020/C021 + 导入别名 + 深嵌套安全阀 均报码/不产半成品）"
