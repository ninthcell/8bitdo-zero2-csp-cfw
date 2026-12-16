"""Facts about the official firmware 1.08 image, for the analysis tools (rwinit.py).

The application image (base 0x01018000) starts with a scatter-load table; its first entry
(at SCATTER: src, dst, size, fn) decompresses the initial RAM contents (.data) with the routine at
0x010183ca, in the format `decompress` reads.
"""

BASE = 0x01018000
SCATTER = 0x0102982C


def decompress(buf, pos, size):
    """Decompress `size` bytes from `buf[pos:]`; returns (data, position after the input)."""
    out = bytearray()
    while len(out) < size:
        tok = buf[pos]
        pos += 1
        lit = tok & 7
        if lit == 0:
            lit = buf[pos]
            pos += 1
        ln = tok >> 4
        if ln == 0:
            ln = buf[pos]
            pos += 1
        out += buf[pos:pos + lit - 1]
        pos += lit - 1
        if tok & 8:
            off = buf[pos]
            pos += 1
            ref = len(out) - off
            for i in range(ln + 2):
                out.append(out[ref + i])
        else:
            out += bytes(ln)
    if len(out) != size:
        raise ValueError("decompressor overshot the RW size")
    return bytes(out), pos
