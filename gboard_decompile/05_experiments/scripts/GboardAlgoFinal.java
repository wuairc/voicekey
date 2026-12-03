//@category GBoard
// Ghidra 12.2 headless postScript (native Java). Final targeted pass:
//   * decompile the LM-score-combining kernel, the spatial gaussian scorer,
//     and the PinyinCorrectionModel best-path helpers
//   * resolve named DAT constants (double/float) used in those formulas
//   * find xrefs to embedded default-correction-parameter tables
//
// Usage:
//   analyzeHeadless <project_dir> gboard_1859 \
//     -process libintegrated_shared_object.so -noanalysis -readOnly \
//     -scriptPath 05_experiments/scripts -postScript GboardAlgoFinal.java
//
// Outputs:
//   01_inventory/ghidra_algo_final.txt
//   01_inventory/ghidra_algo_decompile4.c

import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionManager;
import ghidra.program.model.listing.Program;
import ghidra.program.model.mem.Memory;
import ghidra.program.model.symbol.Reference;

import java.io.FileWriter;
import java.io.PrintWriter;
import java.util.LinkedHashMap;
import java.util.Map;

public class GboardAlgoFinal extends GhidraScript {

    private static final String BASE =
        "/Users/ty/code/tool/voicekey/gboard_decompile/01_inventory/";
    private static final String OUT_TXT = BASE + "ghidra_algo_final.txt";
    private static final String OUT_C = BASE + "ghidra_algo_decompile4.c";

    // Functions to decompile (all already-defined functions; no creation needed).
    private static final long[] FUNCS = {
        0x0120d5c4L,  // LM score combining kernel (called by FUN_0120e018 mode 0)
        0x00981708L,  // spatial gaussian score for GetNearestKeyIndexAndScores
        0x00981e5cL,  // nearby-key gate value
        0x0120dc1cL,  // ngram context builder
        0x012411bcL,  // PinyinCorrectionModel lattice/best-path helper
        0x0123e9e8L,  // PinyinCorrectionModel correction generation
        0x0123ddc0L,  // fuzzy/expansion builder
        0x01230764L,  // candidate record cleanup (called in correction loop)
        0x01241674L,  // token -> initial mapping
        0x01230ae0L,  // dedup / pruning
        0x0123a328L,  // model registration helper
        0x012308fcL,  // decoder registration helper
        0x012385dcL,  // auto_corrector.cc (large, for context)
        0x01230148L,  // bfs_token_decoder.cc
        0x0128552cL,  // lattice_best_path_to_end_recorder.cc
        0x0120ccdcL   // lstm_viterbi_decoder_delegate.cc
    };

    // Named DAT constants referenced in the score formulas.
    private static final long[] CONSTS = {
        0x002f7918L, // TouchSpatialDecoder normalization numerator (double)
        0x002f7cd8L, // mode-0 weight clamp lower bound (double)
        0x002f75b0L, // mode-0 weight clamp upper bound (double)
        0x00300bb8L, // clamp value A (float)
        0x00301190L, // clamp value B (float)
        0x00301108L, // DAT_00301108 in FUN_015e0450
        0x003011b8L, // edit_cost bound in FUN_00ba7560
        0x021f0e10L  // default keyboard-layout struct (DAT_021f0e10)
    };

    // Embedded default-parameter tables (raw floats found with Python).
    private static final long[] DEFAULT_TABLES = {
        0x2093a78L, 0x2093a8cL, 0x2093a90L, 0x2093a94L, 0x2093a98L,
        0x2093ab0L, 0x2093ab4L,
        0x2101d84L, 0x2101d98L,
        0x200930L,  // -2.3
        0x200dd0L,  // -ln2
        0x200dd8L,  // -0.7
        0x200de8L,  // -2 (approx, 0xbffffff8)
        0x201260L   // 1e-5
    };

    private Program prog;
    private FunctionManager fm;
    private Memory mem;
    private LinkedHashMap<Long, Function> decompileSet = new LinkedHashMap<>();

    @Override
    public void run() throws Exception {
        prog = currentProgram;
        fm = prog.getFunctionManager();
        mem = prog.getMemory();

        PrintWriter t = new PrintWriter(new FileWriter(OUT_TXT));
        t.println("# GboardAlgoFinal.java  program=" + prog.getName());

        // ---- 1. constant values ----
        t.println("\n==== DAT CONSTANT VALUES ====");
        for (long a : CONSTS) {
            Address ad = toAddr(a);
            float f = readFloat(ad);
            double d = readDouble(ad);
            t.println("  CONST\t0x" + Long.toHexString(a) +
                       "\traw8=0x" + Long.toHexString(readLong(ad)) +
                       "\tfloat=" + f + "\tdouble=" + d);
        }

        // ---- 2. default-parameter table neighbourhood + xrefs ----
        t.println("\n==== EMBEDDED DEFAULT PARAMETER TABLES + XREFS ====");
        for (long a : DEFAULT_TABLES) {
            t.println("\n## TABLE 0x" + Long.toHexString(a));
            for (int k = -4; k <= 8; k++) {
                long x = a + 4L * k;
                t.println("  +" + (k * 4) + "\t0x" + Long.toHexString(x) +
                           "\tfloat=" + readFloat(toAddr(x)) +
                           "\traw=0x" + Long.toHexString(readInt(toAddr(x)) & 0xffffffffL));
            }
            for (Reference r : getReferencesTo(toAddr(a))) {
                Address from = r.getFromAddress();
                Function f = fm.getFunctionContaining(from);
                t.println("  XREF\tfrom=" + from + "\t" +
                           (f == null ? "-" : f.getName() + "@" + f.getEntryPoint() +
                                        " size=" + f.getBody().getNumAddresses()));
                if (f != null) addDecompile(f.getEntryPoint().getOffset(),
                                            "refs default table 0x" + Long.toHexString(a));
            }
        }

        // ---- 3. fixed function list ----
        for (long a : FUNCS) addDecompile(a, "final list");
        t.println("\n# decompile_set=" + decompileSet.size());
        t.close();

        // ---- 4. decompile ----
        PrintWriter c = new PrintWriter(new FileWriter(OUT_C));
        c.println("/* GboardAlgoFinal.java Ghidra 12.2 decompilation (final targeted pass) */");
        c.println("/* STRIPPED binary: names are Ghidra-generated. Values [观察], semantics [推断]. */\n");
        DecompInterface di = new DecompInterface();
        di.openProgram(prog);
        int done = 0;
        for (Map.Entry<Long, Function> e : decompileSet.entrySet()) {
            Function f = e.getValue();
            long body = f.getBody().getNumAddresses();
            c.println("/* ===== 0x" + Long.toHexString(e.getKey()) + " -> " + f.getName() +
                       " @ " + f.getEntryPoint() + " size=" + body + " ===== */");
            if (body > 20000L) { c.println("/* SKIPPED (too large) */\n"); continue; }
            try {
                DecompileResults dr = di.decompileFunction(f, 120, monitor);
                if (dr.decompileCompleted() && dr.getDecompiledFunction() != null)
                    c.println(dr.getDecompiledFunction().getC());
                else c.println("/* DECOMPILE FAILED: " + dr.getErrorMessage() + " */");
            } catch (Exception ex) { c.println("/* EXCEPTION: " + ex + " */"); }
            c.println();
            done++;
        }
        di.dispose();
        c.println("/* decompiled=" + done + " */");
        c.close();
        println("WROTE " + OUT_TXT + " and " + OUT_C + " (done=" + done + ")");
    }

    private float readFloat(Address a) {
        try { return Float.intBitsToFloat(mem.getInt(a)); } catch (Exception e) { return Float.NaN; }
    }
    private double readDouble(Address a) {
        try { return Double.longBitsToDouble(mem.getLong(a)); } catch (Exception e) { return Double.NaN; }
    }
    private long readLong(Address a) {
        try { return mem.getLong(a); } catch (Exception e) { return 0L; }
    }
    private int readInt(Address a) {
        try { return mem.getInt(a); } catch (Exception e) { return 0; }
    }
    private void addDecompile(long ep, String why) {
        if (decompileSet.containsKey(ep)) return;
        Function f = fm.getFunctionContaining(toAddr(ep));
        if (f == null) f = fm.getFunctionAt(toAddr(ep));
        if (f == null) return;
        decompileSet.put(f.getEntryPoint().getOffset(), f);
    }
}
