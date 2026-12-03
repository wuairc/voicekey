#!/usr/bin/env python3
"""Resolve jadx's obfuscated resource names back to their string values.

GBoard 18.5.9 ships with resource *names* stripped; jadx emits placeholders
like `_0_resource_name_obfuscated_res_0x7f140a4e`. The resource IDs are still
in res/values/strings.xml, so this script builds an id -> value table and
optionally resolves IDs found in a Java source file.

Usage:
    python3 resolve_resource_ids.py <strings.xml> <output.tsv> [java-file ...]
"""
import re
import sys
import xml.etree.ElementTree as ET


def main() -> None:
    strings_xml, out_path = sys.argv[1], sys.argv[2]
    root = ET.parse(strings_xml).getroot()
    mapping = {}
    for node in root.findall("string"):
        name = node.get("name", "")
        m = re.search(r"(0x[0-9a-fA-F]+)", name)
        if not m:
            continue
        value = "".join(node.itertext())
        mapping[m.group(1).lower()] = value
    with open(out_path, "w", encoding="utf-8") as out:
        out.write("id\tvalue\n")
        for key in sorted(mapping):
            out.write(f"{key}\t{mapping[key]}\n")
    for java_file in sys.argv[3:]:
        text = open(java_file, encoding="utf-8").read()
        ids = sorted(set(re.findall(r"0x7f[0-9a-fA-F]{6}", text)))
        print(f"--- {java_file} ---")
        for rid in ids:
            print(f"{rid}\t{mapping.get(rid.lower(), '(not a string resource)')}")


if __name__ == "__main__":
    main()
