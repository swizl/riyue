// K7 故障注入自测：验证 `读取整文件` 在**真实读错误**下返回 NULL，而不是把半截数据
// 当完整内容返回（正常路径由 示例/文件操作测试.心 等覆盖）。
//
// 为何在 C 层做：Windows 上 fopen 目录直接失败（进不到 fread），而“读到一半 IO 故障”
// 无法用 心 程序构造。故把运行时实现整份包含进本编译单元，直接对内部静态函数
// `从流读取整文件` 注入故障——关闭底层文件描述符后，fread 必然返回 0 且置 ferror，
// 正好命中 K7 的分支。
// 运行时辅助.c 依赖 _GNU_SOURCE（pthread_getattr_np 等）；它在被包含前必须已定义，
// 因为特性宏只在首个系统头之前生效。
#ifndef _WIN32
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#endif
#ifdef _WIN32
#include <io.h>
#else
#include <unistd.h>
#endif
#include <stdio.h>
#include <string.h>

#include "../源/运行时/运行时辅助.c"

static int 断言(int 条件, const char* 名称) {
    printf("%s: %s\n", 条件 ? "通过" : "失败", 名称);
    return 条件 ? 0 : 1;
}

int main(void) {
    int 失败 = 0;
    const char* 路径 = "_k7_自测.txt";
    FILE* 写句柄 = fopen(路径, "wb");
    if (!写句柄) { printf("失败: 无法创建自测文件\n"); return 2; }
    fputs("hello", 写句柄);
    fclose(写句柄);

    // 1) 正常路径：完整读出（对照组，确认自测环境本身可用）
    char* 正常 = 读取整文件(路径);
    失败 += 断言(正常 != NULL && strcmp(正常, "hello") == 0, "正常读取整文件");
    free(正常);

    // 2) 故障注入：底层句柄失效 → fread 返回 0 且 ferror 置位 → 必须返回 NULL
    FILE* 读句柄 = fopen(路径, "rb");
    if (!读句柄) { printf("失败: 无法打开自测文件\n"); return 2; }
#ifdef _WIN32
    _close(_fileno(读句柄));
#else
    close(fileno(读句柄));
#endif
    char* 故障 = 从流读取整文件(读句柄);
    失败 += 断言(故障 == NULL, "读错误时返回 NULL（不再返回半截数据）");
    free(故障);
    // 句柄已 _close，不能再 fclose（会重复关闭无关句柄）；进程随即退出，由 OS 回收。

    // 3) R6：读块 —— 正常路径返回实际字节数，句柄失效后必须返回 -1（而非 0）
    int 句柄 = 打开文件读写(路径);
    if (句柄 < 0) { printf("失败: 无法通过运行时打开自测文件\n"); return 2; }
    char 块[8] = {0};
    失败 += 断言(读块(句柄, 块, 5) == 5 && memcmp(块, "hello", 5) == 0,
                 "读块正常读到 5 字节");
#ifdef _WIN32
    _close(_fileno(二进制文件表[句柄]));
#else
    close(fileno(二进制文件表[句柄]));
#endif
    失败 += 断言(读块(句柄, 块, 5) == -1, "读块：句柄失效返回 -1");

    // 4) R6：从流复制到流 —— 正常复制内容完整；源句柄失效必须返回 -1
    FILE* 复制源 = fopen(路径, "rb");
    FILE* 复制目标 = fopen("_k7_复制.txt", "wb");
    if (!复制源 || !复制目标) { printf("失败: 无法创建复制自测文件\n"); return 2; }
    失败 += 断言(从流复制到流(复制源, 复制目标) == 0, "从流复制到流：正常路径成功");
    fclose(复制源);
    fclose(复制目标);

    复制源 = fopen(路径, "rb");
    复制目标 = fopen("_k7_复制.txt", "wb");
    if (!复制源 || !复制目标) { printf("失败: 无法创建复制故障文件\n"); return 2; }
#ifdef _WIN32
    _close(_fileno(复制源));
#else
    close(fileno(复制源));
#endif
    失败 += 断言(从流复制到流(复制源, 复制目标) == -1, "从流复制到流：读错误返回 -1");
    fclose(复制目标);   // 复制源已 _close，不再 fclose

    // 5) R6：从流读取到缓冲（HTTP 响应路径）—— 正常读到内容；源句柄失效返回 (size_t)-1
    FILE* 缓冲源 = fopen(路径, "rb");
    if (!缓冲源) { printf("失败: 无法打开缓冲自测文件\n"); return 2; }
    char 响应[16] = {0};
    失败 += 断言(从流读取到缓冲(缓冲源, 响应, sizeof(响应)) == 5 && strcmp(响应, "hello") == 0,
                 "从流读取到缓冲：正常路径读到完整内容");
    fclose(缓冲源);

    缓冲源 = fopen(路径, "rb");
    if (!缓冲源) { printf("失败: 无法打开缓冲故障文件\n"); return 2; }
#ifdef _WIN32
    _close(_fileno(缓冲源));
#else
    close(fileno(缓冲源));
#endif
    失败 += 断言(从流读取到缓冲(缓冲源, 响应, sizeof(响应)) == (size_t)-1,
                 "从流读取到缓冲：读错误返回 -1");

    remove("_k7_复制.txt");
    remove(路径);
    printf("%s\n", 失败 == 0 ? "=== 自测通过 ===" : "=== 自测失败 ===");
    fflush(stdout);
    return 失败;
}
