# Harseet's Hands-On ASIC Physical Design, Synthesis, STA, SDC & TCL Guide

Every concept below maps directly to your synthesized **`mac_accel_top.sv`** PPA flow (`eda/`) AND to what Meta Infrastructure ASIC Physical Design interviewers test.

---

## 1. The RTL-to-GDSII Physical Design Flow (Know the Exact Order!)
1. **RTL Synthesis (`eda/tcl/synth_ppa.tcl`):** Translates SystemVerilog RTL -> generic gates -> technology-mapped standard cells (`DFF_X1`, `NAND2_X1`, `AOI21_X1`, `MUX2_X1`) constrained by **Liberty (`.lib`)** timing/area models and **SDC (`.sdc`)** timing constraints.
2. **Floorplanning:** Sets die/core dimensions, aspect ratio, utilization target (~60–70%), macro/SRAM placement, I/O pin placement, and power grid (VDD/VSS rings & stripes).
3. **Placement:** Places standard cells to minimize wirelength (HPWL) and routing congestion (notice how your **KubeOpt** OR-Tools CP-SAT constraint solver is the exact mathematical cousin of legalization & congestion-aware placement!).
4. **Clock Tree Synthesis (CTS):** Builds a balanced H-tree / multisource clock network to distribute `clk` to all `675` DFFs with minimal **clock skew** and **insertion delay**.
5. **Routing (Global + Detailed):** Connects nets across metal layers (M1–M10) avoiding shorts, crosstalk, and DRC spacing violations.
6. **Physical Verification & Sign-Off:**
   - **STA (Static Timing Analysis):** Setup & hold closure across **MCMM** (Multi-Corner Multi-Mode: SS/FF/TT process, voltage, temperature corners).
   - **DRC / LVS / IR-Drop / EM:** Design Rule Check, Layout vs. Schematic, dynamic voltage drop, electromigration.

---

## 2. Static Timing Analysis (STA): Setup vs. Hold Equations (#1 Interview Question!)
Consider a launch flip-flop (`FF1`) driving combinational logic into a capture flip-flop (`FF2`):

- **Setup Constraint (Max Delay — limits Fmax):**
  $$T_{\text{clk\_to\_q}} + T_{\text{comb\_max}} + T_{\text{setup}} \le T_{\text{period}} + T_{\text{skew}} - T_{\text{uncertainty}}$$
  - **Fix setup violations:** Upsize cells on critical path (lower resistance), swap to **LVT** (Low-Vt, faster but leakier) cells, restructure/pipeline logic, reduce fanout/wirelength, or use useful skew.
  - **In your project (`eda/tcl/ppa_check.tcl`):** At 500 MHz (`2,000 ps` period, `120 ps` uncertainty), your `balanced` depth-8 synthesis achieves `70 ps (clk-Q) + 988.8 ps (ABC NLDM comb) + 35 ps (setup) = 1,093.8 ps`, leaving **`+786.2 ps` positive setup slack (`823.9 MHz` Fmax)**!

- **Hold Constraint (Min Delay — independent of clock frequency!):**
  $$T_{\text{clk\_to\_q\_min}} + T_{\text{comb\_min}} \ge T_{\text{hold}} + T_{\text{skew}} + T_{\text{uncertainty}}$$
  - **CRITICAL TRAP:** Slowing down the clock frequency **DOES NOT FIX** a hold violation (a hold failure breaks silicon at *every* frequency)!
  - **Fix hold violations:** Insert delay buffers on the fast data path (after CTS, when real clock skew is known), downsize launch cells, or swap to **HVT** cells.

---

## 3. CMOS Power Equations & "Green" Data Center Accelerators (Device Physics!)
Total chip power has two components:
$$P_{\text{total}} = P_{\text{dynamic}} + P_{\text{static}} = \alpha C V_{DD}^2 f + I_{\text{leak}} V_{DD}$$
- **Dynamic Power ($\alpha C V_{DD}^2 f$):** Driven by switching activity factor ($\alpha$), load capacitance ($C$), supply voltage squared ($V_{DD}^2$), and frequency ($f$).
  - **How you reduced it in `mac_pe_pipe.sv`:** **Zero-operand skipping** detects `in_a == 0 || in_b == 0` and suppresses redundant multiplier switching across **12.63% of beats (`3,132 / 24,806`)**!
  - Other industry techniques: **Integrated Clock Gating (ICG)** cells, **DVFS** (voltage scaling gives quadratic savings!), lowering capacitance via shorter placement wirelength.
- **Static / Leakage Power ($I_{\text{leak}} V_{DD}$):** Subthreshold leakage ($I_{\text{leak}} \propto e^{-V_t / nV_T}$) grows exponentially as $V_t$ drops or temperature rises.
  - **How PD engineers control it:** Use **HVT** (High-Vt) cells on non-critical paths with positive slack, reserve **LVT/ULVT** strictly for critical timing paths, and use **power gating (MTCMOS sleep transistors)** for idle blocks.

---

## 4. What Your PPA Pareto Sweep Proved (Great Meta Interview Talking Point!)
When asked *"Tell me about a PPA trade-off you ran"*, quote your real Yosys/ABC data (`reports/ppa_sweep_report.json`):
1. **Recipe trade-off (`FIFO_DEPTH=8`):** Switching from `area` (`share -aggressive` + relaxed delay) to `balanced` (`&nf -D 1500`) cut logic depth **28.3% (`46 → 33` levels)** and NLDM delay **17.9% (`1,204.3 → 988.8 ps`, Fmax `699.6 → 823.9 MHz`)** for only **+2.8% area (`10,222 → 10,506 µm²`)**!
2. **Over-constraining trap (`speed` at `-D 700 ps`):** Setting an unrealistically tight ABC delay target (`700 ps`) increased cell count (`3,773 → 3,790`) and actually *worsened* fanout-loaded arrival time (`988.8 → 1,083.9 ps`)—proving why physical design recipes must be tuned carefully rather than blindly over-constrained!
3. **Microarchitecture PPA (`FIFO_DEPTH` 4 vs. 8 vs. 16):** Area scaled from `7,632 µm²` (`467` DFFs) -> `10,506 µm²` (`675` DFFs) -> `15,822 µm²` (`1,083` DFFs) with sequential area growing `36.7% → 41.1%`, while timing stayed above `820 MHz`.

---

## 5. TCL & SDC Essentials You Can Write on a Whiteboard
- **SDC commands in `eda/constraints/mac_accel_top.sdc`:**
  - `create_clock -name core_clk -period 2.000 [get_ports clk]`
  - `set_clock_uncertainty -setup 0.120 [get_clocks core_clk]`
  - `set_input_delay` / `set_output_delay` (models external chip-to-chip arrival/capture budgets)
  - `set_false_path -from [get_ports rst_n]`
  - `set_max_fanout 16`, `set_max_transition 0.180`, `set_load 15.0`
- **TCL idioms in `eda/tcl/synth_ppa.tcl` & `eda/tcl/ppa_check.tcl`:**
  - Variables: `set x 10`, `$x`, `$::env(FIFO_DEPTH)`
  - Math: `[expr {70.0 + $abc_delay_ps + 35.0}]`
  - Lists/args: `[lindex $argv 0]`, `foreach`
  - Procedures: `proc read_file {path} { ... }` (and note `yosys proc` inside Yosys TCL to avoid collision with TCL's built-in `proc`!)
  - Regex parsing: `regexp -line {^\s*([0-9]+)\s+[0-9.]+\s+cells\M} $stat_txt -> c`
