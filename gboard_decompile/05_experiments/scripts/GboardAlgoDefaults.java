//@category GBoard
// Ghidra 12.2 headless postScript (native Java). Corrected default-table pass.
// NOTE: Ghidra virtual address = ELF file offset + 0x100000 for this image.
// The Python float scan found the default correction-parameter table at file
// offset 0x2093a8c -> Ghidra VA 0x2193a8c (NOT 0x2093a8c).
//
//   * read the corrected default table
//   * find xrefs to its members (-9, +3, +6, -100 x4, +8) and to the
//     other default constants (-2.3, -0.7, 1e-5, -ln2)
//   * resolve the logaddexp constants used by FUN_0120d5c4
//   * decompile the functions that reference the -9 default table
//
// Usage:
//   analyzeHeadless <project_dir> gboard_1859 \
//     -process libintegrated_shared_object.so -noanalysis -readOnly \
//     -scriptPath 05_experiments/scripts -postScript GboardAlgoDefaults.java
//
// Outputs: 01_inventory/ghidra_algo_defaults.txt, ghidra_algo_decompile5.c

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

public class GboardAlgoDefaults extends GhidraScript {

    private static final String BASE =
        "/Users/ty/code/tool/voicekey/gboard_decompile/01_inventory/";
    private static final String OUT_TXT = BASE + "ghidra_algo_defaults.txt";
    private static final String OUT_C = BASE + "ghidra_algo_decompile5.c";

    // Corrected Ghidra VAs (= file offset + 0x100000) of the default table.
    private static final long[] TABLE = {
        0x2193a78L, 0x2193a7cL, 0x2193a8cL, 0x2193a90L, 0x2193a94L,
        0x2193a98L, 0x2193a9cL, 0x2193aa0L, 0x2193aa4L,
        0x2193ab0L, 0x2193ab4L, 0x2193ab8L, 0x2193abcL
    };

    // Other default constants found by Python float scan (+ 0x100000).
    private static final long[] OTHERS = {
        0x2100930L,  // -2.3
        0x2100dd0L,  // -ln2 (-0.693147)
        0x2100dd8L,  // -0.7
        0x2100de8L,  // -2.0 (0xbffffff8 = -1.9999999)
        0x2111260L,  // 1e-5
        0x2201d84L,  // -8 (2nd table)
        0x2201d98L   // -9 (2nd table)
    };

    // logaddexp constants used by FUN_0120d5c4 and FUN_0120dcf0.
    private static final long[] LOGADEXP_CONSTS = {
        0x00301050L, // scale on (a-b)
        0x00300e60L, // exp-table bias
        0x003009d8L, // inverse scale (ln2?)
        0x00300bb8L, // 0.9999
        0x00301190L, // 1e-4
        0x002f7cd8L, // 1e-4 (double)
        0x002f75b0L  // 0.9999 (double)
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
        t.println("# GboardAlgoDefaults.java  program=" + prog.getName());
        t.println("# NOTE: Ghidra VA = ELF file offset + 0x100000.");

        t.println("\n==== CORRECTED DEFAULT CORRECTION-PARAMETER TABLE ====");
        long base = 0x2193a70L;
        for (long a = base; a <= 0x2193ad0L; a += 4) {
            t.println("  0x" + Long.toHexString(a) + "\tfloat=" + readFloat(toAddr(a)) +
                       "\traw=0x" + Long.toHexString(readInt(toAddr(a)) & 0xffffffffL));
        }

        t.println("\n==== LOGADDEXP / CLAMP CONSTANTS ====");
        for (long a : LOGADEXP_CONSTS) {
            t.println("  0x" + Long.toHexString(a) + "\tfloat=" + readFloat(toAddr(a)) +
                       "\tdouble=" + readDouble(toAddr(a)) +
                       "\traw8=0x" + Long.toHexString(readLong(toAddr(a))));
        }

        t.println("\n==== XREFS TO DEFAULT TABLE MEMBERS ====");
        for (long a : TABLE) {
            t.println("\n## 0x" + Long.toHexString(a) + "  float=" + readFloat(toAddr(a)));
            xrefs(t, a);
        }
        t.println("\n==== XREFS TO OTHER DEFAULT CONSTANTS ====");
        for (long a : OTHERS) {
            t.println("\n## 0x" + Long.toHexString(a) + "  float=" + readFloat(toAddr(a)));
            xrefs(t, a);
        }

        t.println("\n# decompile_set=" + decompileSet.size());
        t.close();

        PrintWriter c = new PrintWriter(new FileWriter(OUT_C));
        c.println("/* GboardAlgoDefaults.java: functions referencing the default correction table */");
        c.println("/* STRIPPED binary: values [观察], semantics [推断]. */\n");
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

    private void xrefs(PrintWriter t, long a) {
        for (Reference r : getReferencesTo(toAddr(a))) {
            Address from = r.getFromAddress();
            Function f = fm.getFunctionContaining(from);
            t.println("  XREF\tfrom=" + from + "\ttype=" + r.getReferenceType() +
                       "\t" + (f == null ? "-" : f.getName() + "@" + f.getEntryPoint() +
                                            " size=" + f.getBody().getNumAddresses()));
            if (f != null) addDecompile(f.getEntryPoint().getOffset());
        }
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
    private void addDecompile(long ep) {
        if (decompileSet.containsKey(ep)) return;
        Function f = fm.getFunctionContaining(toAddr(ep));
        if (f == null) f = fm.getFunctionAt(toAddr(ep));
        if (f == null) return;
        decompileSet.put(f.getEntryPoint().getOffset(), f);
    }
}
