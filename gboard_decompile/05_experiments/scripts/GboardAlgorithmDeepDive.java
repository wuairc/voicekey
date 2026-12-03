//@category GBoard
// Ghidra 12.2 headless postScript (native Java, no PyGhidra).
// Deep dive into the Chinese HMM decoding core:
//   * multi-hop reverse xrefs from key strings (string -> data ptr table -> function)
//   * raw 8-byte pointer scan to recover RTTI/typeinfo & JNINativeMethod tables
//   * dynamic decompilation of discovered implementation functions
//
// Usage:
//   analyzeHeadless <project_dir> gboard_1859 \
//     -process libintegrated_shared_object.so -noanalysis -readOnly \
//     -scriptPath 05_experiments/scripts \
//     -postScript GboardAlgorithmDeepDive.java
//
// Outputs (all under 01_inventory/):
//   ghidra_algo_xrefs.txt      - memory blocks, string xref chains, ptr-scan hits
//   ghidra_algo_decompile.c    - decompilation of discovered functions
//
// NOTE: stripped binary. Function names are Ghidra-generated; variable names
//       and template semantics are NOT recoverable. All findings are [观察] only.

import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSetView;
import ghidra.program.model.data.StringDataInstance;
import ghidra.program.model.listing.Data;
import ghidra.program.model.listing.DataIterator;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionManager;
import ghidra.program.model.listing.Program;
import ghidra.program.model.mem.Memory;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.symbol.ReferenceIterator;

import java.io.FileWriter;
import java.io.PrintWriter;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

public class GboardAlgorithmDeepDive extends GhidraScript {

    private static final String BASE =
        "/Users/ty/code/tool/voicekey/gboard_decompile/01_inventory/";
    private static final String OUT_XREFS = BASE + "ghidra_algo_xrefs.txt";
    private static final String OUT_DECOMP = BASE + "ghidra_algo_decompile.c";

    // __FILE__ strings of translation units we care about. Functions that
    // reference these are (with high probability) implementations in that TU.
    private static final String[] TU_FILES = {
        "touch_spatial_decoder.cc",
        "pinyin_correction_model.cc",
        "auto_corrector.cc",
        "latin_correction_model.cc",
        "korean_correction_model.cc",
        "bfs_token_decoder.cc",
        "bfs_dictionary_state_decoder.cc",
        "token_decoder.cc",
        "input_decoder.cc",
        "state_decoder.cc",
        "hmm_engine.cc",
        "hmm_engine_factory.cc",
        "lattice_best_path_to_end_recorder.cc",
        "lattice_best_path_from_start_recorder.cc",
        "ngram_viterbi_decoder_delegate.cc",
        "lstm_viterbi_decoder_delegate.cc",
        "bulk_input_lattice_builder.cc",
        "prediction_candidate_list.cc",
        "setting_manager.cc",
        "hmm_decoder.cc",
        "least_initial_filter.cc",
        "confident_state_decoder.cc"
    };

    // Class / proto / RTTI / JNI / feature string anchors.
    private static final String[] ANCHORS = {
        "N10i18n_input6engine3hmm21PinyinCorrectionModelE",
        "GetBestPathUnigramScore",
        "ScoredEdgeComparator",
        "LatticeBestPathToEndRecorder",
        "TokenDecoderBase",
        "TouchSpatialDecoder",
        "TouchSpatialDecoderSetting",
        "BFSTokenDecoder",
        "PerformKeyCorrection",
        "GetNearestKeyIndexAndScores",
        "nativeAddInputEdge",
        "nativeAppend",
        "nativeBulkInputTouchData",
        "nativeBulkInputWithTargetWords",
        "OnEdge",
        "Failed to find the best path in Viterbi",
        "Lattice is cyclic",
        "decoder_state_key_correction_score_if_best",
        "decoder_state_key_correction_score_if_raw",
        "dominate_threshold_for_advantage_over_other_candidates",
        "literal_candidate_score",
        "nearby_substitution_num_v2",
        "spatial_kernel_param",
        "language_kernel_param",
        "PinyinCorrectionModel",
        "edit_distance_v2",
        "A valid maximum_edit_distance must be provided",
        "ScoredInput"
    };

    // Specific data-pointer slots / addresses already located in the first pass
    // (see ghidra_correction_xrefs.txt). Two-hop reverse lookup targets.
    private static final long[] TWO_HOP_ADDRS = {
        0x012429b4L, 0x012429f4L,           // touch_spatial_decoder.cc ptr slots
        0x0131d800L,                         // AndroidDecoderWrapper::PerformKeyCorrection
        0x021ee8a0L,                         // proto TouchSpatialDecoderSetting
        0x022461c8L, 0x022462c8L,           // literal_candidate_score / nearby_substitution_num_v2
        0x0224a9a8L,                         // session/enable_auto_correction
        0x01241118L, 0x01241120L,           // PinyinCorrectionModel registration args
        0x012e3b08L,                         // dominate_threshold xref site
        0x015e1f48L                          // GetNearestKeyIndexAndScores xref site
    };

    // Helper functions called from FUN_015e0450 (the 12,912-byte scorer).
    private static final long[] HELPERS = {
        0x015e6410L, 0x015e64a4L, 0x015e64b0L, 0x015e6468L, 0x015e6454L,
        0x015e63ecL, 0x015e6478L, 0x015e64bcL, 0x015e6404L, 0x015e4e18L,
        0x015e4d88L, 0x015e91e0L, 0x015e96a4L, 0x015e97b4L, 0x00955f64L,
        0x0090b61cL, 0x00adf068L, 0x0090a9e0L, 0x00a1d12cL, 0x00a52510L,
        0x00aad0f0L, 0x0097baf8L, 0x0097fe60L, 0x0097b024L, 0x009531b4L,
        0x0095314cL, 0x008e2f58L, 0x008cf39cL, 0x008cf420L, 0x008cee58L,
        0x009c2a38L, 0x00940e3cL, 0x00a8a98cL, 0x016d7070L, 0x01847710L,
        0x0184877cL, 0x018480c4L, 0x00981224L, 0x00981990L, 0x00a67790L,
        0x008f369cL, 0x0204ed60L, 0x0095611cL, 0x0095afC0L, 0x0123a328L
    };

    private static final long MAX_DECOMP_BODY = 16000L; // skip + note huge functions
    private static final int  MAX_DECOMP_FUNCS = 80;

    private static class Str {
        long off;
        String val;
        Address addr;
        Str(long off, String val, Address addr) { this.off = off; this.val = val; this.addr = addr; }
    }

    private Program prog;
    private FunctionManager fm;
    private Memory mem;
    private List<Str> strings = new ArrayList<>();
    private Set<Long> ptrTargets = new HashSet<>();
    private Map<Long, String> ptrTargetLabel = new HashMap<>();
    // functions to decompile, keyed by entry-point offset
    private LinkedHashMap<Long, Function> decompileSet = new LinkedHashMap<>();

    @Override
    public void run() throws Exception {
        prog = currentProgram;
        fm = prog.getFunctionManager();
        mem = prog.getMemory();

        PrintWriter xr = new PrintWriter(new FileWriter(OUT_XREFS));
        xr.println("# GboardAlgorithmDeepDive.java  program=" + prog.getName());
        xr.println("# functions=" + fm.getFunctionCount());

        // ---- 0. memory blocks ----
        xr.println("\n==== MEMORY BLOCKS ====");
        List<MemoryBlock> blocks = new ArrayList<>();
        for (MemoryBlock b : mem.getBlocks()) {
            blocks.add(b);
            xr.println("BLOCK\t" + b.getName() + "\tstart=" + b.getStart() +
                       "\tend=" + b.getEnd() + "\tsize=0x" + Long.toHexString(b.getSize()) +
                       "\texec=" + b.isExecute() + "\tinit=" + b.isInitialized());
        }

        // ---- 1. collect all defined strings ----
        DataIterator dit = prog.getListing().getDefinedData(true);
        while (dit.hasNext()) {
            Data d = dit.next();
            String s = null;
            try {
                StringDataInstance sdi = StringDataInstance.getStringDataInstance(d);
                if (sdi != null) s = sdi.getStringValue();
            } catch (Exception e) { /* fall through */ }
            if (s == null && d.getValue() instanceof String) s = (String) d.getValue();
            if (s == null || s.length() == 0) continue;
            strings.add(new Str(d.getAddress().getOffset(), s, d.getAddress()));
        }
        Collections.sort(strings, (a, b) -> Long.compare(a.off, b.off));
        xr.println("# defined_strings=" + strings.size());

        // ---- 2. keyword hits + multi-hop reverse xref chains ----
        String[] allKeywords = concat(TU_FILES, ANCHORS);
        xr.println("\n==== STRING HITS + XREF CHAINS (hop 1 = refs to string; hop 2/3 = reverse) ====");
        for (String kw : allKeywords) {
            List<Str> matches = findStrings(kw);
            if (matches.isEmpty()) {
                xr.println("\n## KW [" + kw + "]  -> NO STRING MATCH");
                continue;
            }
            xr.println("\n## KW [" + kw + "]  matches=" + matches.size());
            for (Str s : matches) {
                ptrTargets.add(s.off);
                ptrTargetLabel.put(s.off, kw + " :: " + clip(s.val, 90));
                xr.println("  STR\t0x" + Long.toHexString(s.off) + "\t" + clip(s.val, 220));
                chain(xr, s.addr, 3, "    ");
            }
        }

        // ---- 3. two-hop reverse lookup on known data pointer slots ----
        xr.println("\n==== TWO-HOP REVERSE LOOKUP ON KNOWN DATA SLOTS ====");
        for (long a : TWO_HOP_ADDRS) {
            Address ad = toAddr(a);
            xr.println("\n## SLOT 0x" + Long.toHexString(a));
            dumpDataAt(xr, ad, "    ");
            chain(xr, ad, 3, "    ");
        }

        // ---- 4. raw 8-byte pointer scan (one pass) to find ptr table slots
        //         referencing any of our target strings; also detect
        //         JNINativeMethod {name,sig,fnPtr} triples and typeinfo.
        xr.println("\n==== RAW POINTER SCAN (targets = matched string addresses) ====");
        xr.println("# targets=" + ptrTargets.size());
        Map<Long, List<Long>> scanHits = scanPointers(blocks);
        int hitTotal = 0;
        for (Map.Entry<Long, List<Long>> e : sortedEntries(scanHits)) {
            long loc = e.getKey();
            for (long val : e.getValue()) {
                hitTotal++;
                String label = ptrTargetLabel.getOrDefault(val, "0x" + Long.toHexString(val));
                xr.println("  PTRSLOT\t0x" + Long.toHexString(loc) + "\t->0x" +
                           Long.toHexString(val) + "\t" + label);
                // JNINativeMethod triple: name(8) sig(8) fnPtr(8)
                long sig = readLong(toAddr(loc + 8));
                long fn  = readLong(toAddr(loc + 16));
                if (fn != 0 && looksLikeCodeAddr(fn)) {
                    xr.println("    JNIMETHOD?\tname=0x" + Long.toHexString(val) +
                               "\tsig=0x" + Long.toHexString(sig) +
                               "\tfnPtr=0x" + Long.toHexString(fn) +
                               "\t" + funcDesc(fn));
                    addDecompile(fn, "JNI fnPtr from slot 0x" + Long.toHexString(loc));
                }
                // typeinfo guess: { vtablePtr, namePtr }; namePtr == val
                long vt = readLong(toAddr(loc - 8));
                if (looksLikeCodeAddr(vt) || (vt != 0 && vt < 0x4000000L)) {
                    xr.println("    TYPEINFO?\tvtable=0x" + Long.toHexString(vt) +
                               "\tname=0x" + Long.toHexString(val));
                }
                // who references this pointer slot -> real function (2nd hop)
                Address slotAddr = toAddr(loc);
                for (Reference r : getReferencesTo(slotAddr)) {
                    Address from = r.getFromAddress();
                    Function f = fm.getFunctionContaining(from);
                    xr.println("    SLOTREF\tfrom=" + from + "\t" +
                               (f == null ? "-" : f.getName() + "@" + f.getEntryPoint()));
                    if (f != null) addDecompile(f.getEntryPoint().getOffset(),
                                                "refs ptr slot 0x" + Long.toHexString(loc));
                }
            }
        }
        xr.println("# ptr_hits=" + hitTotal);

        // ---- 5. function-name keyword filter (catch any surviving symbols) ----
        xr.println("\n==== FUNCTION NAME / SYMBOL KEYWORD FILTER ====");
        String[] nameKw = {"pinyin", "spatial", "correction", "corrector", "viterbi",
                           "lattice", "decoder", "bestpath", "scoredinput", "nearestkey",
                           "PerformKeyCorrection", "GetBestPath", "TouchSpatial",
                           "ngram", "bigram", "KeyCorrection"};
        int nameCnt = 0;
        for (Function f : fm.getFunctions(true)) {
            String n = f.getName();
            for (String k : nameKw) {
                if (n.toLowerCase().contains(k.toLowerCase())) {
                    xr.println("  SYMFUNC\t" + f.getEntryPoint() + "\t" + n +
                               "\tsize=" + f.getBody().getNumAddresses());
                    nameCnt++;
                    break;
                }
            }
        }
        xr.println("# symfunc_matches=" + nameCnt);

        // ---- 6. helper cluster function list ----
        xr.println("\n==== HELPER CLUSTER (0x015e0000-0x015ea000) ====");
        int cl = 0;
        for (Function f : fm.getFunctions(true)) {
            long ep = f.getEntryPoint().getOffset();
            if (ep >= 0x015e0000L && ep < 0x015ea000L) {
                xr.println("  CLUSTER\t" + f.getEntryPoint() + "\t" + f.getName() +
                           "\tsize=" + f.getBody().getNumAddresses());
                cl++;
            }
        }
        xr.println("# cluster_funcs=" + cl);

        // register fixed helper list for decompilation
        for (long a : HELPERS) addDecompile(a, "fixed helper list");

        xr.println("\n# decompile_set=" + decompileSet.size());
        xr.close();

        // ---- 7. decompile ----
        PrintWriter dc = new PrintWriter(new FileWriter(OUT_DECOMP));
        dc.println("/* GboardAlgorithmDeepDive.java Ghidra 12.2 decompilation */");
        dc.println("/* STRIPPED binary: names are Ghidra-generated; values [观察], semantics [推断]. */");
        dc.println("/* decompile_set=" + decompileSet.size() + " */\n");
        DecompInterface di = new DecompInterface();
        di.openProgram(prog);
        int done = 0, skipped = 0;
        for (Map.Entry<Long, Function> e : decompileSet.entrySet()) {
            Function f = e.getValue();
            if (f == null) { dc.println("/* 0x" + Long.toHexString(e.getKey()) + " NO FUNCTION */\n"); continue; }
            long body = f.getBody().getNumAddresses();
            if (body > MAX_DECOMP_BODY) {
                dc.println("/* ===== 0x" + Long.toHexString(e.getKey()) + " " + f.getName() +
                           " size=" + body + " SKIPPED (too large) ===== */\n");
                skipped++;
                continue;
            }
            dc.println("/* ===== 0x" + Long.toHexString(e.getKey()) + " -> " + f.getName() +
                       " @ " + f.getEntryPoint() + " size=" + body +
                       "  [" + e.getValue() + "] ===== */");
            try {
                DecompileResults dr = di.decompileFunction(f, 120, monitor);
                if (dr.decompileCompleted() && dr.getDecompiledFunction() != null) {
                    dc.println(dr.getDecompiledFunction().getC());
                } else {
                    dc.println("/* DECOMPILE FAILED: " + dr.getErrorMessage() + " */");
                }
            } catch (Exception ex) {
                dc.println("/* DECOMPILE EXCEPTION: " + ex + " */");
            }
            dc.println();
            done++;
            if (done >= MAX_DECOMP_FUNCS) break;
        }
        di.dispose();
        dc.println("/* decompiled=" + done + " skipped=" + skipped + " */");
        dc.close();

        println("WROTE " + OUT_XREFS + " and " + OUT_DECOMP +
                " (decompile_set=" + decompileSet.size() + ", done=" + done + ")");
    }

    // ---------- helpers ----------

    private List<Str> findStrings(String kw) {
        List<Str> out = new ArrayList<>();
        for (Str s : strings) if (s.val.contains(kw)) out.add(s);
        return out;
    }

    // multi-hop reverse xref: print refs TO addr, then recurse into from-addresses.
    private void chain(PrintWriter xr, Address addr, int depth, String indent) {
        if (depth <= 0) return;
        List<Reference> refs = new ArrayList<>();
        try { for (Reference r : getReferencesTo(addr)) refs.add(r); } catch (Exception e) { return; }
        xr.println(indent + "HOPS(to " + addr + "): " + refs.size() + " refs");
        int shown = 0;
        for (Reference r : refs) {
            if (shown++ >= 24) { xr.println(indent + "  ...(truncated)"); break; }
            Address from = r.getFromAddress();
            Function f = fm.getFunctionContaining(from);
            Data d = prog.getListing().getDataContaining(from);
            xr.println(indent + "  REF\tfrom=" + from + "\ttype=" + r.getReferenceType() +
                       "\top=" + r.getOperandIndex() +
                       "\tfunc=" + (f == null ? "-" : f.getName() + "@" + f.getEntryPoint() +
                                    " size=" + f.getBody().getNumAddresses()) +
                       "\tdata=" + (d == null ? "-" : d.getDataType().getName()));
            if (f != null) addDecompile(f.getEntryPoint().getOffset(),
                                        "xref from " + from + " to " + addr);
            // recurse one level into the from-address (find who references this slot/instr)
            if (depth > 1 && (f == null || shown <= 8)) {
                chain(xr, from, depth - 1, indent + "    ");
            }
        }
    }

    private void dumpDataAt(PrintWriter xr, Address a, String indent) {
        Data d = prog.getListing().getDataContaining(a);
        if (d != null) {
            xr.println(indent + "DATA\t" + d.getAddress() + "\t" + d.getDataType().getName() +
                       "\tval=" + d.getValue());
        } else {
            xr.println(indent + "DATA\t(no defined data)");
        }
        xr.println(indent + "RAW8\t0x" + Long.toHexString(readLong(a)) +
                   "\t+8=0x" + Long.toHexString(readLong(toAddr(a.getOffset() + 8))) +
                   "\t+16=0x" + Long.toHexString(readLong(toAddr(a.getOffset() + 16))));
    }

    // scan all non-executable initialized blocks for 8-byte values equal to any
    // of our target string addresses.
    private Map<Long, List<Long>> scanPointers(List<MemoryBlock> blocks) {
        Map<Long, List<Long>> hits = new LinkedHashMap<>();
        for (MemoryBlock b : blocks) {
            if (!b.isInitialized() || b.isExecute()) continue;
            long start = b.getStart().getOffset();
            long end = b.getEnd().getOffset();
            long cur = (start + 7L) & ~7L;
            for (; cur + 7 <= end; cur += 8) {
                long v = readLong(toAddr(cur));
                if (v != 0 && ptrTargets.contains(v)) {
                    hits.computeIfAbsent(cur, k -> new ArrayList<>()).add(v);
                }
            }
        }
        return hits;
    }

    private long readLong(Address a) {
        try { return mem.getLong(a); } catch (Exception e) { return 0L; }
    }

    private boolean looksLikeCodeAddr(long a) {
        // code in this binary is roughly 0x00800000..0x01a00000
        return a >= 0x00800000L && a < 0x01c00000L;
    }

    private void addDecompile(long ep, String why) {
        if (decompileSet.containsKey(ep)) return;
        Function f = fm.getFunctionContaining(toAddr(ep));
        if (f == null) f = fm.getFunctionAt(toAddr(ep));
        if (f == null) return;
        decompileSet.put(f.getEntryPoint().getOffset(), f);
    }

    private String funcDesc(long ep) {
        Function f = fm.getFunctionContaining(toAddr(ep));
        if (f == null) f = fm.getFunctionAt(toAddr(ep));
        return f == null ? "-" : f.getName() + "@" + f.getEntryPoint() +
                                  " size=" + f.getBody().getNumAddresses();
    }

    private static String[] concat(String[] a, String[] b) {
        String[] r = new String[a.length + b.length];
        System.arraycopy(a, 0, r, 0, a.length);
        System.arraycopy(b, 0, r, a.length, b.length);
        return r;
    }

    private static String clip(String s, int n) {
        return s.replace("\n", "\\n").replace("\r", "").substring(0, Math.min(n, s.length()));
    }

    private static List<Map.Entry<Long, List<Long>>> sortedEntries(Map<Long, List<Long>> m) {
        List<Map.Entry<Long, List<Long>>> l = new ArrayList<>(m.entrySet());
        l.sort((x, y) -> Long.compare(x.getKey(), y.getKey()));
        return l;
    }
}
