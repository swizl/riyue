// ============================================
// 阶段5G 交叉运行时最小子集（无 libc、无操作系统导入）
// 用途：aarch64-unknown-linux-gnu 静态可执行文件、aarch64-w64-windows-gnu 动态库，
//      以及 wasm32-wasip1 命令模块；在缺少目标 sysroot / 交叉 libc 的前提下，
//      仅靠 llc + ld.lld / wasm-ld 完成链接。
// 约束：只在链接期由 clang --target=<三元组> -ffreestanding -nostdlibinc 编译，
//      不进入宿主构建，也不参与 .o 预编译。
// 覆盖：自举链无条件发射的辅助函数（辅助子串/辅助拼接/辅助转字符串）所依赖的
//      malloc/memcpy/memmove/memset/strlen/sprintf/strdup/atoi、
//      字符位置换算（字符位置到字节位置/获取字符数/字符码/字符序列）、
//      胖字符串（字符串对象）系列、printf，以及入口所需的
//      设置参数 / _start（ELF / WASI）/ DllMainCRTStartup（PE）。
// 限制：堆为 1 MiB 静态区间（不向操作系统申请）；free 为空操作；
//      sprintf/printf 支持 %d/%ld/%lld/%s/%c/%g/%%，无宽度、精度与无符号修饰；
//      输出仅走到 stdout（WASI fd_write / aarch64 write 系统调用 / 其他平台丢弃）；
//      不含文件、输入、动态数组等运行时。
// ============================================

static unsigned char 交叉堆[1048576];
static unsigned long long 堆已用 = 0;

// 递增式分配：按 16 字节对齐从静态堆切分；耗尽返回 0
// 长度参数用 unsigned long long：IR 侧统一声明为 i64（wasm32 的 long 只有 32 位）
void* malloc(unsigned long long 字节数) {
    unsigned long long 对齐后 = (字节数 + 15ull) & ~15ull;
    void* 结果;
    if (堆已用 + 对齐后 > sizeof(交叉堆)) return 0;
    结果 = 交叉堆 + 堆已用;
    堆已用 += 对齐后;
    return 结果;
}

// 静态堆不支持回收
void free(void* 指针) { (void)指针; }

void* memcpy(void* 目标, const void* 源, unsigned long long 字节数) {
    unsigned char* 出 = (unsigned char*)目标;
    const unsigned char* 入 = (const unsigned char*)源;
    unsigned long long 序;
    for (序 = 0; 序 < 字节数; 序++) 出[序] = 入[序];
    return 目标;
}

void* memmove(void* 目标, const void* 源, unsigned long long 字节数) {
    unsigned char* 出 = (unsigned char*)目标;
    const unsigned char* 入 = (const unsigned char*)源;
    unsigned long long 序;
    if (出 < 入) { for (序 = 0; 序 < 字节数; 序++) 出[序] = 入[序]; }
    else { for (序 = 字节数; 序 > 0; 序--) 出[序 - 1] = 入[序 - 1]; }
    return 目标;
}

void* memset(void* 目标, int 值, unsigned long long 字节数) {
    unsigned char* 出 = (unsigned char*)目标;
    unsigned long long 序;
    for (序 = 0; 序 < 字节数; 序++) 出[序] = (unsigned char)值;
    return 目标;
}

unsigned long long strlen(const char* 文本) {
    unsigned long long 长 = 0;
    while (文本[长] != 0) 长++;
    return 长;
}

int strcmp(const char* 甲, const char* 乙) {
    while (*甲 != 0 && *甲 == *乙) { 甲++; 乙++; }
    return (int)(unsigned char)*甲 - (int)(unsigned char)*乙;
}

char* strdup(const char* 文本) {
    unsigned long long 长 = strlen(文本) + 1;
    char* 结果 = (char*)malloc(长);
    if (结果 == 0) return 0;
    memcpy(结果, 文本, 长);
    return 结果;
}

int atoi(const char* 文本) {
    int 符号 = 1, 值 = 0;
    if (*文本 == '-') { 符号 = -1; 文本++; }
    while (*文本 >= '0' && *文本 <= '9') { 值 = 值 * 10 + (*文本 - '0'); 文本++; }
    return 符号 * 值;
}

// 交叉目标无 libc，自带最小 atof：支持前导空白、正负号、小数与 e/E 指数。
double atof(const char* 文本) {
    double 值 = 0.0, 小数 = 0.1;
    int 符号 = 1, 指数 = 0, 指数符号 = 1;
    while (*文本 == ' ' || *文本 == '\t' || *文本 == '\n' || *文本 == '\r') 文本++;
    if (*文本 == '-') { 符号 = -1; 文本++; }
    else if (*文本 == '+') { 文本++; }
    while (*文本 >= '0' && *文本 <= '9') { 值 = 值 * 10.0 + (*文本 - '0'); 文本++; }
    if (*文本 == '.') {
        文本++;
        while (*文本 >= '0' && *文本 <= '9') { 值 += (*文本 - '0') * 小数; 小数 *= 0.1; 文本++; }
    }
    if (*文本 == 'e' || *文本 == 'E') {
        文本++;
        if (*文本 == '-') { 指数符号 = -1; 文本++; }
        else if (*文本 == '+') { 文本++; }
        while (*文本 >= '0' && *文本 <= '9') {
            // 指数饱和到 10000，避免超长指数溢出 int 或让缩放循环失控。
            如果 (指数 < 10000) {
                指数 = 指数 * 10 + (*文本 - '0');
                如果 (指数 > 10000) { 指数 = 10000; }
            }
            文本++;
        }
        while (指数 > 0) { 值 = 指数符号 > 0 ? 值 * 10.0 : 值 / 10.0; 指数--; }
    }
    return 符号 * 值;
}

// ── 目标原语：输出 / 文件 / 目录 / 时钟 / 随机数 ──
// 宿主链（运行时辅助.c）由 libc 提供这些能力；交叉目标没有 sysroot，
// 故 wasm32-wasip1 走 WASI preview1 导入，AArch64 Linux 走系统调用。
// PE 目标（aarch64-windows 动态库）没有可用的操作系统接口，统一返回失败。
#if defined(__wasm__)
typedef struct { const void* 缓冲; unsigned int 长度; } 交叉IO向量;
__attribute__((import_module("wasi_snapshot_preview1"), import_name("fd_write")))
int __wasi_fd_write(int 描述符, const 交叉IO向量* 向量, int 向量数, unsigned int* 写出);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("fd_read")))
int __wasi_fd_read(int 描述符, const 交叉IO向量* 向量, int 向量数, unsigned int* 读入);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("fd_close")))
int __wasi_fd_close(int 描述符);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("fd_seek")))
int __wasi_fd_seek(int 描述符, long long 偏移, int 起点, unsigned long long* 新位置);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("path_open")))
int __wasi_path_open(int 目录, int 跟随链接, const char* 路径, unsigned int 路径长,
                     int 打开标志, unsigned long long 基础权限, unsigned long long 继承权限,
                     int 描述符标志, int* 新句柄);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("path_create_directory")))
int __wasi_path_create_directory(int 目录, const char* 路径, unsigned int 路径长);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("path_remove_directory")))
int __wasi_path_remove_directory(int 目录, const char* 路径, unsigned int 路径长);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("path_unlink_file")))
int __wasi_path_unlink_file(int 目录, const char* 路径, unsigned int 路径长);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("path_rename")))
int __wasi_path_rename(int 旧目录, const char* 旧路径, unsigned int 旧长,
                       int 新目录, const char* 新路径, unsigned int 新长);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("path_filestat_get")))
int __wasi_path_filestat_get(int 目录, int 跟随链接, const char* 路径, unsigned int 路径长, void* 信息);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("clock_time_get")))
int __wasi_clock_time_get(int 时钟, unsigned long long 精度, unsigned long long* 纳秒);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("random_get")))
int __wasi_random_get(void* 缓冲, unsigned int 长度);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("args_sizes_get")))
int __wasi_args_sizes_get(unsigned int* 数量, unsigned int* 缓冲长);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("args_get")))
int __wasi_args_get(char** 指针表, char* 缓冲);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("environ_sizes_get")))
int __wasi_environ_sizes_get(unsigned int* 数量, unsigned int* 缓冲长);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("environ_get")))
int __wasi_environ_get(char** 指针表, char* 缓冲);
__attribute__((import_module("wasi_snapshot_preview1"), import_name("proc_exit")))
void __wasi_proc_exit(int 退出码);

typedef struct {
    unsigned long long 设备;
    unsigned long long 索引;
    unsigned char 类型;
    unsigned char 填充[7];
    unsigned long long 链接数;
    unsigned long long 文件字节数;
    unsigned long long 访问时间;
    unsigned long long 修改时间;
    unsigned long long 创建时间;
} 交叉WASI文件信息;

// WASI 根目录取第一个预打开目录（fd 3，运行器需预打开工作目录）
#define 交叉WASI根目录 3

// 读/写/定位/文件状态所需的权限位（wasi_snapshot_preview1 的 rights 集合）
#define 交叉WASI权限 ((1ull << 0) | (1ull << 1) | (1ull << 2) | (1ull << 3) | \
                      (1ull << 4) | (1ull << 5) | (1ull << 6) | (1ull << 21) | (1ull << 27))

static long 交叉写(int 描述符, const void* 缓冲, unsigned long 长度) {
    交叉IO向量 向量;
    unsigned int 写出 = 0;
    向量.缓冲 = 缓冲;
    向量.长度 = (unsigned int)长度;
    if (__wasi_fd_write(描述符, &向量, 1, &写出) != 0) return -1;
    return (long)写出;
}

static long 交叉读(int 描述符, void* 缓冲, unsigned long 长度) {
    交叉IO向量 向量;
    unsigned int 读入 = 0;
    向量.缓冲 = 缓冲;
    向量.长度 = (unsigned int)长度;
    if (__wasi_fd_read(描述符, &向量, 1, &读入) != 0) return -1;
    return (long)读入;
}

static int 交叉关闭(int 描述符) { return (__wasi_fd_close(描述符) == 0) ? 0 : -1; }

static int 交叉定位(int 描述符, long long 偏移) {
    unsigned long long 新位置 = 0;
    return (__wasi_fd_seek(描述符, 偏移, 0, &新位置) == 0) ? 0 : -1;
}

static int 交叉打开路径(const char* 路径, int 写, int 创建, int 截断) {
    int 新句柄 = -1;
    int 打开标志 = 0;
    (void)写;   // 读写方向由 rights 决定
    if (路径 == 0) return -1;
    if (创建) 打开标志 |= 1;    // __WASI_OFLAGS_CREAT
    if (截断) 打开标志 |= 8;    // __WASI_OFLAGS_TRUNC
    if (__wasi_path_open(交叉WASI根目录, 1, 路径, (unsigned int)strlen(路径), 打开标志,
                         交叉WASI权限, 交叉WASI权限, 0, &新句柄) != 0) return -1;
    return 新句柄;
}

static int 交叉路径状态(const char* 路径, unsigned long long* 文件字节数, int* 是目录) {
    交叉WASI文件信息 信息;
    if (路径 == 0) return -1;
    if (__wasi_path_filestat_get(交叉WASI根目录, 1, 路径, (unsigned int)strlen(路径), &信息) != 0) return -1;
    if (文件字节数) *文件字节数 = 信息.文件字节数;
    if (是目录) *是目录 = (信息.类型 == 3);   // __WASI_FILETYPE_DIRECTORY
    return 0;
}

static int 交叉建立目录(const char* 路径) {
    if (路径 == 0) return -1;
    return (__wasi_path_create_directory(交叉WASI根目录, 路径, (unsigned int)strlen(路径)) == 0) ? 0 : -1;
}

static int 交叉移除目录(const char* 路径) {
    if (路径 == 0) return -1;
    return (__wasi_path_remove_directory(交叉WASI根目录, 路径, (unsigned int)strlen(路径)) == 0) ? 0 : -1;
}

static int 交叉移除文件(const char* 路径) {
    if (路径 == 0) return -1;
    return (__wasi_path_unlink_file(交叉WASI根目录, 路径, (unsigned int)strlen(路径)) == 0) ? 0 : -1;
}

// WASI 的 path_rename 只接受同目录 / 相对预打开目录的路径
static int 交叉改名(const char* 旧路径, const char* 新路径) {
    if (旧路径 == 0 || 新路径 == 0) return -1;
    return (__wasi_path_rename(交叉WASI根目录, 旧路径, (unsigned int)strlen(旧路径),
                               交叉WASI根目录, 新路径, (unsigned int)strlen(新路径)) == 0) ? 0 : -1;
}

// 实时时钟（秒）：CLOCK_REALTIME = 0
static unsigned long long 交叉实时秒(void) {
    unsigned long long 纳秒 = 0;
    if (__wasi_clock_time_get(0, 1, &纳秒) != 0) return 0;
    return 纳秒 / 1000000000ull;
}

// 单调时钟（纳秒）：CLOCK_MONOTONIC = 1，用于计时差
static unsigned long long 交叉单调纳秒(void) {
    unsigned long long 纳秒 = 0;
    if (__wasi_clock_time_get(1, 1, &纳秒) != 0) return 0;
    return 纳秒;
}

static void 交叉随机字节(void* 缓冲, unsigned long 长度) {
    if (__wasi_random_get(缓冲, (unsigned int)长度) != 0) memset(缓冲, 0, 长度);
}

static void 交叉退出(int 状态码) {
    __wasi_proc_exit(状态码);
    __builtin_unreachable();
}

#elif defined(__aarch64__) && !defined(_WIN32)
// AArch64 Linux：svc #0，x8 = 系统调用号，x0..x4 = 参数，返回值在 x0。
static long 交叉系统调用(long 号, long 甲, long 乙, long 丙, long 丁, long 戊) {
    register long x8 __asm__("x8") = 号;
    register long x0 __asm__("x0") = 甲;
    register long x1 __asm__("x1") = 乙;
    register long x2 __asm__("x2") = 丙;
    register long x3 __asm__("x3") = 丁;
    register long x4 __asm__("x4") = 戊;
    __asm__ volatile("svc #0" : "+r"(x0)
                     : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4) : "memory");
    return x0;
}

#define 交叉AT当前目录 (-100)
#define 交叉AT删除目录 0x200

// Linux struct stat（AArch64）布局：st_size 在偏移 48，st_mode 在偏移 16。
typedef struct {
    unsigned long long 设备;
    unsigned long long 索引;
    unsigned int 模式;
    unsigned int 链接数;
    unsigned int 用户;
    unsigned int 组;
    unsigned long long 设备号;
    unsigned long long 填充1;
    unsigned long long 文件字节数;
    unsigned int 块大小;
    int 填充2;
    unsigned long long 块数;
    unsigned long long 访问秒;
    unsigned long long 访问纳秒;
    unsigned long long 修改秒;
    unsigned long long 修改纳秒;
    unsigned long long 状态秒;
    unsigned long long 状态纳秒;
    unsigned int 保留1;
    unsigned int 保留2;
} 交叉Linux文件信息;

static long 交叉写(int 描述符, const void* 缓冲, unsigned long 长度) {
    return 交叉系统调用(64, 描述符, (long)缓冲, (long)长度, 0, 0);
}

static long 交叉读(int 描述符, void* 缓冲, unsigned long 长度) {
    return 交叉系统调用(63, 描述符, (long)缓冲, (long)长度, 0, 0);
}

static int 交叉关闭(int 描述符) {
    return (交叉系统调用(57, 描述符, 0, 0, 0, 0) < 0) ? -1 : 0;
}

static int 交叉定位(int 描述符, long long 偏移) {
    return (交叉系统调用(62, 描述符, (long)偏移, 0, 0, 0) < 0) ? -1 : 0;
}

static int 交叉打开路径(const char* 路径, int 写, int 创建, int 截断) {
    long 标志 = 写 ? 2 : 0;   // O_RDWR / O_RDONLY
    long 结果;
    if (路径 == 0) return -1;
    if (创建) 标志 |= 0100;   // O_CREAT
    if (截断) 标志 |= 01000;  // O_TRUNC
    结果 = 交叉系统调用(56, 交叉AT当前目录, (long)路径, 标志, 0644, 0);
    return (int)结果;
}

static int 交叉路径状态(const char* 路径, unsigned long long* 文件字节数, int* 是目录) {
    交叉Linux文件信息 信息;
    long 结果;
    if (路径 == 0) return -1;
    结果 = 交叉系统调用(79, 交叉AT当前目录, (long)路径, (long)&信息, 0, 0);
    if (结果 < 0) return -1;
    if (文件字节数) *文件字节数 = 信息.文件字节数;
    if (是目录) *是目录 = ((信息.模式 & 0170000) == 0040000);
    return 0;
}

static int 交叉建立目录(const char* 路径) {
    if (路径 == 0) return -1;
    return (交叉系统调用(34, 交叉AT当前目录, (long)路径, 0755, 0, 0) < 0) ? -1 : 0;
}

static int 交叉移除目录(const char* 路径) {
    if (路径 == 0) return -1;
    return (交叉系统调用(35, 交叉AT当前目录, (long)路径, 交叉AT删除目录, 0, 0) < 0) ? -1 : 0;
}

static int 交叉移除文件(const char* 路径) {
    if (路径 == 0) return -1;
    return (交叉系统调用(35, 交叉AT当前目录, (long)路径, 0, 0, 0) < 0) ? -1 : 0;
}

static int 交叉改名(const char* 旧路径, const char* 新路径) {
    if (旧路径 == 0 || 新路径 == 0) return -1;
    return (交叉系统调用(38, 交叉AT当前目录, (long)旧路径, 交叉AT当前目录, (long)新路径, 0) < 0) ? -1 : 0;
}

static unsigned long long 交叉实时秒(void) {
    long 时间[2] = {0, 0};   // struct timespec { tv_sec, tv_nsec }
    if (交叉系统调用(113, 0, (long)时间, 0, 0, 0) < 0) return 0;   // clock_gettime(CLOCK_REALTIME)
    return (unsigned long long)时间[0];
}

static unsigned long long 交叉单调纳秒(void) {
    long 时间[2] = {0, 0};
    if (交叉系统调用(113, 1, (long)时间, 0, 0, 0) < 0) return 0;   // CLOCK_MONOTONIC
    return (unsigned long long)时间[0] * 1000000000ull + (unsigned long long)时间[1];
}

static void 交叉随机字节(void* 缓冲, unsigned long 长度) {
    if (交叉系统调用(278, (long)缓冲, (long)长度, 0, 0, 0) < 0) memset(缓冲, 0, 长度);
}

static void 交叉退出(int 状态码) {
    交叉系统调用(94, 状态码, 0, 0, 0, 0);   // exit_group
    __builtin_unreachable();
}

#else
// aarch64-w64-windows-gnu 动态库：没有可用的系统接口，一律返回失败
static long 交叉写(int 描述符, const void* 缓冲, unsigned long 长度) {
    (void)描述符; (void)缓冲; (void)长度; return -1;
}
static long 交叉读(int 描述符, void* 缓冲, unsigned long 长度) {
    (void)描述符; (void)缓冲; (void)长度; return -1;
}
static int 交叉关闭(int 描述符) { (void)描述符; return -1; }
static int 交叉定位(int 描述符, long long 偏移) { (void)描述符; (void)偏移; return -1; }
static int 交叉打开路径(const char* 路径, int 写, int 创建, int 截断) {
    (void)路径; (void)写; (void)创建; (void)截断; return -1;
}
static int 交叉路径状态(const char* 路径, unsigned long long* 文件字节数, int* 是目录) {
    (void)路径; (void)大小; (void)是目录; return -1;
}
static int 交叉建立目录(const char* 路径) { (void)路径; return -1; }
static int 交叉移除目录(const char* 路径) { (void)路径; return -1; }
static int 交叉移除文件(const char* 路径) { (void)路径; return -1; }
static int 交叉改名(const char* 旧路径, const char* 新路径) { (void)旧路径; (void)新路径; return -1; }
static unsigned long long 交叉实时秒(void) { return 0; }
static unsigned long long 交叉单调纳秒(void) { return 0; }
static void 交叉随机字节(void* 缓冲, unsigned long 长度) { memset(缓冲, 0, 长度); }
static void 交叉退出(int 状态码) { (void)状态码; __builtin_unreachable(); }
#endif

static char* 交叉写无符号(char* 出, char* 起, unsigned long 上限, unsigned long long 值) {
    char 临时[24];
    int 位数 = 0;
    do { 临时[位数++] = (char)('0' + (值 % 10)); 值 /= 10; } while (值 != 0);
    while (位数 > 0) {
        char 本字符 = 临时[--位数];
        if ((unsigned long)(出 - 起) < 上限) *出++ = 本字符;
    }
    return 出;
}

// %g 的最简实现：整数部分 + 最多 6 位小数，去掉尾零（不处理指数记法）
static char* 交叉写浮点(char* 出, char* 起, unsigned long 上限, double 值) {
    if (值 != 值) {
        if ((unsigned long)(出 - 起) < 上限) *出++ = 'n';
        if ((unsigned long)(出 - 起) < 上限) *出++ = 'a';
        if ((unsigned long)(出 - 起) < 上限) *出++ = 'n';
        return 出;
    }
    if (值 < 0) { if ((unsigned long)(出 - 起) < 上限) *出++ = '-'; 值 = -值; }
    unsigned long long 整数部分 = (unsigned long long)值;
    出 = 交叉写无符号(出, 起, 上限, 整数部分);
    double 小数 = 值 - (double)整数部分;
    char 临时[6];
    int 位数 = 0;
    int 序;
    for (序 = 0; 序 < 6; 序++) {
        小数 *= 10.0;
        int 数字 = (int)小数;
        if (数字 > 9) 数字 = 9;
        临时[位数++] = (char)('0' + 数字);
        小数 -= 数字;
    }
    while (位数 > 0 && 临时[位数 - 1] == '0') 位数--;
    if (位数 > 0) {
        if ((unsigned long)(出 - 起) < 上限) *出++ = '.';
        for (序 = 0; 序 < 位数; 序++) {
            if ((unsigned long)(出 - 起) < 上限) *出++ = 临时[序];
        }
    }
    return 出;
}

// 极简格式化：%d / %ld / %lld / %s / %c / %g / %%，其余按原样输出（%x 等暂不支持）
static int 交叉格式化(char* 缓冲, unsigned long 上限, const char* 格式, __builtin_va_list 参数) {
    char* 出 = 缓冲;
    char* 起 = 缓冲;
    while (*格式 != 0) {
        if (*格式 != '%') {
            if ((unsigned long)(出 - 起) < 上限) *出++ = *格式;
            格式++;
            continue;
        }
        格式++;
        int 长 = 0;
        if (*格式 == 'l') { 格式++; 长 = 1; if (*格式 == 'l') { 格式++; 长 = 2; } }
        if (*格式 == 'd') {
            long long 值;
            if (长 == 0) 值 = (long long)__builtin_va_arg(参数, int);
            else if (长 == 1) 值 = (long long)__builtin_va_arg(参数, long);
            else 值 = __builtin_va_arg(参数, long long);
            if (值 < 0) {
                if ((unsigned long)(出 - 起) < 上限) *出++ = '-';
                出 = 交叉写无符号(出, 起, 上限, (unsigned long long)(-值));
            } else {
                出 = 交叉写无符号(出, 起, 上限, (unsigned long long)值);
            }
            格式++;
        } else if (*格式 == 's') {
            const char* 串 = __builtin_va_arg(参数, const char*);
            if (串 == 0) 串 = "";
            while (*串 != 0) {
                if ((unsigned long)(出 - 起) < 上限) *出++ = *串;
                串++;
            }
            格式++;
        } else if (*格式 == 'c') {
            if ((unsigned long)(出 - 起) < 上限) *出++ = (char)__builtin_va_arg(参数, int);
            格式++;
        } else if (*格式 == 'g') {
            出 = 交叉写浮点(出, 起, 上限, __builtin_va_arg(参数, double));
            格式++;
        } else if (*格式 == '%') {
            if ((unsigned long)(出 - 起) < 上限) *出++ = '%';
            格式++;
        } else if (*格式 == 0) {
            break;
        } else {
            if ((unsigned long)(出 - 起) < 上限) *出++ = '%';
            if (长 > 0) { if ((unsigned long)(出 - 起) < 上限) *出++ = 'l'; }
            if (长 > 1) { if ((unsigned long)(出 - 起) < 上限) *出++ = 'l'; }
            if ((unsigned long)(出 - 起) < 上限) *出++ = *格式;
            格式++;
        }
    }
    if ((unsigned long)(出 - 起) < 上限) *出 = 0;
    else if (上限 > 0) *(起 + 上限 - 1) = 0;
    return (int)(出 - 起);
}

int sprintf(char* 缓冲, const char* 格式, ...) {
    __builtin_va_list 参数;
    __builtin_va_start(参数, 格式);
    int 长度 = 交叉格式化(缓冲, 0x7FFFFFFFul, 格式, 参数);
    __builtin_va_end(参数);
    return 长度;
}

// 打印入口：格式化到栈缓冲后一次写出（超长截断，不越界）
int printf(const char* 格式, ...) {
    char 缓冲[4096];
    __builtin_va_list 参数;
    __builtin_va_start(参数, 格式);
    int 长度 = 交叉格式化(缓冲, sizeof(缓冲) - 1, 格式, 参数);
    __builtin_va_end(参数);
    if (长度 > 0) 交叉写(1, 缓冲, (unsigned long)长度);
    return 长度;
}

// ── UTF-8 字符操作（与宿主运行时同名同语义，仅保留无缓存的线性扫描路径） ──
static int 字符字节宽(unsigned char 首字节) {
    if (首字节 < 0x80) return 1;
    if ((首字节 & 0xE0) == 0xC0) return 2;
    if ((首字节 & 0xF0) == 0xE0) return 3;
    if ((首字节 & 0xF8) == 0xF0) return 4;
    return 1;
}

int 获取字符数(const char* 文本) {
    int 字符数 = 0, 字节 = 0;
    if (文本 == 0) return 0;
    while (文本[字节] != 0) { 字节 += 字符字节宽((unsigned char)文本[字节]); 字符数++; }
    return 字符数;
}

// 字符下标（按码点）→ 字节下标：跳过 UTF-8 续字节（与宿主运行时同名同语义）
int 字符位置到字节位置(const char* 文本, int 字符位置) {
    int 字节 = 0, 字符序 = 0;
    if (文本 == 0) return 0;
    if (字符位置 < 0) 字符位置 = 0;
    while (字符序 < 字符位置 && 文本[字节] != 0) {
        字节 += 字符字节宽((unsigned char)文本[字节]);
        字符序++;
    }
    return 字节;
}

int 字符码(const char* 文本, int 位置) {
    if (文本 == 0) return -1;
    int 字节 = 字符位置到字节位置(文本, 位置 < 0 ? 0 : 位置);
    unsigned char 甲 = (unsigned char)文本[字节];
    if (甲 == 0) return -1;
    if (甲 < 0x80) return 甲;
    if ((甲 & 0xE0) == 0xC0) return ((甲 & 0x1F) << 6) | (文本[字节 + 1] & 0x3F);
    if ((甲 & 0xF0) == 0xE0) return ((甲 & 0x0F) << 12) | ((文本[字节 + 1] & 0x3F) << 6) | (文本[字节 + 2] & 0x3F);
    if ((甲 & 0xF8) == 0xF0) return ((甲 & 0x07) << 18) | ((文本[字节 + 1] & 0x3F) << 12) | ((文本[字节 + 2] & 0x3F) << 6) | (文本[字节 + 3] & 0x3F);
    return 甲;
}

// 从码点创建 UTF-8 字符串（静态缓冲，与宿主运行时一致：多次调用会互相覆盖）
const char* 字符序列(int 码点) {
    static char 缓冲区[5];
    if (码点 < 0x80) {
        缓冲区[0] = (char)码点; 缓冲区[1] = 0;
    } else if (码点 < 0x800) {
        缓冲区[0] = (char)(0xC0 | (码点 >> 6));
        缓冲区[1] = (char)(0x80 | (码点 & 0x3F));
        缓冲区[2] = 0;
    } else if (码点 < 0x10000) {
        缓冲区[0] = (char)(0xE0 | (码点 >> 12));
        缓冲区[1] = (char)(0x80 | ((码点 >> 6) & 0x3F));
        缓冲区[2] = (char)(0x80 | (码点 & 0x3F));
        缓冲区[3] = 0;
    } else {
        缓冲区[0] = (char)(0xF0 | (码点 >> 18));
        缓冲区[1] = (char)(0x80 | ((码点 >> 12) & 0x3F));
        缓冲区[2] = (char)(0x80 | ((码点 >> 6) & 0x3F));
        缓冲区[3] = (char)(0x80 | (码点 & 0x3F));
        缓冲区[4] = 0;
    }
    return 缓冲区;
}

// ── 字符串胖指针（与宿主运行时同布局：数据 + 字符数） ──
typedef struct {
    const char* 数据;
    int 长度;
} 字符串对象;

字符串对象* 胖字符串包装(const char* 数据) {
    const char* 源 = (数据 != 0) ? 数据 : "";
    unsigned long long 字节数 = strlen(源);
    char* 拷贝 = (char*)malloc(字节数 + 1);
    if (拷贝 == 0) return 0;
    memcpy(拷贝, 源, 字节数 + 1);
    字符串对象* 结果 = (字符串对象*)malloc(sizeof(字符串对象));
    if (结果 == 0) return 0;
    结果->数据 = 拷贝;
    结果->长度 = 获取字符数(拷贝);
    return 结果;
}

const char* 胖字符串数据(字符串对象* 对象) {
    return (对象 != 0 && 对象->数据 != 0) ? 对象->数据 : "";
}

int 胖字符串长度(字符串对象* 对象) { return (对象 != 0) ? 对象->长度 : 0; }

int 胖字符串字符数(字符串对象* 对象) { return 胖字符串长度(对象); }

int 胖字符串比较(字符串对象* 甲, 字符串对象* 乙) {
    return strcmp(胖字符串数据(甲), 胖字符串数据(乙));
}

int 胖字符串字符码(字符串对象* 对象, int 索引) {
    return 字符码(胖字符串数据(对象), 索引);
}

字符串对象* 胖字符串拼接(字符串对象* 甲, 字符串对象* 乙) {
    const char* 左 = 胖字符串数据(甲);
    const char* 右 = 胖字符串数据(乙);
    unsigned long long 左长 = strlen(左), 右长 = strlen(右);
    char* 缓冲 = (char*)malloc(左长 + 右长 + 1);
    if (缓冲 == 0) return 0;
    memcpy(缓冲, 左, 左长);
    memcpy(缓冲 + 左长, 右, 右长);
    缓冲[左长 + 右长] = 0;
    字符串对象* 结果 = (字符串对象*)malloc(sizeof(字符串对象));
    if (结果 == 0) return 0;
    结果->数据 = 缓冲;
    结果->长度 = 获取字符数(缓冲);
    return 结果;
}

字符串对象* 胖字符串子串(字符串对象* 对象, int 起, int 长) {
    const char* 源 = 胖字符串数据(对象);
    int 字节起 = 字符位置到字节位置(源, 起);
    int 字节止 = 字符位置到字节位置(源, 起 + 长);
    int 字节长 = 字节止 - 字节起;
    char* 缓冲;
    字符串对象* 结果;
    if (字节长 < 0) 字节长 = 0;
    缓冲 = (char*)malloc((unsigned long)字节长 + 1);
    if (缓冲 == 0) return 0;
    memcpy(缓冲, 源 + 字节起, (unsigned long)字节长);
    缓冲[字节长] = 0;
    结果 = (字符串对象*)malloc(sizeof(字符串对象));
    if (结果 == 0) return 0;
    结果->数据 = 缓冲;
    结果->长度 = 获取字符数(缓冲);
    return 结果;
}

// 越界按空串处理（交叉子集不引入中止运行时，保证内存安全）
字符串对象* 胖字符串取字符(字符串对象* 对象, int 索引) {
    int 字符数 = 胖字符串长度(对象);
    if (索引 < 0 || 索引 >= 字符数) return 胖字符串子串(对象, 0, 0);
    return 胖字符串子串(对象, 索引, 1);
}

int 胖字符串字符码检查(字符串对象* 对象, int 索引) {
    int 字符数 = 胖字符串长度(对象);
    if (索引 < 0 || 索引 >= 字符数) return -1;
    return 胖字符串字符码(对象, 索引);
}

int 胖字符串转整数(字符串对象* 对象) { return atoi(胖字符串数据(对象)); }

double 胖字符串转浮点(字符串对象* 对象) { return atof(胖字符串数据(对象)); }

// ── 文件接口：与宿主运行时（运行时辅助.c）同名同签名，返回 -1 表示失败 ──
// 句柄层把 0..15 的槽位映射到目标 fd，避免把裸 fd（0/1/2 是标准流）直接暴露给语言层。
#define 交叉句柄上限 16
static int 交叉句柄表[交叉句柄上限];
static int 交叉句柄已初始化 = 0;

static void 交叉句柄初始化(void) {
    int 序;
    if (交叉句柄已初始化) return;
    交叉句柄已初始化 = 1;
    for (序 = 0; 序 < 交叉句柄上限; 序++) 交叉句柄表[序] = -1;
}

static int 交叉取目标句柄(int 句柄) {
    if (!交叉句柄已初始化) return -1;
    if (句柄 < 0 || 句柄 >= 交叉句柄上限) return -1;
    return 交叉句柄表[句柄];
}

static int 交叉登记目标句柄(int 目标) {
    int 序;
    交叉句柄初始化();
    if (目标 < 0) return -1;
    for (序 = 0; 序 < 交叉句柄上限; 序++) {
        if (交叉句柄表[序] < 0) { 交叉句柄表[序] = 目标; return 序; }
    }
    交叉关闭(目标);
    return -1;
}

int 文件存在(const char* 路径) {
    unsigned long long 文件字节数 = 0;
    int 是目录 = 0;
    return (交叉路径状态(路径, &文件字节数, &是目录) == 0) ? 1 : 0;
}

int 获取文件大小(const char* 路径) {
    unsigned long long 文件字节数 = 0;
    int 是目录 = 0;
    if (交叉路径状态(路径, &文件字节数, &是目录) != 0) return -1;
    if (是目录) return -1;
    return (int)文件字节数;
}

int 文件长度(const char* 路径) { return 获取文件大小(路径); }

int 打开文件读写(const char* 路径) {
    return 交叉登记目标句柄(交叉打开路径(路径, 1, 1, 0));
}

int 读块(int 句柄, void* 缓冲, int 长度) {
    int 目标 = 交叉取目标句柄(句柄);
    long 读入;
    if (目标 < 0 || 长度 < 0 || (缓冲 == 0 && 长度 > 0)) return -1;
    if (长度 == 0) return 0;
    读入 = 交叉读(目标, 缓冲, (unsigned long)长度);
    return (读入 < 0) ? -1 : (int)读入;
}

int 写块(int 句柄, const void* 缓冲, int 长度) {
    int 目标 = 交叉取目标句柄(句柄);
    long 写出;
    if (目标 < 0 || 长度 < 0 || (缓冲 == 0 && 长度 > 0)) return -1;
    if (长度 == 0) return 0;
    写出 = 交叉写(目标, 缓冲, (unsigned long)长度);
    return (写出 < 0) ? -1 : (int)写出;
}

int 定位(int 句柄, int 位置) {
    int 目标 = 交叉取目标句柄(句柄);
    if (目标 < 0 || 位置 < 0) return -1;
    return 交叉定位(目标, 位置);
}

int 关闭文件(int 句柄) {
    int 目标 = 交叉取目标句柄(句柄);
    if (目标 < 0) return -1;
    交叉句柄表[句柄] = -1;
    return 交叉关闭(目标);
}

int 创建目录(const char* 路径) { return 交叉建立目录(路径); }

int 目录存在(const char* 路径) {
    unsigned long long 文件字节数 = 0;
    int 是目录 = 0;
    if (交叉路径状态(路径, &文件字节数, &是目录) != 0) return 0;
    return 是目录;
}

int 删除文件(const char* 路径) { return 交叉移除文件(路径); }

// 与宿主一致按目录删除；交叉子集只做空目录删除（不递归，避免误删）
int 删除目录(const char* 路径) { return 交叉移除目录(路径); }

int 重命名文件(const char* 旧路径, const char* 新路径) { return 交叉改名(旧路径, 新路径); }

int 复制文件(const char* 源路径, const char* 目标路径) {
    int 入, 出;
    char 缓冲[4096];
    long 读入 = 0;
    if (源路径 == 0 || 目标路径 == 0) return -1;
    入 = 交叉打开路径(源路径, 0, 0, 0);
    if (入 < 0) return -1;
    出 = 交叉打开路径(目标路径, 1, 1, 1);
    if (出 < 0) { 交叉关闭(入); return -1; }
    while ((读入 = 交叉读(入, 缓冲, sizeof(缓冲))) > 0) {
        long 已写 = 0;
        while (已写 < 读入) {
            long 写出 = 交叉写(出, 缓冲 + 已写, (unsigned long)(读入 - 已写));
            if (写出 <= 0) { 交叉关闭(入); 交叉关闭(出); return -1; }
            已写 += 写出;
        }
    }
    交叉关闭(入);
    交叉关闭(出);
    return (读入 < 0) ? -1 : 0;
}

int 写入文件(const char* 路径, const char* 内容) {
    int 目标;
    unsigned long 长, 已写 = 0;
    if (路径 == 0) return -1;
    if (内容 == 0) 内容 = "";
    长 = (unsigned long)strlen(内容);
    目标 = 交叉打开路径(路径, 1, 1, 1);
    if (目标 < 0) return -1;
    while (已写 < 长) {
        long 写出 = 交叉写(目标, 内容 + 已写, 长 - 已写);
        if (写出 <= 0) { 交叉关闭(目标); return -1; }
        已写 += (unsigned long)写出;
    }
    交叉关闭(目标);
    return 0;
}

// 整文件读取：静态缓冲按需扩容；跳过 UTF-8 BOM；失败返回 0
static char* 交叉文件缓存 = 0;
static unsigned long 交叉文件缓存容量 = 0;

char* 读取文件(const char* 路径) {
    int 目标;
    unsigned long 容量;
    unsigned long 已读 = 0;
    unsigned long long 文件字节数 = 0;
    int 是目录 = 0;
    if (路径 == 0) return 0;
    目标 = 交叉打开路径(路径, 0, 0, 0);
    if (目标 < 0) return 0;
    if (交叉路径状态(路径, &文件字节数, &是目录) != 0 || 是目录) { 交叉关闭(目标); return 0; }
    容量 = (unsigned long)文件字节数 + 1;
    if (容量 < 256) 容量 = 256;
    if (容量 > 交叉文件缓存容量) {
        交叉文件缓存 = (char*)malloc(容量);
        if (交叉文件缓存 == 0) { 交叉文件缓存容量 = 0; 交叉关闭(目标); return 0; }
        交叉文件缓存容量 = 容量;
    }
    for (;;) {
        long 读入;
        if (已读 + 1 >= 交叉文件缓存容量) {
            unsigned long 新容量 = 交叉文件缓存容量 * 2;
            char* 新缓存 = (char*)malloc(新容量);
            if (新缓存 == 0) { 交叉关闭(目标); return 0; }
            memcpy(新缓存, 交叉文件缓存, 已读);
            交叉文件缓存 = 新缓存;   // 静态堆不回收旧块
            交叉文件缓存容量 = 新容量;
        }
        读入 = 交叉读(目标, 交叉文件缓存 + 已读, 交叉文件缓存容量 - 已读 - 1);
        if (读入 < 0) { 交叉关闭(目标); return 0; }
        if (读入 == 0) break;
        已读 += (unsigned long)读入;
    }
    交叉关闭(目标);
    交叉文件缓存[已读] = 0;
    if (已读 >= 3 && (unsigned char)交叉文件缓存[0] == 0xEF &&
        (unsigned char)交叉文件缓存[1] == 0xBB && (unsigned char)交叉文件缓存[2] == 0xBF) {
        unsigned long 序;
        for (序 = 3; 序 <= 已读; 序++) 交叉文件缓存[序 - 3] = 交叉文件缓存[序];
    }
    return 交叉文件缓存;
}

// ── 时间（UTC；交叉目标没有时区数据库） ──
static char 交叉日期缓冲[32];
static char 交叉时间缓冲[16];

static void 交叉写四位(char* 出, unsigned long long 值) {
    出[0] = (char)('0' + (值 / 1000) % 10);
    出[1] = (char)('0' + (值 / 100) % 10);
    出[2] = (char)('0' + (值 / 10) % 10);
    出[3] = (char)('0' + 值 % 10);
}

static void 交叉写两位(char* 出, unsigned long long 值) {
    出[0] = (char)('0' + (值 / 10) % 10);
    出[1] = (char)('0' + 值 % 10);
}

// 以 1970-01-01 为原点把秒拆成 UTC 年月日时分秒（Howard Hinnant 的 civil_from_days）
static void 交叉拆分时间(unsigned long long 总秒, int* 年, int* 月, int* 日, int* 时, int* 分, int* 秒) {
    long long 天 = (long long)(总秒 / 86400ull);
    unsigned long long 余 = 总秒 % 86400ull;
    long long 偏移 = 天 + 719468;
    long long 纪元 = (偏移 >= 0 ? 偏移 : 偏移 - 146096) / 146097;
    unsigned long long 纪年内 = (unsigned long long)(偏移 - 纪元 * 146097);
    unsigned long long 年序 = (纪年内 - 纪年内 / 1460 + 纪年内 / 36524 - 纪年内 / 146096) / 365;
    long long 结果年 = (long long)年序 + 纪元 * 400;
    unsigned long long 年内日 = 纪年内 - (365 * 年序 + 年序 / 4 - 年序 / 100);
    unsigned long long 月序 = (5 * 年内日 + 2) / 153;
    日[0] = (int)(年内日 - (153 * 月序 + 2) / 5 + 1);
    月[0] = (int)(月序 + (月序 < 10 ? 3 : -9));
    结果年 += (月[0] <= 2);
    年[0] = (int)结果年;
    时[0] = (int)(余 / 3600);
    分[0] = (int)((余 % 3600) / 60);
    秒[0] = (int)(余 % 60);
}

int 获取时间戳(void) { return (int)交叉实时秒(); }

char* 获取日期(void) {
    int 年, 月, 日, 时, 分, 秒;
    交叉拆分时间(交叉实时秒(), &年, &月, &日, &时, &分, &秒);
    交叉写四位(交叉日期缓冲, (unsigned long long)年);
    交叉日期缓冲[4] = '-';
    交叉写两位(交叉日期缓冲 + 5, (unsigned long long)月);
    交叉日期缓冲[7] = '-';
    交叉写两位(交叉日期缓冲 + 8, (unsigned long long)日);
    交叉日期缓冲[10] = 0;
    return 交叉日期缓冲;
}

char* 获取时间(void) {
    int 年, 月, 日, 时, 分, 秒;
    交叉拆分时间(交叉实时秒(), &年, &月, &日, &时, &分, &秒);
    交叉写两位(交叉时间缓冲, (unsigned long long)时);
    交叉时间缓冲[2] = ':';
    交叉写两位(交叉时间缓冲 + 3, (unsigned long long)分);
    交叉时间缓冲[5] = ':';
    交叉写两位(交叉时间缓冲 + 6, (unsigned long long)秒);
    交叉时间缓冲[8] = 0;
    return 交叉时间缓冲;
}

char* 获取日期时间(void) {
    获取日期();
    获取时间();
    {
        int 序;
        for (序 = 0; 序 <= 8; 序++) 交叉日期缓冲[11 + 序] = 交叉时间缓冲[序];
        交叉日期缓冲[10] = ' ';
    }
    return 交叉日期缓冲;
}

// ── 随机数（xorshift32，首用时用目标随机源播种） ──
static unsigned int 交叉随机状态 = 0;

static unsigned int 交叉下一个随机(void) {
    if (交叉随机状态 == 0) {
        unsigned int 种子 = 0;
        交叉随机字节(&种子, sizeof(种子));
        if (种子 == 0) 种子 = (unsigned int)交叉实时秒() ^ 0x9E3779B9u;
        if (种子 == 0) 种子 = 0x9E3779B9u;
        交叉随机状态 = 种子;
    }
    交叉随机状态 ^= 交叉随机状态 << 13;
    交叉随机状态 ^= 交叉随机状态 >> 17;
    交叉随机状态 ^= 交叉随机状态 << 5;
    return 交叉随机状态;
}

int 随机数(int 最小, int 最大) {
    unsigned int 范围;
    if (最大 <= 最小) return 最小;
    范围 = (unsigned int)(最大 - 最小 + 1);
    return 最小 + (int)(交叉下一个随机() % 范围);
}

double 随机浮点(void) { return (double)(交叉下一个随机() >> 8) / 16777216.0; }

// 宿主链把语言的 `随机数` 直接发射为 libc 的 rand()/srand()，交叉目标由此补齐
int rand(void) { return (int)(交叉下一个随机() & 0x7FFFFFFFu); }

void srand(unsigned int 种子) { 交叉随机状态 = 种子 ? 种子 : 0x9E3779B9u; }

// ── 计时 ──
static unsigned long long 交叉计时起点 = 0;

void 开始计时(void) { 交叉计时起点 = 交叉单调纳秒(); }

double 结束计时(void) {
    unsigned long long 现在 = 交叉单调纳秒();
    if (交叉计时起点 == 0 || 现在 < 交叉计时起点) return 0.0;
    return (double)(现在 - 交叉计时起点) / 1000000000.0;
}

void 退出进程(int 状态码) { 交叉退出(状态码); }

// ── 环境变量 / 命令行参数（均为 NUL 分隔的连续缓冲） ──
static char* 交叉环境缓冲 = 0;
static unsigned long 交叉环境缓冲长 = 0;
static int 交叉环境数量 = 0;
static int 交叉环境已加载 = 0;

static char* 交叉参数缓冲 = 0;
static unsigned long 交叉参数缓冲长 = 0;
static int 交叉参数数量 = 0;
static int 交叉参数已加载 = 0;

static char* 交叉环境覆盖名[16];
static char* 交叉环境覆盖值[16];

// 整块读入（环境 / 参数文件），失败返回 -1
static int 交叉整块读取(const char* 路径, char** 出缓冲, unsigned long* 出长) {
    int 目标;
    unsigned long 容量 = 65536, 已读 = 0;
    char* 缓冲;
    if (路径 == 0 || 出缓冲 == 0 || 出长 == 0) return -1;
    目标 = 交叉打开路径(路径, 0, 0, 0);
    if (目标 < 0) return -1;
    缓冲 = (char*)malloc(容量);
    if (缓冲 == 0) { 交叉关闭(目标); return -1; }
    for (;;) {
        long 读入;
        if (已读 + 1 >= 容量) { 交叉关闭(目标); return -1; }
        读入 = 交叉读(目标, 缓冲 + 已读, 容量 - 已读 - 1);
        if (读入 < 0) { 交叉关闭(目标); return -1; }
        if (读入 == 0) break;
        已读 += (unsigned long)读入;
    }
    交叉关闭(目标);
    缓冲[已读] = 0;
    出缓冲[0] = 缓冲;
    出长[0] = 已读;
    return 0;
}

static char* 交叉缓冲第几项(char* 缓冲, unsigned long 长, int 索引) {
    unsigned long 位置 = 0;
    int 序 = 0;
    if (缓冲 == 0 || 索引 < 0) return 0;
    while (位置 < 长) {
        if (序 == 索引) return 缓冲 + 位置;
        位置 += strlen(缓冲 + 位置) + 1;
        序++;
    }
    return 0;
}

#if defined(__wasm__)
static void 交叉加载环境(void) {
    unsigned int 数量 = 0, 缓冲长 = 0;
    if (交叉环境已加载) return;
    交叉环境已加载 = 1;
    if (__wasi_environ_sizes_get(&数量, &缓冲长) != 0 || 数量 == 0) return;
    交叉环境缓冲 = (char*)malloc((unsigned long)缓冲长 + 1);
    if (交叉环境缓冲 == 0) return;
    {
        char** 指针表 = (char**)malloc(((unsigned long)数量 + 1) * sizeof(char*));
        if (指针表 == 0) return;
        if (__wasi_environ_get(指针表, 交叉环境缓冲) != 0) return;
    }
    交叉环境缓冲[缓冲长] = 0;
    交叉环境缓冲长 = 缓冲长;
    交叉环境数量 = (int)数量;
}

static void 交叉加载参数(void) {
    unsigned int 数量 = 0, 缓冲长 = 0;
    if (交叉参数已加载) return;
    交叉参数已加载 = 1;
    if (__wasi_args_sizes_get(&数量, &缓冲长) != 0 || 数量 == 0) return;
    交叉参数缓冲 = (char*)malloc((unsigned long)缓冲长 + 1);
    if (交叉参数缓冲 == 0) return;
    {
        char** 指针表 = (char**)malloc(((unsigned long)数量 + 1) * sizeof(char*));
        if (指针表 == 0) return;
        if (__wasi_args_get(指针表, 交叉参数缓冲) != 0) return;
    }
    交叉参数缓冲[缓冲长] = 0;
    交叉参数缓冲长 = 缓冲长;
    交叉参数数量 = (int)数量;
}
#elif defined(__aarch64__) && !defined(_WIN32)
static void 交叉加载环境(void) {
    if (交叉环境已加载) return;
    交叉环境已加载 = 1;
    if (交叉整块读取("/proc/self/environ", &交叉环境缓冲, &交叉环境缓冲长) != 0) return;
    while (交叉环境缓冲长 > 0 && 交叉环境缓冲[交叉环境缓冲长 - 1] == 0) 交叉环境缓冲长--;
    {
        unsigned long 位置 = 0;
        while (位置 < 交叉环境缓冲长) {
            位置 += strlen(交叉环境缓冲 + 位置) + 1;
            交叉环境数量++;
        }
    }
}

static void 交叉加载参数(void) {
    if (交叉参数已加载) return;
    交叉参数已加载 = 1;
    if (交叉整块读取("/proc/self/cmdline", &交叉参数缓冲, &交叉参数缓冲长) != 0) return;
    while (交叉参数缓冲长 > 0 && 交叉参数缓冲[交叉参数缓冲长 - 1] == 0) 交叉参数缓冲长--;
    {
        unsigned long 位置 = 0;
        while (位置 < 交叉参数缓冲长) {
            位置 += strlen(交叉参数缓冲 + 位置) + 1;
            交叉参数数量++;
        }
    }
}
#else
static void 交叉加载环境(void) { 交叉环境已加载 = 1; }
static void 交叉加载参数(void) { 交叉参数已加载 = 1; }
#endif

char* 获取环境变量(const char* 名) {
    int 序;
    unsigned long 名长;
    if (名 == 0) return 0;
    for (序 = 0; 序 < 16; 序++) {
        if (交叉环境覆盖名[序] != 0 && strcmp(交叉环境覆盖名[序], 名) == 0) return 交叉环境覆盖值[序];
    }
    交叉加载环境();
    名长 = (unsigned long)strlen(名);
    for (序 = 0; 序 < 交叉环境数量; 序++) {
        char* 项 = 交叉缓冲第几项(交叉环境缓冲, 交叉环境缓冲长, 序);
        unsigned long 位;
        if (项 == 0) continue;
        for (位 = 0; 位 < 名长; 位++) {
            if (项[位] != 名[位]) break;
        }
        if (位 == 名长 && 项[名长] == '=') return 项 + 名长 + 1;
    }
    return 0;
}

// 进程内覆盖表：目标平台没有可用的 setenv，只影响本进程后续的读取
int 设置环境变量(const char* 名, const char* 值) {
    int 序, 空位 = -1;
    if (名 == 0 || 值 == 0) return -1;
    for (序 = 0; 序 < 16; 序++) {
        if (交叉环境覆盖名[序] == 0) { if (空位 < 0) 空位 = 序; continue; }
        if (strcmp(交叉环境覆盖名[序], 名) == 0) {
            char* 副本 = strdup(值);
            if (副本 == 0) return -1;
            交叉环境覆盖值[序] = 副本;
            return 0;
        }
    }
    if (空位 < 0) return -1;
    交叉环境覆盖名[空位] = strdup(名);
    交叉环境覆盖值[空位] = strdup(值);
    if (交叉环境覆盖名[空位] == 0 || 交叉环境覆盖值[空位] == 0) return -1;
    return 0;
}

int 获取参数数量(void) {
    交叉加载参数();
    return 交叉参数数量;
}

char* 获取参数(int 索引) {
    char* 项;
    交叉加载参数();
    项 = 交叉缓冲第几项(交叉参数缓冲, 交叉参数缓冲长, 索引);
    return (项 == 0) ? (char*)"" : 项;
}

// 交叉入口以 0/0 调用；参数由平台（WASI args / /proc/self/cmdline）惰性读取
void 设置参数(int 参数数, char** 参数表) { (void)参数数; (void)参数表; }

// PE 动态库入口：ld.lld -m arm64pe --dll 要求该符号
int DllMainCRTStartup(void* 模块, int 原因, void* 保留) {
    (void)模块; (void)原因; (void)保留; return 1;
}

int main(int, char**);

// 入口：WASI 命令模块 / aarch64 Linux 静态可执行。
// （PE 目标不提供 _start：动态库无入口，入口为上方 DllMainCRTStartup；且动态库产物
//   可能不含 main，保留 _start 会引入未定义符号 main 而使链接失败。）
#if defined(__wasm__)
__attribute__((noreturn)) void _start(void) {
    int 退出码 = main(0, 0);
    __wasi_proc_exit(退出码);
    __builtin_unreachable();
}
#elif !defined(_WIN32)
__attribute__((noreturn)) void _start(void) {
    int 退出码 = main(0, 0);
    register long x8 __asm__("x8") = 93;
    register long x0 __asm__("x0") = 退出码;
    __asm__ volatile("svc #0" :: "r"(x8), "r"(x0) : "memory");
    __builtin_unreachable();
}
#endif
