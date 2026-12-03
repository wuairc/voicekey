//@category GBoard
// Ghidra 12.2 headless postScript (native Java).
// The RTTI vtables point at cold/outlined code that the original auto-analysis
// never wrapped in a Function (only loose instructions + tiny stub functions).
// This script, run on a SCRATCH COPY of the project WITHOUT -readOnly, creates
// those functions in memory and decompiles them. The original project is NOT
// modified (we operate on 00_artifact/ghidra_work/gboard_1859).
//
// Usage:
//   analyzeHeadless 00_artifact/ghidra_work gboard_1859 \
//     -process libintegrated_shared_object.so -noanalysis \
//     -scriptPath 05_experiments/scripts -postScript GboardAlgoCold.java
//
// Output: 01_inventory/ghidra_algo_decompile3.c

import ghidra.app.cmd.function.CreateFunctionCmd;
import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.address.AddressSetView;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionManager;
import ghidra.program.model.listing.Program;
import ghidra.program.model.symbol.SourceType;

import java.io.FileWriter;
import java.io.PrintWriter;
import java.util.ArrayList;
import java.util.List;

public class GboardAlgoCold extends GhidraScript {

    private static final String OUT =
        "/Users/ty/code/tool/voicekey/gboard_decompile/01_inventory/ghidra_algo_decompile3.c";

    // Virtual-method entry points from the reconstructed vtables
    // (see ghidra_algo_vtables.txt), plus model factories and nearby cold funcs.
    private static final long[] TARGETS = {
        // ---- TouchSpatialDecoder (vtable 0x2104ac8) ----
        0x12426a0L, 0x1242a80L,          // vtable[+32],[+40] -- real touch_spatial_decoder.cc
        0x12438c0L, 0x1243950L,          // vtable[+16],[+24] (already decompiled, for context)
        0x1243e38L, 0x1243b94L, 0x1243bd4L, 0x1243c14L, // secondary vtable / sibling methods
        0x1242530L, 0x12425a4L, 0x1242624L, 0x1242fb0L, // nearby small funcs in same region
        0x124278cL,                       // branch target of cold fragment
        // ---- PinyinCorrectionModel (vtable 0x2104908) ----
        0x123cf84L, 0x123dafcL, 0x123dc08L, 0x123e0d4L, // vtable[+32..+56] cold methods
        0x123e6a4L, 0x123e74cL, 0x123dec4L,             // already-decompiled methods
        0x123e598L,                       // factory (LAB in _INIT_658)
        0x123f8f8L, 0x123f93cL,          // secondary vtable methods
        // ---- other correction model factories ----
        0x123cb4cL, 0x123a3e0L, 0x1231444L,
        // ---- BFSTokenDecoder / TokenDecoderBase vtables ----
        0x12308f0L, 0x1230a88L, 0x1230ad4L,
        0x12315d0L, 0x1231b08L, 0x1231e7cL, 0x1231ea4L,
        0x1230e7cL, 0x1230e9cL, 0x1232024L, 0x12324d0L,
        // ---- Latin PerformKeyCorrection neighbourhood (Q4) ----
        0x131d4f0L, 0x131dc10L,
        // ---- hmm_decoder.cc JNI cold region ----
        0x11cae70L, 0x11cb330L,
        // ---- JNI RegisterNatives fnPtrs (hmm_decoder.cc body) ----
        0x11ca7b8L, 0x11cab0cL, 0x11cabf4L, 0x11cacdcL, 0x11caf04L,
        0x11cb37cL, 0x11cb3b0L, 0x11cb3d0L, 0x11cb444L, 0x11cb4b8L,
        0x11cb4d4L, 0x11cb504L, 0x11cb534L
    };

    private Program prog;
    private FunctionManager fm;

    @Override
    public void run() throws Exception {
        prog = currentProgram;
        fm = prog.getFunctionManager();

        List<long[]> meta = new ArrayList<>(); // {addr, created?, entry, size}
        List<Function> funcs = new ArrayList<>();
        for (long a : TARGETS) {
            Address ad = toAddr(a);
            Function f = fm.getFunctionAt(ad);
            if (f == null) f = fm.getFunctionContaining(ad);
            boolean created = false;
            if (f == null) {
                f = tryCreate(ad, a);
                created = (f != null);
            }
            meta.add(new long[]{a, created ? 1 : 0,
                                f == null ? 0 : f.getEntryPoint().getOffset(),
                                f == null ? 0 : f.getBody().getNumAddresses()});
            funcs.add(f);
        }

        PrintWriter c = new PrintWriter(new FileWriter(OUT));
        c.println("/* GboardAlgoCold.java Ghidra 12.2 decompilation of reconstructed cold functions */");
        c.println("/* STRIPPED binary. Function boundaries were RECONSTRUCTED from RTTI vtables; */");
        c.println("/* Ghidra did not originally define them. Values [观察], semantics [推断]. */");
        c.println("/* NOTE: created on a scratch project copy; original project untouched. */\n");

        DecompInterface di = new DecompInterface();
        di.openProgram(prog);
        for (int i = 0; i < TARGETS.length; i++) {
            long[] m = meta.get(i);
            Function f = funcs.get(i);
            c.println("/* ===== queried 0x" + Long.toHexString(m[0]) +
                       "  created=" + (m[1] == 1) +
                       "  -> 0x" + Long.toHexString(m[2]) + " size=" + m[3] + " ===== */");
            if (f == null) { c.println("/* NO FUNCTION (cannot create/disassemble here) */\n"); continue; }
            try {
                DecompileResults dr = di.decompileFunction(f, 180, monitor);
                if (dr.decompileCompleted() && dr.getDecompiledFunction() != null)
                    c.println(dr.getDecompiledFunction().getC());
                else c.println("/* DECOMPILE FAILED: " + dr.getErrorMessage() + " */");
            } catch (Exception ex) { c.println("/* EXCEPTION: " + ex + " */"); }
            c.println();
        }
        di.dispose();
        c.close();
        int ok = 0;
        for (Function f : funcs) if (f != null) ok++;
        println("WROTE " + OUT + " (" + TARGETS.length + " targets, " + ok + " functions)");
    }

    // Create a function at an address that only has loose instructions.
    private Function tryCreate(Address ad, long a) {
        String name = "zfun_" + Long.toHexString(a);
        // Approach 1: CreateFunctionCmd does disassembly + flow-following body.
        int tx = prog.startTransaction("create reconstructed function");
        try {
            AddressSetView body = CreateFunctionCmd.getFunctionBody(prog, ad);
            if (body == null || body.isEmpty()) body = new AddressSet(ad, toAddr(a + 0x400));
            CreateFunctionCmd cmd = new CreateFunctionCmd(name, ad, body,
                                        SourceType.USER_DEFINED, true, true);
            cmd.applyTo(prog, monitor);
            Function f = cmd.getFunction();
            prog.endTransaction(tx, true);
            if (f != null) return f;
        } catch (Exception e) {
            prog.endTransaction(tx, false);
            println("approach1 failed 0x" + Long.toHexString(a) + ": " + e);
        }
        // Approach 2: explicit FunctionManager.createFunction with a safe body.
        tx = prog.startTransaction("create reconstructed function (2)");
        try {
            long next = Long.MAX_VALUE;
            for (Function g : fm.getFunctions(true)) {
                long ep = g.getEntryPoint().getOffset();
                if (ep > a && ep < next) next = ep;
            }
            long cap = a + 0x800;
            if (next <= cap) cap = next - 4;
            if (cap <= a) cap = a + 0x40;
            AddressSet body = new AddressSet(ad, toAddr(cap));
            Function f = fm.createFunction(name, ad, body, SourceType.USER_DEFINED);
            prog.endTransaction(tx, true);
            return f;
        } catch (Exception e) {
            prog.endTransaction(tx, false);
            println("approach2 failed 0x" + Long.toHexString(a) + ": " + e);
            return null;
        }
    }
}
