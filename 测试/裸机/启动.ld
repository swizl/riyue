/* S5 启动代码探针的链接脚本：定义 .bss 起止符号（供编译器生成的 _start 清零），
   .text 固定在 0x100000 便于校验段布局。 */
ENTRY(_start)
SECTIONS
{
  . = 0x100000;
  .text : { *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  __bss_start = .;
  .bss : { *(COMMON) *(.bss*) }
  __bss_end = .;
  /DISCARD/ : { *(.eh_frame*) *(.comment) }
}
