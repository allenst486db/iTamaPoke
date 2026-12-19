#!/usr/bin/env python3
"""Builds Resources/mons/thumbs.bin for the whole dex (1-DEX_COUNT).

Same TPTH format and 40x40 nearest-neighbour shrink as upstream's
tools/make_thumbs.py (socquique/TamaPoke, MIT), which only covers gen 1.
Derived from the Idle frame 0 of the pNNN.bin sprites already in mons/;
a species with no sprite gets an empty entry (w=0), which the game treats
as "no thumbnail".

  python3 Scripts/make_thumbs.py     # after fetch_sprites.sh / pack_*_sprites.py
"""
import os
import re
import struct

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIR = os.path.join(ROOT, "Resources", "mons")
CELL = 40


def dex_count():
    src = open(os.path.join(ROOT, "upstream-expanded", "dex.h")).read()
    return int(re.search(r"^#define DEX_COUNT\s+(\d+)", src, re.M).group(1))


def idle_frame0(path):
    buf = open(path, "rb").read()
    if buf[:4] != b"TPK2":
        raise ValueError("not TPK2")
    nacts = buf[4]
    (palcount,) = struct.unpack_from("<H", buf, 5)
    pal = list(struct.unpack_from(f"<{palcount}H", buf, 7))
    p = 7 + palcount * 2
    for _ in range(nacts):
        aid, w, h, nf = buf[p], buf[p + 1], buf[p + 2], buf[p + 3]
        p += 4 + nf * 2
        if aid == 0:
            return w, h, pal, buf[p:p + w * h]
        p += w * h * nf
    raise ValueError("no Idle action")


def shrink(w, h, pal, data):
    scale = min(CELL / w, CELL / h, 1.0)
    nw, nh = max(1, round(w * scale)), max(1, round(h * scale))
    out, used, newpal = bytearray(), {}, []
    for y in range(nh):
        sy = min(h - 1, int(y / scale)) if scale < 1 else y
        for x in range(nw):
            sx = min(w - 1, int(x / scale)) if scale < 1 else x
            idx = data[sy * w + sx]
            if idx == 0xFF:
                out.append(0xFF)
                continue
            c = pal[idx]
            if c not in used:
                used[c] = len(newpal)
                newpal.append(c)
            out.append(used[c])
    return nw, nh, newpal, bytes(out)


def main():
    n = dex_count()
    blobs, missing = [], []
    for dex in range(1, n + 1):
        path = os.path.join(DIR, f"p{dex:03d}.bin")
        try:
            nw, nh, npal, ndata = shrink(*idle_frame0(path))
            if len(npal) > 255:
                raise ValueError("palette too big")
            blobs.append(struct.pack("<3B", nw, nh, len(npal)) + struct.pack(f"<{len(npal)}H", *npal) + ndata)
        except (OSError, ValueError):
            missing.append(dex)
            blobs.append(struct.pack("<3B", 0, 0, 0))
    head = 4 + 2 + 4 * n
    offsets, pos = [], head
    for b in blobs:
        offsets.append(pos)
        pos += len(b)
    with open(os.path.join(DIR, "thumbs.bin"), "wb") as f:
        f.write(b"TPTH")
        f.write(struct.pack("<H", n))
        f.write(struct.pack(f"<{n}I", *offsets))
        for b in blobs:
            f.write(b)
    print(f"thumbs.bin: {n} entries, {pos // 1024} KB, missing: {missing or 'none'}")


if __name__ == "__main__":
    main()
