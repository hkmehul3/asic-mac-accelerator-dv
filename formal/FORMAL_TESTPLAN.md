# Formal Verification Testplan — ASIC AI MAC Accelerator IP

**Verification Engine:** Yosys 0.71 (`yosys-smtbmc`) + Microsoft Z3 SMT Solver  
**Proof Modes:** Bounded Model Checking (BMC), Unbounded Temporal k-Induction (`t = 0 .. ∞`), Non-Vacuity Cover Witness Generation, Formal Mutation CEX Falsification  
**Runner:** `python3 formal/run_formal.py`

---

## 1. Complexity-Reduction & Abstraction Strategy

| Target Module | Abstraction Technique | Why It Is Sound & Effective |
| :--- | :--- | :--- |
| `skid_fifo.sv` | **Parameter & Data-Independence Reduction** (`DATA_W=8, DEPTH=4`) + **Jasper-Style 2-Packet Symbolic Shadow Queue** (`$anyconst` tags `f_d1`, `f_d2`) | Avoids duplicating the full FIFO memory array; proves exact data integrity & strict FIFO ordering for *all* arbitrary symbolic bit patterns and wraparound corners in **0.10 s** via unbounded k-induction. |
| `mac_pe_pipe.sv` | **Independent Cycle-Accurate Formal Reference Model** + Inductive State-Equivalence Invariants | Proves bit-exact 32-bit signed MAC arithmetic, 33-bit signed overflow detection, and zero-operand skipping soundness across *all* `INT8 × INT8` inputs (`[-128..127]`) and arbitrary backpressure in **0.10 s** via unbounded k-induction. |
| `mac_accel_top.sv` | **FIFO Depth Abstraction** (`IN_FIFO_DEPTH=2, OUT_FIFO_DEPTH=2`) | Preserves full CSR + Input Skid FIFO + 3-Stage MAC PE + Output Skid FIFO control-path interactions while keeping top-level SMT-BMC closure at **3.45 s** (depth 16). |

---

## 2. Formal Property Closure Matrix

| Property ID | Module | Category | Description | Engine | Status |
| :--- | :--- | :--- | :--- | :--- | :---: |
| `FPV-FIFO-01` | `skid_fifo` | Safety | Occupancy strictly bounded: `0 <= count <= DEPTH` (no overflow/underflow) | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-FIFO-02` | `skid_fifo` | Inductive Helper | Pointer-to-occupancy invariant: `(wr_ptr - rd_ptr) mod DEPTH == occ mod DEPTH` | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-FIFO-03` | `skid_fifo` | Protocol | `out_valid == (occ != 0)` and `in_ready == ((occ < DEPTH) \|\| out_ready)` | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-FIFO-04` | `skid_fifo` | Data Integrity & Ordering | 2-packet `$anyconst` symbolic tracker proves `out_data == f_d1`, `f_d2` never overtakes `f_d1`, then `out_data == f_d2` | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-FIFO-05` | `skid_fifo` | Reset / Flush | Synchronous `!rst_n \|\| flush` clears `occ`, `out_valid`, `wr_ptr`, `rd_ptr` | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-FIFO-06` | `skid_fifo` | AXI-Stream Stability | Under backpressure (`out_valid && !out_ready`), `out_valid` and `out_data` remain strictly stable | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-FIFO-07` | `skid_fifo` | Corner Case | Simultaneous push + pop while full preserves `occ == DEPTH` & valid data | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-PE-01` | `mac_pe_pipe` | Arithmetic Equivalence | Bit-exact `out_result` and signed INT32 `out_overflow` equivalence vs. independent golden model | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-PE-02` | `mac_pe_pipe` | Power-Opt Soundness | Zero-operand power-skipping (`s1_zero_skip` / `zero_skip_pulse`) implies `s1_prod == 0` | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-PE-03` | `mac_pe_pipe` | Stall Consistency | `pipe_stall` forces `!in_ready` and asserts `stall_pulse` | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-PE-04` | `mac_pe_pipe` | Reset / Clear | `!rst_n \|\| clear_acc` zeroes `s1_valid`, `out_valid`, `acc_reg`, `acc_ovf_reg` | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-PE-05` | `mac_pe_pipe` | AXI-Stream Stability | Downstream backpressure holds `out_valid`, `out_result`, and `out_overflow` strictly stable | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-PE-06` | `mac_pe_pipe` | Backpressure Freeze | `pipe_stall` freezes Stage 1 beat (`s1_valid`, `s1_prod`, `s1_last`) without loss | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-PE-07` | `mac_pe_pipe` | Bounded Liveness | Non-stalled `s1_valid && s1_last` guarantees `out_valid` on the next cycle | BMC(20) + **k-Induction** | **PROVED (∞)** |
| `FPV-TOP-01..06` | `mac_accel_top` | SoC Integration | FIFO occupancy bounds, CSR readback & `0xDEAD_BEEF` unmapped guard, reset recovery, top-level AXI-Stream stability, soft-clear flush, scratch retention | BMC(16) (Depth=2) | **PASS** |
| `COV-01..08` | All 3 Modules | Non-Vacuity | **8/8 formal cover witnesses** reached (full FIFO, simultaneous full push+pop, 2-packet ordered pops, multi-beat dot product, stall recovery, zero-skip active, end-to-end SoC output, top-level backpressure) with VCD traces | Cover (`-c`) | **8/8 REACHED** |
| `MUT-01` | `mac_pe_pipe` | Bug Sensitivity | Injecting `-DBUG_INJECT_SKIP_LAST` falsifies `FPV-PE-01` automatically in **0.06 s** and dumps minimal CEX VCD (`formal/reports/mac_pe_bug_cex.vcd`) | BMC CEX | **CEX CAUGHT** |
