# Formal Verification Interview & Architecture Guide (NVIDIA-Ready)

This guide explains every formal verification concept implemented in `formal/` so you can speak fluently about **Formal Property Verification (FPV)** in hardware verification interviews.

---

## 1. Simulation vs. Formal Property Verification (FPV)
- **Simulation (DV):** Tests specific stimulus vectors/seeds (e.g., 5 seeds, 30,545 beats). Great for deep long-latency scenarios, but cannot mathematically guarantee absence of a rare corner-case bug.
- **Formal Property Verification (FPV):** Uses SAT/SMT solvers (**Z3**) to explore **every possible legal input sequence simultaneously** without writing test vectors. A proof either guarantees the assertion holds for **all inputs** or returns a **minimal-cycle Counterexample (CEX)** VCD trace.

## 2. Core Proof Engines Explained
1. **Bounded Model Checking (BMC):** Unrolls the RTL state machine for `k` clock cycles starting from reset (`initial assume (!rst_n)`). Proves no bug exists within `k` cycles; fast at finding shallow bugs/CEXs.
2. **Temporal k-Induction (`yosys-smtbmc -i`):**
   - **Base case:** Property holds for steps `0 .. k-1` from reset (BMC).
   - **Inductive step:** Starting from *any arbitrary state* where the property holds for `k` consecutive steps, prove it MUST still hold at step `k+1`.
   - **Result:** **Unbounded mathematical proof (`t = 0 .. ∞`)**!
   - **Why helper invariants matter:** Without `P2: (wr_ptr - rd_ptr) mod DEPTH == occ mod DEPTH`, k-induction fails because the solver picks an unreachable bogus state (e.g., `occ == 0` with `wr_ptr != rd_ptr`). Adding the structural helper invariant closes the inductive proof in **0.10 s**!
3. **Cover Witnesses (`cover`):** Proves assertions aren't passing vacuously due to an over-constrained `assume` (if you accidentally `assume(0)`, every `assert` passes!). Reaching all **8/8 formal cover points** and catching `-DBUG_INJECT_SKIP_LAST` via a real **Z3 CEX** proves our proofs are sound and non-vacuous.

## 3. Abstraction Techniques (Key NVIDIA Interview Topic)
Formal solvers face **state-space explosion** ($2^N$ states for $N$ flip-flops). We used three classic industrial abstractions:
1. **Parameter / Width & Depth Reduction:** Proved `skid_fifo` at `DATA_W=8, DEPTH=4` and `mac_accel_top` at `DEPTH=2` — preserves all pointer wraparound, full/empty, simultaneous push+pop, and backpressure control logic while keeping Z3 solve times under 4 seconds.
2. **Jasper-Style 2-Packet Symbolic Shadow Queue (`$anyconst`):** Instead of building a full reference FIFO memory (which doubles state bits), pick two arbitrary symbolic values `f_d1`, `f_d2` at nondeterministic push cycles and track only their relative offsets (`f_pos1`, `f_pos2`). Proves both **data integrity** and **strict FIFO ordering** for *all* data values!
3. **Cutpoint / Black-Box Decomposition (Compositional FPV):** Prove `skid_fifo` and `mac_pe_pipe` **unboundedly (`t = 0 .. ∞`)** at unit level, then verify top-level SoC integration (`mac_accel_top`) with depth-abstracted FIFOs.

## 4. SVA Temporal Operators Cheat Sheet
- `a |-> b` (Overlapping implication): If `a` holds on cycle `t`, `b` must hold on the **same cycle `t`**.
- `a |=> b` (Non-overlapping implication): Equivalent to `a |-> ##1 b`; if `a` holds on cycle `t`, `b` must hold on **cycle `t+1`**.
- `$past(sig)`: Value of `sig` on the previous clock edge (always guard with `f_past_valid` on cycle 0!).
- `$stable(sig)`: `sig == $past(sig)` (essential for AXI-Stream `valid && !ready |=> valid && $stable(data)`).
- `assume` vs. `assert` vs. `cover`:
  - `assume`: Constrains the **environment/inputs** (never over-constrain!).
  - `assert`: Property the **DUT must satisfy**.
  - `cover`: Reachability sanity check proving an interesting scenario is actually possible.
