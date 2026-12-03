//@category GBoard
// Ghidra 12.2 headless postScript (native Java). Follow-up to
// GboardAlgorithmDeepDive.java:
//   * reconstruct Itanium-ABI RTTI vtables from typeinfo name strings
//     (find typeinfo struct -> find vtable referencing it -> list virtual fns)
//   * dump the RegisterNatives (JNINativeMethod) table to resolve JNI entry fns
//   * decompile model factories, JNI entry points, and helper functions
//   * inspect "cold" code addresses that Ghidra did not wrap in a function
//
// Usage:
//   analyzeHeadless <project_dir> gboard_1859 \
//     -process libintegrated_shared_object.so -noanalysis -readOnly \
//     -scriptPath 05_experiments/scripts -postScript GboardAlgoVtables.java
//
// Outputs:
//   01_inventory/ghidra_algo_vtables.txt
//   01_inventory/ghidra_algo_decompile2.c

import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionManager;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.listing.InstructionIterator;
import ghidra.program.model.listing.Program;
import ghidra.program.model.mem.Memory;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.symbol.Reference;

import java.io.FileWriter;
import java.io.PrintWriter;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public class GboardAlgoVtables extends GhidraScript {

    private static final String BASE =
        "/Users/ty/code/tool/voicekey/gboard_decompile/01_inventory/";
    private static final String OUT_TXT = BASE + "ghidra_algo_vtables.txt";
    private static final String OUT_C = BASE + "ghidra_algo_decompile2.c";

    // typeinfo struct starts (name-ptr slot minus 8), derived from the raw
    // pointer scan in ghidra_algo_xrefs.txt.
    private static final long[] TYPEINFO = {
        0x2104950L,  // PinyinCorrectionModel  (name @0x2104958 -> 0x3ad83f)
        0x2104af8L,  // TouchSpatialDecoder    (name @0x2104b00 -> 0x3ad980)
        0x2103940L,  // BFSTokenDecoder        (name @0x2103948 -> 0x3acbcc)
        0x2103bc8L,  // TokenDecoderBase       (name @0x2103bd0 -> 0x3ad100)
        0x2103aa8L,  // KoreanSMBFSTokenDecoder(name @0x2103ab0 -> 0x3acfbf)
        0x2103be0L,  // LatticePathIteratorFactory
        0x2100df8L,  // GetBestPathUnigramScore
        0x2100e60L,  // std::function<GetBestPathUnigramScore>
        0x2103788L,  // FirstMatchedPathSaver
        0x21037a0L,  // LatticePathMatcher<...>::Delegate
        0x2103b58L,  // LatticePathMatcher<...>::Delegate (2nd)
        0x21039d0L,  // std::function __func (TokenDecoderBase factory)
        0x21039e8L,  // std::function __base
        0x21039f8L,  // PFPN... (TokenDecoderBase factory ptr)
        0x2103a18L   // FPN...
    };

    private static final String[] TYPEINFO_LABEL = {
        "PinyinCorrectionModel", "TouchSpatialDecoder", "BFSTokenDecoder",
        "TokenDecoderBase", "KoreanSMBFSTokenDecoder", "LatticePathIteratorFactory",
        "GetBestPathUnigramScore", "std::function<GetBestPathUnigramScore>",
        "FirstMatchedPathSaver", "LatticePathMatcher::Delegate#1",
        "LatticePathMatcher::Delegate#2", "std::function::__func(TokenDecoderBaseFactory)",
        "std::function::__base(TokenDecoderBaseFactory)", "PFPN(TokenDecoderBaseFactory)",
        "FPN(TokenDecoderBaseFactory)"
    };

    // JNINativeMethod table (from raw ptr scan: entries are 24 bytes).
    private static final long JNI_TABLE_START = 0x20fd2b0L;
    private static final long JNI_TABLE_END   = 0x20fd420L;

    // "cold" code addresses where a __FILE__/log string is referenced but
    // Ghidra did not create an enclosing function.
    private static final long[] COLD_ADDRS = {
        0x012429b4L, 0x012429f4L,   // touch_spatial_decoder.cc
        0x0131d800L,                // AndroidDecoderWrapper::PerformKeyCorrection
        0x012989a8L,                // setting_manager.cc
        0x011cae70L, 0x011cb330L,   // hmm_decoder.cc (JNI)
        0x0120d4fcL, 0x0120d8e4L,   // lstm_viterbi_decoder_delegate.cc
        0x012377bcL,                // least_initial_filter.cc
        0x0121bc18L, 0x0121bc54L, 0x0121ba90L, 0x0121b8c0L // bfs_dictionary_state_decoder.cc
    };

    // extra functions to decompile
    private static final long[] EXTRA_DECOMP = {
        0x0123e598L,  // PinyinCorrectionModel factory (LAB in _INIT_658)
        0x0123cb4cL,  // LatinCorrectionModel factory
        0x0123a3e0L,  // KoreanCorrectionModel factory
        0x01231444L,  // KoreanSMBFSTokenDecoder factory
        0x012309bcL,  // BFSTokenDecoder factory
        0x012308fcL,  // decoder registration helper (FUN_012308fc)
        0x00ba5604L,  // nativeBulkInputTouchData JNI target
        0x00ba7560L,  // "A valid maximum_edit_distance must be provided"
        0x11ca7b8L,   // nativeAppend fnPtr
        0x11cab0cL,   // nativeAddInputEdge fnPtr
        0x11caf04L,   // nativeBulkInputWithTargetWords fnPtr
        0x00981bc4L,  // fills nearby keys (GetNearestKeyIndexAndScores consumer)
        0x015e8328L,  // LM/score lookup (from FUN_015e0450 loop)
        0x009b6108L,  // "kc_disabled_key" flag reader
        0x00ae9fb0L,  // called near GetNearest... fill
        0x017cc6c8L,  // "Failed to find the best path in Viterbi."
        0x00d40ab0L,  // "Lattice is cyclic"
        0x0123a328L,  // registration helper (FUN_0123a328)
        0x011cd754L   // EngineFactory_initJNI
    };

    private Program prog;
    private FunctionManager fm;
    private Memory mem;
    private List<MemoryBlock> blocks = new ArrayList<>();
    private LinkedHashMap<Long, Function> decompileSet = new LinkedHashMap<>();

    @Override
    public void run() throws Exception {
        prog = currentProgram;
        fm = prog.getFunctionManager();
        mem = prog.getMemory();
        for (MemoryBlock b : mem.getBlocks()) blocks.add(b);

        PrintWriter t = new PrintWriter(new FileWriter(OUT_TXT));
        t.println("# GboardAlgoVtables.java  program=" + prog.getName());

        // ---- 1. RTTI vtable reconstruction ----
        t.println("\n==== RTTI VTABLE RECONSTRUCTION ====");
        for (int i = 0; i < TYPEINFO.length; i++) {
            long ti = TYPEINFO[i];
            t.println("\n## TYPEINFO 0x" + Long.toHexString(ti) + "  " + TYPEINFO_LABEL[i]);
            t.println("  TI[0]=vptr=0x" + Long.toHexString(readLong(toAddr(ti))) +
                       "  TI[8]=name=0x" + Long.toHexString(readLong(toAddr(ti + 8))) +
                       "  RAW8=0x" + Long.toHexString(readLong(toAddr(ti))));
            List<Long> refLocs = scanForPointer(ti);
            t.println("  ptrs_to_TI=" + refLocs.size());
            for (long h : refLocs) {
                long vt = h - 8; // typeinfo slot is vtable+8
                t.println("  VTABLE?\tvtable=0x" + Long.toHexString(vt) +
                           "\t(from ptr slot 0x" + Long.toHexString(h) + ")");
                long offTop = readLong(toAddr(vt));
                long tiSlot = readLong(toAddr(vt + 8));
                t.println("    vt[+0]=offsetToTop=0x" + Long.toHexString(offTop) +
                           "\tvt[+8]=typeinfo=0x" + Long.toHexString(tiSlot) +
                           "\tmatch=" + (tiSlot == ti));
                for (int k = 0; k < 14; k++) {
                    long fp = readLong(toAddr(vt + 16 + 8L * k));
                    String d = isCode(fp) ? funcDesc(fp) : "-";
                    t.println("    vt[+" + (16 + 8 * k) + "]=0x" + Long.toHexString(fp) + "\t" + d);
                    if (isCode(fp)) addDecompile(fp, "vtable 0x" + Long.toHexString(vt) +
                                                   " of " + TYPEINFO_LABEL[i]);
                }
                // functions that reference the vtable (constructors)
                int rc = 0;
                for (Reference r : getReferencesTo(toAddr(vt))) {
                    Function f = fm.getFunctionContaining(r.getFromAddress());
                    t.println("    VTREF\tfrom=" + r.getFromAddress() + "\t" +
                               (f == null ? "-" : f.getName() + "@" + f.getEntryPoint()));
                    if (f != null) addDecompile(f.getEntryPoint().getOffset(), "refs vtable " +
                                                Long.toHexString(vt));
                    if (++rc > 12) break;
                }
            }
        }

        // ---- 2. JNINativeMethod table ----
        t.println("\n==== JNI RegisterNatives TABLE (0x20fd2b0 .. 0x20fd420) ====");
        for (long a = JNI_TABLE_START; a + 23 <= JNI_TABLE_END; a += 24) {
            long nameP = readLong(toAddr(a));
            long sigP = readLong(toAddr(a + 8));
            long fnP = readLong(toAddr(a + 16));
            String name = readCString(nameP);
            String sig = readCString(sigP);
            t.println("  ENTRY\t0x" + Long.toHexString(a) +
                       "\tname=0x" + Long.toHexString(nameP) + " \"" + clip(name, 60) + "\"" +
                       "\tsig=0x" + Long.toHexString(sigP) + " \"" + clip(sig, 90) + "\"" +
                       "\tfnPtr=0x" + Long.toHexString(fnP) + "\t" + funcDesc(fnP));
            if (isCode(fnP)) addDecompile(fnP, "JNI fnPtr (" + name + ")");
        }

        // ---- 3. cold code addresses ----
        t.println("\n==== COLD CODE ADDRESSES (no enclosing function reported) ====");
        for (long a : COLD_ADDRS) {
            Address ad = toAddr(a);
            t.println("\n## COLD 0x" + Long.toHexString(a));
            // nearest function entries within +-0x600
            List<long[]> near = new ArrayList<>();
            for (Function f : fm.getFunctions(true)) {
                long ep = f.getEntryPoint().getOffset();
                if (Math.abs(ep - a) <= 0x600L) near.add(new long[]{
                    ep, f.getBody().getNumAddresses(), f.getBody().contains(ad) ? 1 : 0});
            }
            near.sort((x, y) -> Long.compare(x[0], y[0]));
            for (long[] n : near) {
                t.println("  NEARFUNC\t0x" + Long.toHexString(n[0]) + "\tsize=" + n[1] +
                           "\tcontains=" + (n[2] == 1));
            }
            // instructions at / around the address (if Ghidra disassembled them)
            Instruction ins = prog.getListing().getInstructionAt(ad);
            t.println("  INSTR_AT\t" + (ins == null ? "-" : ins.toString()));
            Address cur = ad;
            for (int k = 0; k < 3; k++) {
                Instruction b = prog.getListing().getInstructionBefore(cur);
                if (b == null) break;
                t.println("    PREV\t" + b.getAddress() + "\t" + b.toString());
                cur = b.getAddress();
            }
            cur = ad;
            for (int k = 0; k < 4; k++) {
                Instruction nx = prog.getListing().getInstructionAfter(cur);
                if (nx == null) break;
                t.println("    NEXT\t" + nx.getAddress() + "\t" + nx.toString());
                cur = nx.getAddress();
            }
            // raw words anyway
            for (int k = -2; k <= 3; k++) {
                t.println("    RAW32\t0x" + Long.toHexString(a + 4L * k) + "\t0x" +
                           Long.toHexString(readInt(toAddr(a + 4L * k)) & 0xffffffffL));
            }
        }

        // ---- 4. extra decompile list ----
        for (long a : EXTRA_DECOMP) addDecompile(a, "extra list");
        t.println("\n# decompile_set=" + decompileSet.size());
        t.close();

        // ---- 5. decompile ----
        PrintWriter c = new PrintWriter(new FileWriter(OUT_C));
        c.println("/* GboardAlgoVtables.java Ghidra 12.2 decompilation (follow-up) */");
        c.println("/* STRIPPED binary: names are Ghidra-generated; values [观察], semantics [推断]. */\n");
        DecompInterface di = new DecompInterface();
        di.openProgram(prog);
        int done = 0;
        for (Map.Entry<Long, Function> e : decompileSet.entrySet()) {
            Function f = e.getValue();
            if (f == null) { c.println("/* 0x" + Long.toHexString(e.getKey()) + " NO FUNCTION */\n"); continue; }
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
        println("WROTE " + OUT_TXT + " and " + OUT_C + " (set=" + decompileSet.size() + ", done=" + done + ")");
    }

    private List<Long> scanForPointer(long target) {
        List<Long> hits = new ArrayList<>();
        for (MemoryBlock b : blocks) {
            if (!b.isInitialized() || b.isExecute()) continue;
            long start = b.getStart().getOffset(), end = b.getEnd().getOffset();
            long cur = (start + 7L) & ~7L;
            for (; cur + 7 <= end; cur += 8) {
                if (readLong(toAddr(cur)) == target) hits.add(cur);
            }
        }
        return hits;
    }

    private String readCString(long a) {
        if (a == 0) return "";
        StringBuilder sb = new StringBuilder();
        try {
            for (int i = 0; i < 200; i++) {
                int b = mem.getByte(toAddr(a + i)) & 0xff;
                if (b == 0) break;
                sb.append((char) b);
            }
        } catch (Exception e) { return "<unreadable>"; }
        return sb.toString();
    }

    private long readLong(Address a) {
        try { return mem.getLong(a); } catch (Exception e) { return 0L; }
    }
    private int readInt(Address a) {
        try { return mem.getInt(a); } catch (Exception e) { return 0; }
    }
    private boolean isCode(long a) { return a >= 0x008cd570L && a < 0x02053067L; }
    private String funcDesc(long ep) {
        Function f = fm.getFunctionContaining(toAddr(ep));
        if (f == null) f = fm.getFunctionAt(toAddr(ep));
        return f == null ? "-" : f.getName() + "@" + f.getEntryPoint() +
                                  " size=" + f.getBody().getNumAddresses();
    }
    private void addDecompile(long ep, String why) {
        if (decompileSet.containsKey(ep)) return;
        Function f = fm.getFunctionContaining(toAddr(ep));
        if (f == null) f = fm.getFunctionAt(toAddr(ep));
        if (f == null) return;
        decompileSet.put(f.getEntryPoint().getOffset(), f);
    }
    private static String clip(String s, int n) {
        return s.replace("\n", "\\n").substring(0, Math.min(n, s.length()));
    }
}
