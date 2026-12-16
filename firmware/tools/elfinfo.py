#!/usr/bin/env python3
"""Print the allocated sections, program headers and the largest symbols of an ELF.

  python -I tools/elfinfo.py zigfw/zig-out/bin/zero2
"""
import sys

from elftools.elf.elffile import ELFFile  # pip install pyelftools

e = ELFFile(open(sys.argv[1], "rb"))
print(f"entry {e['e_entry']:#010x}")
for s in e.iter_sections():
    if s["sh_flags"] & 2:  # SHF_ALLOC
        print(f"  {s.name:20s} addr={s['sh_addr']:#010x} size={s['sh_size']:#7x} type={s['sh_type']}")
for sg in e.iter_segments():
    print(f"  PH {sg['p_type']:10s} vaddr={sg['p_vaddr']:#010x} paddr={sg['p_paddr']:#010x} "
          f"filesz={sg['p_filesz']:#x} memsz={sg['p_memsz']:#x}")
symtab = e.get_section_by_name(".symtab")
if symtab:
    syms = sorted((s for s in symtab.iter_symbols() if s["st_size"]), key=lambda s: -s["st_size"])
    print("largest symbols:")
    for s in syms[:15]:
        print(f"  {s['st_value']:#010x} {s['st_size']:6d} {s.name}")
