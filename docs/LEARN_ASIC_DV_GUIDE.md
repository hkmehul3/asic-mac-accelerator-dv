# Harseet's Hands-On ASIC Design Verification (DV) & UVM Study Guide

Everything below maps **directly** to your verified RTL & DV codebase in this repo AND to what Meta ASIC Design Verification interviewers ask interns.

---

## 1. Ready / Valid Handshakes (AXI-Stream) — #1 Silicon Interview Topic
- A transfer happens **ONLY on a rising clock edge where `valid == 1 && ready == 1`**.
- **The Sacred Protocol Rule:** Once a producer asserts `valid = 1`, if `ready == 0` (backpressure), the producer **MUST keep `valid == 1` and `data` completely unchanged (`$stable(data)`)** on the next cycle until `ready == 1`!
- **Look at your code:**
  - `rtl/mac_accel_sva.sv` explicitly checks this invariant on `m_axis_tvalid` / `m_axis_result` every single cycle (`46,000+` SVA checks passed across 5 seeds!).
  - `rtl/skid_fifo.sv` allows simultaneous push + pop when full (`in_ready = (occ < DEPTH) || out_ready`) so a full FIFO doesn't drop throughput!
- **Deadlock trap interviewers love:** Never make `valid` combinationally depend on `ready` (`valid = ready && ...`) — if consumer also makes `ready` depend on `valid`, you get a **combinational loop / deadlock**.

## 2. Blocking (`=`) vs. Non-Blocking (`<=`) Assignments in SystemVerilog
- **Sequential logic (`always_ff @(posedge clk)`):** ALWAYS use **non-blocking (`<=`)**. All right-hand sides are evaluated simultaneously at the clock edge, modeling real flip-flops without simulation race conditions (see `rtl/mac_pe_pipe.sv`).
- **Combinational logic (`always_comb`):** ALWAYS use **blocking (`=`)** and assign defaults on every path so synthesis NEVER infers an unintended latch (see `rtl/mac_accel_top.sv` CSR readback mux).

## 3. UVM Architecture (How Your `dv/sv/` Maps 1:1 to Industry UVM)
Even when simulating in open-source Verilator, industry DV engineers organize testbenches into the exact **UVM (Universal Verification Methodology)** layers you built:
1. **Sequence Item (`uvm_sequence_item` -> `mac_txn`):** One transaction packet (`a`, `b`, `last`, `valid_gap`).
2. **Sequence / Generator (`uvm_sequence` -> `run_random_vectors`):** Generates directed corners (`-128 * -128`, zero-skip, soft-clear, mid-stream reset) and constrained-random traffic across seeds.
3. **Driver (`uvm_driver` -> `drive_beat`):** Translates abstract transactions into pin-level `s_axis_tvalid` / `s_axis_tready` signal toggling.
4. **Monitor (`uvm_monitor` -> passive `always @(posedge clk)` block):** Passively observes pin handshakes without driving the DUT and broadcasts observed inputs/outputs.
5. **Reference Model + Scoreboard (`uvm_scoreboard` -> `mac_scoreboard`):** Predicts exact bit-accurate outputs in a golden queue (`exp_q[$]`) and checks every DUT output against prediction!
6. **Functional Coverage (`covergroup` -> `mac_coverage`):** Measures *"Did we actually test the interesting scenarios?"* (operand signs, vector lengths, heavy FIFO-full backpressure, mid-stream reset).

## 4. Code Coverage vs. Functional Coverage (Classic Meta Interview Question!)
- **Code Coverage (Line, Toggle, Branch, Expression — measured by `verilator_coverage`):** Tells you what lines/bits of the **RTL** were exercised. **Warning:** 100% code coverage does NOT mean the chip is bug-free (e.g., a missing feature or missing overflow checker isn't even in the RTL!).
- **Functional Coverage (measured by `mac_coverage` — 16/16 bins = 100%):** Tells you whether your tests hit every scenario in the **Verification Plan** (cross-product of sign quadrants, vector lengths, backpressure regimes, soft-clear, mid-stream reset).
- **Both are required for tape-out sign-off!**

## 5. Mutation / Bug-Injection Verification ("How do you verify your testbench?")
- **Great interview answer:** *"A testbench that always prints PASS might just have broken checkers. In my repo (`scripts/run_regression.py`), I compile the RTL with `-DBUG_INJECT_SKIP_LAST` (introducing a +1 arithmetic bug on vector emit) and assert that the scoreboard catches the exact mismatch (`Expected=16384 Actual=16385`) and fails CI."*
- That single sentence sounds like a seasoned senior DV engineer!

## 6. Green Data Center Accelerator Microarchitecture (Meta MTIA Angle)
- Look at `mac_pe_pipe.sv`: when `in_a == 0 || in_b == 0`, we detect **zero-operand skipping (`s1_zero_skip`)** and count `PERF_ZERO` alongside `PERF_ACTIVE`, `PERF_STALL`, and `PERF_IDLE` CSRs!
- In real AI inference accelerators (like Meta MTIA), ReLU activations produce high zero sparsity—operand isolation / zero-skipping suppresses switching activity in the multiplier tree to save dynamic power ($P = \alpha C V^2 f$).
