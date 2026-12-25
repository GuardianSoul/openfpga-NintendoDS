ENTRY(_start)
SECTIONS
{
  .text 0x02000000 : { *(.text) }
  __itcm_lma = 0x02010000;
  .itcm 0x01FF8000 : AT(0x02010000) { *(.itcm) . = ALIGN(4); }
  __itcm_vma = ADDR(.itcm); __itcm_end = __itcm_vma + SIZEOF(.itcm);
  /DISCARD/ : { *(.ARM.attributes) *(.comment) }
}
