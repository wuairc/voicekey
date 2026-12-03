# Ghidra headless postScript: export correction-related string xrefs and
# nearby proto field-name candidates from libintegrated_shared_object.so.
#
# NOTE: NOT EXECUTED in this project. Ghidra 12.2 was not started with
# PyGhidra, so .py postScripts are rejected ("Python is not available").
# Use GboardCorrectionXrefs.java (plain Java, no PyGhidra needed) instead.
# This file is kept only for environments where PyGhidra is enabled.
#
# Usage (after the initial import/analysis has been saved):
#   analyzeHeadless <project_dir> gboard_1859 \
#     -process libintegrated_shared_object.so -noanalysis \
#     -scriptPath <dir containing this file> \
#     -postScript ghidra_export_correction_xrefs.py
#
# Output: 01_inventory/ghidra_correction_xrefs.json (absolute path below).
# Jython 2.7 compatible; no third-party modules.

from ghidra.program.util import DefinedDataIterator
from ghidra.program.model.listing import Function
import json

OUT = "/Users/ty/code/tool/voicekey/gboard_decompile/01_inventory/ghidra_correction_xrefs.json"

KEYWORDS = [
    "dominate_threshold_for_advantage_over_other_candidates",
    "min_lm_score_improvement",
    "nearby_substitution_num_v2",
    "TouchSpatialDecoderSetting",
    "PinyinCorrectionModel",
    "PerformKeyCorrection",
    "GetNearestKeyIndexAndScores",
    "touch_spatial_decoder.cc",
    "pinyin_correction_model.cc",
    "decoder_setting",
    "session/enable_auto_correction",
    "literal_candidate_score",
    "spatial_kernel_param",
    "language_kernel_param",
    "autocorrection_disabled_candidate_type_bitmask",
]

# Strings whose neighbourhood is likely to contain serialized proto descriptors.
DESCRIPTOR_HINTS = [
    "i18n/input/engine/hmm/proto",
    "decoder_setting.proto",
    "touch_spatial_decoder",
    "pinyin_correction",
]

NEIGHBOURHOOD = 0x1000


def addr_int(a):
    return long(a.getOffset()) if hasattr(a, "getOffset") else long(str(a), 16)


def main():
    prog = currentProgram
    fm = prog.getFunctionManager()
    all_strings = []
    for d in DefinedDataIterator.definedStrings(prog):
        try:
            v = d.getValue()
        except Exception:
            continue
        if v is None:
            continue
        try:
            s = str(v)
        except Exception:
            continue
        if not s:
            continue
        try:
            a = addr_int(d.getAddress())
        except Exception:
            continue
        all_strings.append((a, s, d))

    result = {
        "program": str(prog.getName()),
        "function_count": int(fm.getFunctionCount()),
        "defined_strings": len(all_strings),
        "matches": [],
        "descriptor_neighbourhoods": [],
    }

    for a, s, d in all_strings:
        hit = [k for k in KEYWORDS if k in s]
        if not hit:
            continue
        refs = []
        try:
            it = d.getReferenceIteratorTo() if hasattr(d, "getReferenceIteratorTo") else None
        except Exception:
            it = None
        try:
            from ghidra.program.model.symbol import ReferenceManager  # noqa
            rlist = list(getReferencesTo(d.getAddress()))
        except Exception:
            rlist = []
        for r in rlist[:20]:
            fa = r.getFromAddress()
            fn = fm.getFunctionContaining(fa)
            refs.append({
                "from": str(fa),
                "function": str(fn.getName()) if fn else None,
                "function_entry": str(fn.getEntryPoint()) if fn else None,
                "type": str(r.getReferenceType()),
            })
        result["matches"].append({
            "address": hex(a),
            "keywords": hit,
            "string": s[:300],
            "xref_count": len(rlist),
            "xrefs": refs,
        })

    # Collect short snake_case strings near proto descriptor hints: these are
    # usually the field names embedded in a serialized FileDescriptorProto.
    hints = [(a, s) for a, s, _ in all_strings
             if any(h in s for h in DESCRIPTOR_HINTS)]
    for ha, hs in hints[:40]:
        names = []
        for a, s, _ in all_strings:
            if abs(a - ha) > NEIGHBOURHOOD:
                continue
            t = s.strip()
            if 3 <= len(t) <= 64 and all((c.isalnum() or c in "_./-") for c in t):
                names.append(t)
        result["descriptor_neighbourhoods"].append({
            "hint": hs[:160],
            "address": hex(ha),
            "candidates": sorted(set(names))[:200],
        })

    with open(OUT, "w") as fh:
        json.dump(result, fh, indent=1, ensure_ascii=False)
    println("WROTE %s : %d matches, %d descriptor hints, %d functions"
            % (OUT, len(result["matches"]),
               len(result["descriptor_neighbourhoods"]),
               result["function_count"]))


main()
