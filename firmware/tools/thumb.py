"""Thumb disassembly helpers shared by the tools (capstone)."""
import struct

from capstone import CS_ARCH_ARM, CS_MODE_THUMB, Cs  # pip install capstone


class Image:
    def __init__(self, path, base):
        self.b = open(path, "rb").read()
        self.base = base
        self.md = Cs(CS_ARCH_ARM, CS_MODE_THUMB)

    def word(self, addr):
        return struct.unpack_from("<I", self.b, addr - self.base)[0]

    def lit(self, insn):
        """(literal address, value) for `ldr rX, [pc, #imm]`, else None."""
        if insn.mnemonic == "ldr" and "[pc" in insn.op_str:
            imm = int(insn.op_str.split("#")[-1].rstrip("]"), 0)
            la = ((insn.address + 4) & ~3) + imm
            if 0 <= la - self.base <= len(self.b) - 4:
                return la, self.word(la)
        return None

    def linear(self, start=None, end=None):
        """Disassemble [start, end), resyncing over undecodable halfwords."""
        start = self.base if start is None else start
        end = self.base + len(self.b) if end is None else end
        off = start - self.base
        while off < end - self.base:
            for insn in self.md.disasm(self.b[off:end - self.base], self.base + off):
                yield insn
                off = insn.address + insn.size - self.base
            if off < end - self.base:
                off += 2
