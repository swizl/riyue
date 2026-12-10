/* S1 裸机探针的最小链接脚本：固定 .text 起始地址，便于校验段布局。
   .eh_frame / .comment 在裸机产物中无意义，丢弃以免其占位到 .text 之前。 */
ENTRY(_start)
SECTIONS
{
  . = 0x100000;
  .text : { *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(COMMON) *(.bss*) }
  /DISCARD/ : { *(.eh_frame*) *(.comment) }
}
