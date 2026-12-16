/* IPC logger appended to the stock 1.08 image (tools/instrument.py). No .data/.bss allowed:
 * the stock C runtime does not know about this code. */
MEMORY
{
  FLASH (rx) : ORIGIN = 0x01029E00, LENGTH = 0x2000
}
ENTRY(_iplog_table)
SECTIONS
{
  .text :
  {
    KEEP(*(.entry))
    *(.text*)
    *(.rodata*)
    . = ALIGN(4);
  } > FLASH
  /DISCARD/ : { *(.data*) *(.bss*) *(COMMON) *(.ARM.exidx*) *(.ARM.extab*) }
}
