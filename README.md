# ASIC AI MAC Accelerator — SystemVerilog RTL & Design Verification Suite

A complete **SystemVerilog RTL + UVM-style Design Verification + C++17 Verilator Co-Simulation + Python Regression & Coverage** project verifying a pipelined **INT8×INT8 → INT32 AI Multiply-Accumulate (MAC) Data Center Accelerator IP** with AXI-Stream ready/valid handshakes, decoupling FIFOs, green zero-operand skipping telemetry, and CSR registers.

## Architecture Under Verification

```text
                    +-------------------------------------------------------+
 s_axis (INT8 a,b,  |                    mac_accel_top                      | m_axis (INT32 result,
         tlast)     |  +-----------+    +-------------+    +------------+   |         overflow)
 ------------------>|->| skid_fifo |--->| mac_pe_pipe |--->| skid_fifo  |---|-->
  ready / valid     |  | (depth 8) |    | (3-stage    |    | (depth 8)  |   |  ready / valid
                    |  +-----------+    |  INT8->32)  |    +------------+   |
                    |                   +------+------+                     |
  CSR Bus (0x0-0x6) |  [CTRL, STATUS, PERF_ACTIVE/STALL/ZERO/IDLE, SCRATCH] |
 <----------------->|                                                       |
                    +-------------------------------------------------------+
                                               ▲
                                    [mac_accel_sva.sv Checker]
                        (AXI-Stream stability, FIFO bounds, reset invariants)
```

## Verification Methodology

1. **Zero-Warning RTL Lint:** `verilator --lint-only -Wall` across `skid_fifo.sv`, `mac_pe_pipe.sv`, and `mac_accel_top.sv`.
2. **UVM-Style SystemVerilog Class-Based Testbench (`dv/sv/`):**
   - `mac_txn`: Transaction item with operands, `last`, and inter-beat bubbles.
   - `mac_scoreboard`: Bit-accurate **Golden Reference Model** predicting exact INT32 two's-complement sums + signed overflow flags across arbitrary vector lengths (`1..64`) and backpressure stalls.
   - `mac_coverage`: **16-bin Functional Coverage Collector** spanning operand sign/corner quadrants (`pos*pos`, `pos*neg`, `neg*pos`, `neg*neg`, `zero_skip`, `INT8_MIN^2`), vector lengths (`1`, `2..4`, `5..16`, `17..64`), backpressure regimes (`no_stall`, `rand_stall`, `heavy_bp`, `input_bubble`), and control corners (`csr_soft_clear`, `mid_stream_rst`).
   - `mac_accel_sva.sv`: Protocol & microarchitecture assertion checker verifying AXI-Stream `valid && !ready` payload stability, FIFO occupancy bounds, and reset recovery.
3. **C++17 Verilator Co-Simulation + Code Coverage (`dv/cpp/sim_main.cpp`):**
   - Drives **1,500 randomized vectors (~30,000+ cycles)** with deliberate 30-cycle FIFO-saturation backpressure bursts, full CSR register decode verification, VCD waveform dumping, and Verilator line/toggle/branch/expression code coverage (`verilator_coverage`).
4. **Mutation / Bug-Injection Self-Verification:**
   - Recompiles RTL with `-DBUG_INJECT_SKIP_LAST` (injects a `+1` arithmetic fault on vector emit) and proves the DV scoreboard automatically fails and pinpoints the exact mismatched vector (`[SB_FAIL] Vector #1 mismatch! Expected=16384 Actual=16385`).

## Running Locally

```bash
# Requires Verilator 5.x + Python 3 + C++17 compiler
python3 scripts/run_regression.py
```

Outputs a structured report to `reports/regression_summary.json`, annotated coverage under `reports/coverage_annotated/`, and VCD waveforms under `reports/mac_accel_wave.vcd`.

See [`docs/LEARN_ASIC_DV_GUIDE.md`](./docs/LEARN_ASIC_DV_GUIDE.md) for a concise Design Verification & UVM technical walkthrough of every module in this repository.
