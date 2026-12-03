//@category GBoard
// Ghidra headless postScript (Java, no PyGhidra required).
// Exports correction-related string xrefs and proto field-name candidates.
//
// Usage:
//   analyzeHeadless <project_dir> gboard_1859 \
//     -process libintegrated_shared_object.so -noanalysis -readOnly \
//     -scriptPath <dir containing this file> \
//     -postScript GboardCorrectionXrefs.java
//
// Output: 01_inventory/ghidra_correction_xrefs.txt

import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Data;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionManager;
import ghidra.program.model.listing.Program;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.data.StringDataInstance;
import ghidra.program.model.listing.DataIterator;

import java.io.FileWriter;
import java.io.PrintWriter;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

public class GboardCorrectionXrefs extends GhidraScript {

    private static final String OUT =
        "/Users/ty/code/tool/voicekey/gboard_decompile/01_inventory/ghidra_correction_xrefs.txt";

    private static final String[] KEYWORDS = {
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
        "autocorrection_disabled_candidate_type_bitmask"
    };

    private static final String[] DESCRIPTOR_HINTS = {
        "i18n/input/engine/hmm/proto",
        "decoder_setting.proto",
        "touch_spatial_decoder",
        "pinyin_correction"
    };

    private static final long NEIGHBOURHOOD = 0x1000L;

    private static class Str {
        long off;
        String val;
        Address addr;
        Str(long off, String val, Address addr) {
            this.off = off; this.val = val; this.addr = addr;
        }
    }

    @Override
    public void run() throws Exception {
        Program prog = currentProgram;
        FunctionManager fm = prog.getFunctionManager();
        List<Str> strings = new ArrayList<>();
        DataIterator dit = prog.getListing().getDefinedData(true);
        while (dit.hasNext()) {
            Data d = dit.next();
            String typeName = d.getDataType().getName().toLowerCase();
            boolean isStringType = typeName.contains("string") || typeName.contains("char");
            if (!isStringType && !(d.getValue() instanceof String)) continue;
            String s = null;
            try {
                StringDataInstance sdi = StringDataInstance.getStringDataInstance(d);
                if (sdi != null) s = sdi.getStringValue();
            } catch (Exception e) {
                // fall back to raw value below
            }
            if (s == null && d.getValue() != null) s = d.getValue().toString();
            if (s == null || s.length() == 0) continue;
            strings.add(new Str(d.getAddress().getOffset(), s, d.getAddress()));
        }
        // DefinedDataIterator order is by address, but sort defensively.
        Collections.sort(strings, (a, b) -> Long.compare(a.off, b.off));

        PrintWriter out = new PrintWriter(new FileWriter(OUT));
        out.println("# program: " + prog.getName());
        out.println("# functions: " + fm.getFunctionCount());
        out.println("# defined_strings: " + strings.size());

        int matchCount = 0;
        for (Str s : strings) {
            List<String> hits = new ArrayList<>();
            for (String k : KEYWORDS) {
                if (s.val.contains(k)) hits.add(k);
            }
            if (hits.isEmpty()) continue;
            matchCount++;
            List<Reference> refs = new ArrayList<>();
            try {
                for (Reference r : getReferencesTo(s.addr)) refs.add(r);
            } catch (Exception e) {
                // keep going
            }
            out.println("MATCH\t0x" + Long.toHexString(s.off) + "\t" +
                        String.join(",", hits) + "\txrefs=" + refs.size() +
                        "\t" + s.val.replace("\n", "\\n").substring(0, Math.min(240, s.val.length())));
            int shown = 0;
            for (Reference r : refs) {
                if (shown++ >= 20) break;
                Address from = r.getFromAddress();
                Function f = fm.getFunctionContaining(from);
                out.println("  XREF\t" + from + "\t" +
                            (f == null ? "-" : f.getName()) + "\t" +
                            (f == null ? "-" : f.getEntryPoint().toString()));
            }
        }

        int hintCount = 0;
        for (Str h : strings) {
            boolean isHint = false;
            for (String k : DESCRIPTOR_HINTS) {
                if (h.val.contains(k)) { isHint = true; break; }
            }
            if (!isHint || hintCount >= 40) continue;
            hintCount++;
            Set<String> names = new HashSet<>();
            for (Str s : strings) {
                if (Math.abs(s.off - h.off) > NEIGHBOURHOOD) continue;
                String t = s.val.trim();
                if (t.length() < 3 || t.length() > 64) continue;
                boolean ok = true;
                for (int i = 0; i < t.length(); i++) {
                    char c = t.charAt(i);
                    if (!Character.isLetterOrDigit(c) && c != '_' && c != '.' &&
                        c != '/' && c != '-') { ok = false; break; }
                }
                if (ok) names.add(t);
            }
            List<String> sorted = new ArrayList<>(names);
            Collections.sort(sorted);
            out.println("DESCRIPTOR\t0x" + Long.toHexString(h.off) + "\t" +
                        h.val.replace("\n", "\\n").substring(0, Math.min(160, h.val.length())));
            for (String n : sorted) {
                if (sorted.size() > 200 && out.checkError()) break;
                out.println("  CAND\t" + n);
            }
        }
        out.println("# matches: " + matchCount + "  descriptor_hints: " + hintCount);
        out.close();
        println("WROTE " + OUT + " : " + matchCount + " matches, " +
                hintCount + " descriptor hints, " + fm.getFunctionCount() + " functions");
    }
}
