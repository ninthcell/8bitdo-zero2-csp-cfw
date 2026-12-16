#!/usr/bin/env python3
"""List ELF symbols whose name matches a substring (or all), sorted by address.

  python -I tools/elfsyms.py zigfw/zig-out/bin/zero2 [substring]
"""
import sys

from elftools.elf.elffile import ELFFile  # pip install pyelftools

e = ELFFile(open(sys.argv[1], "rb"))
pat = sys.argv[2] if len(sys.argv) > 2 else ""
for s in sorted(e.get_section_by_name(".symtab").iter_symbols(), key=lambda s: s["st_value"]):
    if s.name and pat in s.name:
        print(f"{s['st_value']:#010x} {s['st_size']:6d} {s['st_info']['type']:8s} {s.name}")
