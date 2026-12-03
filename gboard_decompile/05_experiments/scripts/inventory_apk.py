#!/usr/bin/env python3
"""Generate a reproducible inventory of an APK (ZIP) member list.

Usage:
    python3 inventory_apk.py <apk-path> <output.tsv> [sha256-scope-regex]

The TSV contains: path, uncompressed size, compressed size, crc32, method,
sha256 (only for entries matching the optional regex, otherwise empty).
Keeping this script in the repo makes the inventory reproducible from the APK.
"""
import hashlib
import re
import sys
import zipfile


def main() -> None:
    apk_path, out_path = sys.argv[1], sys.argv[2]
    scope = re.compile(sys.argv[3]) if len(sys.argv) > 3 else None
    with zipfile.ZipFile(apk_path) as zf, open(out_path, "w", encoding="utf-8") as out:
        out.write("path\tuncompressed\tcompressed\tcrc32\tmethod\tsha256\n")
        for info in zf.infolist():
            digest = ""
            if scope and scope.search(info.filename):
                with zf.open(info) as fh:
                    digest = hashlib.file_digest(fh, "sha256").hexdigest()
            out.write(
                f"{info.filename}\t{info.file_size}\t{info.compress_size}\t"
                f"{info.CRC:08x}\t{info.compress_type}\t{digest}\n"
            )


if __name__ == "__main__":
    main()
