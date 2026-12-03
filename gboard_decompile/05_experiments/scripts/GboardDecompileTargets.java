//@category GBoard
// Ghidra headless postScript (Java). Decompiles a handful of functions that
// reference key correction strings, to inspect threshold defaults and how
// spatial scores are combined with LM scores.
//
// Usage:
//   analyzeHeadless <project_dir> gboard_1859 \
//     -process libintegrated_shared_object.so -noanalysis -readOnly \
//     -scriptPath <dir> -postScript GboardDecompileTargets.java
//
// Output: 01_inventory/ghidra_key_functions.c

import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionManager;

import java.io.FileWriter;
import java.io.PrintWriter;

public class GboardDecompileTargets extends GhidraScript {

    private static final String OUT =
        "/Users/ty/code/tool/voicekey/gboard_decompile/01_inventory/ghidra_key_functions.c";

    // Addresses discovered by GboardCorrectionXrefs.java.
    private static final long[] ENTRIES = {
        0x012e32e0L,   // references dominate_threshold_for_advantage_over_other_candidates
        0x015e0450L,   // references "GetNearestKeyIndexAndScores did not return nearby keys"
        0x012410f0L,   // _INIT_658: PinyinCorrectionModel / pinyin_correction_model.cc
        0x012429b4L,   // touch_spatial_decoder.cc reference site
        0x012429f4L,   // touch_spatial_decoder.cc reference site
        0x0131d800L    // AndroidDecoderWrapper::PerformKeyCorrection reference site
    };

    @Override
    public void run() throws Exception {
        FunctionManager fm = currentProgram.getFunctionManager();
        DecompInterface di = new DecompInterface();
        di.openProgram(currentProgram);

        PrintWriter out = new PrintWriter(new FileWriter(OUT));
        out.println("/* Ghidra 12.2 decompilation of correction-related functions */");
        out.println("/* program: " + currentProgram.getName() + " */");
        out.println("/* NOTE: stripped binary; names are Ghidra-generated. Values are [观察], semantics [推断]. */");
        out.println();

        for (long a : ENTRIES) {
            Address addr = toAddr(a);
            Function f = fm.getFunctionContaining(addr);
            if (f == null) f = fm.getFunctionAt(addr);
            out.println("/* ============================================================");
            out.println("   queried 0x" + Long.toHexString(a) + "  ->  " +
                        (f == null ? "NO FUNCTION" :
                         f.getName() + " @ " + f.getEntryPoint() +
                         " size=" + f.getBody().getNumAddresses()));
            out.println("   ============================================================ */");
            if (f == null) continue;
            try {
                DecompileResults dr = di.decompileFunction(f, 120, monitor);
                if (dr.decompileCompleted() && dr.getDecompiledFunction() != null) {
                    out.println(dr.getDecompiledFunction().getC());
                } else {
                    out.println("/* DECOMPILE FAILED: " + dr.getErrorMessage() + " */");
                }
            } catch (Exception e) {
                out.println("/* DECOMPILE EXCEPTION: " + e + " */");
            }
            out.println();
        }
        out.close();
        di.dispose();
        println("WROTE " + OUT);
    }
}
