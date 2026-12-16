/* 8BitDo Zero 2 (YC3121) application image.
 * The 8BitDo bootloader (0x01000000..0x01018000) jumps to 0x01018000 in Thumb state:
 * the first bytes are code, not a vector table.
 * 0x01074000.. holds the stock firmware's settings / pairing pages: keep clear.
 * 0x0002ff00..0x00030000 is shared with the bootloader (mailbox at 0x2fff0). */
MEMORY
{
  FLASH (rx)  : ORIGIN = 0x01018000, LENGTH = 0x5C000
  RAM   (rwx) : ORIGIN = 0x00020000, LENGTH = 0xFF00
}

ENTRY(_entry)

SECTIONS
{
  .text :
  {
    KEEP(*(.entry))
    *(.text*)
    *(.rodata*)
    . = ALIGN(4);
  } > FLASH

  .data :
  {
    _data_start = .;
    *(.data*)
    . = ALIGN(4);
    _data_end = .;
  } > RAM AT > FLASH
  _data_load = LOADADDR(.data);

  .bss (NOLOAD) :
  {
    _bss_start = .;
    *(.bss*)
    *(COMMON)
    . = ALIGN(4);
    _bss_end = .;
  } > RAM

  _stack_top = 0x0002ff00;

  /DISCARD/ : { *(.ARM.exidx*) *(.ARM.extab*) }
}
