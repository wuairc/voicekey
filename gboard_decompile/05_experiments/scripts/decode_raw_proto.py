#!/usr/bin/env python3
"""Minimal protobuf wire-format decoder (protoc --decode_raw equivalent).

Usage:
    python3 decode_raw_proto.py <binary_file> [max_depth]

Prints field numbers, wire types and value interpretations. For fixed32/fixed64
it additionally shows IEEE-754 float/double readings, which is how GBoard's
HMM setting schemes store spatial / correction thresholds.

No external dependencies; pure stdlib.
"""
import struct
import sys


def read_varint(buf, pos):
    val = 0
    shift = 0
    while pos < len(buf):
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7
        if shift > 70:
            raise ValueError("varint too long")
    raise ValueError("truncated varint")


def printable(data):
    try:
        s = data.decode("utf-8")
    except UnicodeDecodeError:
        return None
    if all(c == "\n" or c == "\t" or ord(c) >= 0x20 for c in s):
        return s
    return None


def looks_like_nested(data):
    """Heuristic: try to parse as a message and require it to consume all bytes."""
    try:
        pos = 0
        count = 0
        while pos < len(data):
            _key, pos = read_varint(data, pos)
            wt = _key & 7
            field = _key >> 3
            if field == 0:
                return False
            if wt == 0:
                _, pos = read_varint(data, pos)
            elif wt == 1:
                pos += 8
            elif wt == 2:
                n, pos = read_varint(data, pos)
                pos += n
            elif wt == 5:
                pos += 4
            else:
                return False
            count += 1
            if count > 4096:
                return False
        return pos == len(data) and count > 0
    except (ValueError, IndexError):
        return False


def decode(buf, depth=0, max_depth=8, out=None):
    if out is None:
        out = []
    pos = 0
    indent = "  " * depth
    while pos < len(buf):
        key, pos = read_varint(buf, pos)
        field = key >> 3
        wt = key & 7
        if field == 0:
            out.append(f"{indent}# invalid field 0 at offset {pos}; stop")
            return out
        if wt == 0:
            val, pos = read_varint(buf, pos)
            signed = val - (1 << 64) if val >= (1 << 63) else val
            out.append(f"{indent}{field}: varint = {val} (sint {signed})")
        elif wt == 1:
            if pos + 8 > len(buf):
                out.append(f"{indent}{field}: fixed64 TRUNCATED")
                return out
            raw = buf[pos:pos + 8]
            pos += 8
            u = struct.unpack("<Q", raw)[0]
            d = struct.unpack("<d", raw)[0]
            out.append(f"{indent}{field}: fixed64 = {u} / double {d:.9g}")
        elif wt == 2:
            n, pos = read_varint(buf, pos)
            if pos + n > len(buf):
                out.append(f"{indent}{field}: bytes TRUNCATED ({n})")
                return out
            raw = buf[pos:pos + n]
            pos += n
            s = printable(raw)
            if s is not None and s.strip():
                shown = s.replace("\n", "\\n")[:180]
                out.append(f'{indent}{field}: string = "{shown}"')
            elif depth < max_depth and n > 0 and looks_like_nested(raw):
                out.append(f"{indent}{field}: message ({n} bytes) {{")
                decode(raw, depth + 1, max_depth, out)
                out.append(f"{indent}}}")
            else:
                hexstr = raw[:32].hex(" ")
                out.append(f"{indent}{field}: bytes({n}) = {hexstr}{' ...' if n > 32 else ''}")
        elif wt == 5:
            if pos + 4 > len(buf):
                out.append(f"{indent}{field}: fixed32 TRUNCATED")
                return out
            raw = buf[pos:pos + 4]
            pos += 4
            u = struct.unpack("<I", raw)[0]
            f = struct.unpack("<f", raw)[0]
            out.append(f"{indent}{field}: fixed32 = {u} / float {f:.9g}")
        else:
            out.append(f"{indent}# unsupported wire type {wt} at field {field}; stop")
            return out
    return out


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    path = sys.argv[1]
    max_depth = int(sys.argv[2]) if len(sys.argv) > 2 else 8
    with open(path, "rb") as fh:
        buf = fh.read()
    print(f"# file: {path} ({len(buf)} bytes)")
    for line in decode(buf, max_depth=max_depth):
        print(line)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
