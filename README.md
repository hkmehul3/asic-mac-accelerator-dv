# ASIC AI MAC Accelerator — SystemVerilog RTL, Design Verification & Physical Design PPA Suite

A complete open-source **ASIC Frontend + Design Verification + RTL-to-Gate Synthesis & PPA (Power, Performance, Area)** project targeting a pipelined **INT8×INT8 → INT32 Green Data Center AI Multiply-Accumulate (MAC) Accelerator IP** (`mac_accel_top.sv`) with AXI-Stream ready/valid handshakes, decoupling skid FIFOs, zero-operand power-saving telemetry, and CSR registers.

## Architecture Under Verification & Synthesis

```text
                    +-------------------------------------------------------+
 s_axis (INT8 a,b,  |                    mac_accel_top                      | m_axis (INT32 result,
         tlast)     |  +-----------+    +-------------+    +------------+   |         overflow)
 ------------------>|->| skid_fifo |--->| mac_pe_pipe |--->| skid_fifo  |---|-->
  ready / valid     |  | (depth N) |    | (3-stage    |    | (depth N)  |   |  ready / valid
                    |  +-----------+    |  INT8->32)  |    +------------+   |
                    |                   +------+------+                     |
  CSR Bus (0x0-0x6) |  [CTRL, STATUS, PERF_ACTIVE/STALL/ZERO/IDLE, SCRATCH] |
 <----------------->|                                                       |
                    +-------------------------------------------------------+
                                               ▲
                                    [mac_accel_sva.sv Checker]
```

## 1. Design Verification Results (`python3 scripts/run_regression.py`)

- **Strict RTL Lint (`verilator --lint-only -Wall`):** **0 warnings** across `skid_fifo.sv`, `mac_pe_pipe.sv`, and `mac_accel_top.sv`.
- **5-Seed SystemVerilog UVM-Style DV (`dv/sv/`):** **100.0% functional coverage (16/16 bins)** on every seed (`30,545` beats, `1,930` vectors checked, `46,720` SVA checks, **0 errors**).
- **C++17 Verilator Co-Simulation & Code Coverage (`dv/cpp/sim_main.cpp`):** **30,155 cycles**, **24,806 beats**, **1,500 vectors**, **0 mismatches**, **96.0% line / 90.0% branch / 83.0% toggle coverage**.
- **Mutation Bug-Injection Verification (`-DBUG_INJECT_SKIP_LAST`):** Automatically caught by the golden scoreboard (`Expected=16384 Actual=16385`).

## 2. Synthesis, TCL/SDC & PPA Pareto Sweep (`python3 eda/scripts/ppa_sweep.py`)

Synthesized with **Yosys 0.71 TCL (`eda/tcl/synth_ppa.tcl`)** + **ABC NLDM technology mapping** against a 28nm-class CMOS Liberty library (`eda/lib/cmos_stdcells.lib`) and audited against **500 MHz SDC constraints (`eda/constraints/mac_accel_top.sdc`)** via a standalone **TCL sign-off checker (`eda/tcl/ppa_check.tcl`)**:

| Recipe | FIFO Depth | Total Cells | DFFs | Area (µm²) | Logic Levels | ABC STA Delay (ps) | Est. Fmax (MHz) | Setup Slack @ 500 MHz | TCL Sign-Off |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `area` | 4 | 2,606 | 467 | 7,485.8 | 46 | 1,203.3 | 700.1 | +571.7 ps | Depth > 45 |
| `balanced` | 4 | 2,861 | 467 | 7,631.7 | 31 | 941.8 | **857.0** | **+833.2 ps** | **PASS** |
| `area` | 8 | 3,270 | 675 | 10,222.2 | 46 | 1,204.3 | 699.6 | +570.7 ps | Depth > 45 |
| `balanced` | 8 | 3,773 | 675 | 10,506.4 | 33 | 988.8 | **823.9** | **+786.2 ps** | **PASS** |
| `speed` (-D 700ps) | 8 | 3,790 | 675 | 10,533.2 | 33 | 1,083.9 | 764.0 | +691.1 ps | **PASS** |
| `balanced` | 16 | 5,066 | 1,083 | 15,821.8 | 33 | 970.3 | **836.6** | **+804.7 ps** | **PASS** |

- **Key PPA Findings:**
  - Switching `FIFO_DEPTH=8` from `area` to `balanced` cut logic depth **28.3% (`46 → 33` levels)** and NLDM delay **17.9% (`1,204.3 → 988.8 ps`)**, lifting Fmax to **823.9 MHz** for only **+2.8% area**.
  - Over-constraining ABC at `-D 700 ps` (`speed`) increased cell count while degrading fanout-loaded arrival time (`988.8 → 1,083.9 ps`), highlighting real-world timing over-constraint effects.
  - **VCD Switching-Activity Power Analysis (`reports/mac_accel_wave.vcd`):** Analyzed **27,943 VCD timestamps / 218,275 signal toggles** and verified **12.63% multiplier activity reduction** (`3,132 / 24,806` beats) via zero-operand skipping.

## 3. Formal Property Verification (FPV) (`python3 formal/run_formal.py`)

Mathematical formal proofs executed with **Yosys 0.71 (`yosys-smtbmc`) + Microsoft Z3 SMT Solver** (see [`formal/FORMAL_TESTPLAN.md`](./formal/FORMAL_TESTPLAN.md)):

| Target Module | Abstraction Technique | BMC | Unbounded k-Induction (`t=0..∞`) | Cover Witnesses | Solve Time |
| :--- | :--- | :---: | :---: | :---: | :---: |
| `skid_fifo.sv` | `DATA_W=8, DEPTH=4` + **Jasper-Style 2-Packet Symbolic Shadow Queue (`$anyconst`)** | **PASS (20)** | **PROVED (∞)** | **3/3 REACHED** | `2.01s / 0.10s / 0.07s` |
| `mac_pe_pipe.sv` | **Independent Formal Golden Reference Model** (33-bit exact signed MAC + overflow) | **PASS (20)** | **PROVED (∞)** | **3/3 REACHED** | `1.80s / 0.10s / 0.08s` |
| `mac_pe_pipe.sv` *(Mutant)* | Formal Mutation CEX Check (`-DBUG_INJECT_SKIP_LAST`) | **CEX CAUGHT** | — | VCD CEX dumped | `0.06s` |
| `mac_accel_top.sv` | **FIFO Depth Abstraction** (`IN_FIFO_DEPTH=2, OUT_FIFO_DEPTH=2`) | **PASS (16)** | — | **2/2 REACHED** | `3.45s / 0.09s` |

- **Unbounded Proofs (`t = 0 .. ∞`):** Proved FIFO occupancy bounds, pointer-to-occupancy structural invariants, strict 2-packet symbolic data integrity & FIFO ordering, simultaneous push+pop on full, AXI-Stream backpressure stability, bit-exact signed INT8→INT32 MAC equivalence, zero-operand power-skip soundness, and bounded liveness via temporal **k-induction**.
- **Non-Vacuity & Mutation Proof:** Reached **8/8 formal cover witnesses** (generating VCD witness traces) and verified Z3 automatically falsifies `-DBUG_INJECT_SKIP_LAST` in **0.06 s** with a minimal Counterexample (CEX) VCD trace.

## Running Locally

```bash
# Requires Verilator 5.x, Yosys 0.71 + yosys-smtbmc + Z3, tclsh, Python 3, C++17
python3 scripts/run_regression.py   # Lint, 5-seed SV DV, C++17 co-sim + code coverage, mutation test
python3 formal/run_formal.py        # Yosys + Z3 BMC, unbounded k-induction, 8/8 covers & mutation CEX
python3 eda/scripts/ppa_sweep.py    # 7-config Yosys/ABC TCL synthesis, SDC/PPA TCL sign-off & VCD power analysis
```

## Study Guides
- [`docs/LEARN_FORMAL_VERIFICATION_GUIDE.md`](./docs/LEARN_FORMAL_VERIFICATION_GUIDE.md) — FPV, BMC vs. k-Induction, Abstraction Techniques, SVA Temporal Logic & Vacuity guide.
- [`docs/LEARN_ASIC_DV_GUIDE.md`](./docs/LEARN_ASIC_DV_GUIDE.md) — Design Verification, AXI-Stream, UVM, SVA & Coverage guide.
- [`docs/LEARN_PHYSICAL_DESIGN_GUIDE.md`](./docs/LEARN_PHYSICAL_DESIGN_GUIDE.md) — RTL-to-GDSII, STA (Setup/Hold), SDC, TCL, CMOS Power & PPA guide.
