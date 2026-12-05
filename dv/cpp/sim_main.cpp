#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <iostream>
#include <random>
#include <string>

#include "Vmac_accel_top.h"
#include "verilated.h"
#include "verilated_cov.h"
#include "verilated_vcd_c.h"

struct ExpectedResult {
    int32_t value;
    bool overflow;
    int len;
};

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    uint32_t seed = 20261205;
    int target_vectors = 1500;
    bool enable_trace = false;
    std::string cov_path = "reports/verilator_coverage.dat";

    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--seed" && i + 1 < argc) {
            seed = static_cast<uint32_t>(std::stoul(argv[++i]));
        } else if (arg == "--vectors" && i + 1 < argc) {
            target_vectors = std::stoi(argv[++i]);
        } else if (arg == "--trace") {
            enable_trace = true;
        } else if (arg == "--cov" && i + 1 < argc) {
            cov_path = argv[++i];
        }
    }

    auto* dut = new Vmac_accel_top;
    VerilatedVcdC* tfp = nullptr;
    if (enable_trace) {
        Verilated::traceEverOn(true);
        tfp = new VerilatedVcdC;
        dut->trace(tfp, 99);
        tfp->open("reports/cpp_cosim_wave.vcd");
    }

    uint64_t sim_time = 0;
    auto tick = [&]() {
        dut->clk = 0;
        dut->eval();
        if (tfp) tfp->dump(sim_time++);
        dut->clk = 1;
        dut->eval();
        if (tfp) tfp->dump(sim_time++);
    };

    // Reset sequence
    dut->rst_n = 0;
    dut->csr_wr_en = 0;
    dut->csr_addr = 0;
    dut->csr_wdata = 0;
    dut->s_axis_tvalid = 0;
    dut->s_axis_a = 0;
    dut->s_axis_b = 0;
    dut->s_axis_tlast = 0;
    dut->m_axis_tready = 0;
    for (int i = 0; i < 4; ++i) tick();
    dut->rst_n = 1;
    tick();

    // Verify CSR Scratch R/W from C++ host driver
    dut->csr_wr_en = 1;
    dut->csr_addr = 0x6;
    dut->csr_wdata = 0x1234ABCD;
    tick();
    dut->csr_wr_en = 0;
    dut->eval();
    if (dut->csr_rdata != 0x1234ABCD) {
        std::cerr << "[CPP_DV_FAIL] CSR scratch mismatch: 0x" << std::hex << dut->csr_rdata << "\n";
        return 1;
    }

    std::mt19937 rng(seed);
    std::uniform_int_distribution<int> len_dist(1, 32);
    std::uniform_int_distribution<int> val_dist(-128, 127);
    std::uniform_int_distribution<int> corner_dist(0, 15);
    std::uniform_int_distribution<int> prob_dist(0, 99);

    auto pick_int8 = [&]() -> int8_t {
        int c = corner_dist(rng);
        if (c == 0) return 0;
        if (c == 1) return -128;
        if (c == 2) return 127;
        return static_cast<int8_t>(val_dist(rng));
    };

    std::deque<ExpectedResult> exp_q;
    int64_t acc = 0;
    bool ovf = false;
    int cur_len = 0;
    int vectors_sent = 0;
    int vectors_checked = 0;
    int beats_sent = 0;
    int mismatches = 0;

    int remaining_in_vec = len_dist(rng);
    bool driving = false;
    int8_t cur_a = 0, cur_b = 0;
    bool cur_last = false;

    uint64_t cycles = 0;
    const uint64_t max_cycles = 250000;

    while ((vectors_sent < target_vectors || !exp_q.empty()) && cycles < max_cycles) {
        // Prepare next stimulus beat if not currently holding a stalled beat
        if (!driving && vectors_sent < target_vectors) {
            if (prob_dist(rng) < 82) {
                cur_a = pick_int8();
                cur_b = pick_int8();
                cur_last = (remaining_in_vec == 1);
                driving = true;
            }
        }

        dut->s_axis_tvalid = driving ? 1 : 0;
        dut->s_axis_a = static_cast<uint8_t>(cur_a);
        dut->s_axis_b = static_cast<uint8_t>(cur_b);
        dut->s_axis_tlast = cur_last ? 1 : 0;

        // Randomized downstream backpressure (including deliberate burst stalls to exercise FIFO-full backpressure)
        if (vectors_sent >= target_vectors) {
            dut->m_axis_tready = 1;
        } else if ((cycles % 400) < 30) {
            // 30-cycle downstream stall burst to saturate output FIFO and exercise pipeline backpressure
            dut->m_axis_tready = 0;
        } else {
            dut->m_axis_tready = (prob_dist(rng) < 65) ? 1 : 0;
        }

        // Evaluate combinational ready/valid before rising clock edge
        dut->clk = 0;
        dut->eval();
        if (tfp) tfp->dump(sim_time++);

        bool in_fire = dut->s_axis_tvalid && dut->s_axis_tready;
        bool out_fire = dut->m_axis_tvalid && dut->m_axis_tready;
        int32_t sampled_res = static_cast<int32_t>(dut->m_axis_result);
        bool sampled_ovf = (dut->m_axis_overflow != 0);

        dut->clk = 1;
        dut->eval();
        if (tfp) tfp->dump(sim_time++);
        cycles++;

        if (in_fire) {
            beats_sent++;
            cur_len++;
            int64_t prod = static_cast<int64_t>(cur_a) * static_cast<int64_t>(cur_b);
            int64_t next_sum = acc + prod;
            if (next_sum > INT32_MAX || next_sum < INT32_MIN) {
                ovf = true;
            }
            acc = static_cast<int32_t>(next_sum);

            if (cur_last) {
                exp_q.push_back({static_cast<int32_t>(acc), ovf, cur_len});
                acc = 0;
                ovf = false;
                cur_len = 0;
                vectors_sent++;
                remaining_in_vec = len_dist(rng);
            } else {
                remaining_in_vec--;
            }
            driving = false;
        }

        if (out_fire) {
            if (exp_q.empty()) {
                std::cerr << "[CPP_SB_FAIL] Unexpected output=" << sampled_res << " on cycle " << cycles << "\n";
                mismatches++;
            } else {
                ExpectedResult exp = exp_q.front();
                exp_q.pop_front();
                vectors_checked++;
                if (sampled_res != exp.value || sampled_ovf != exp.overflow) {
                    std::cerr << "[CPP_SB_FAIL] Vector #" << vectors_checked << " (len=" << exp.len
                              << ") exp=(" << exp.value << "," << exp.overflow
                              << ") got=(" << sampled_res << "," << sampled_ovf << ")\n";
                    mismatches++;
                }
            }
        }
    }

    if (!exp_q.empty()) {
        std::cerr << "[CPP_DV_FAIL] Timeout with " << exp_q.size() << " undrained vectors!\n";
        mismatches++;
    }

    // Exercise CSR readback across all registers + soft-clear + W1C status + default decode
    auto read_csr = [&](uint8_t addr) -> uint32_t {
        dut->csr_addr = addr;
        dut->eval();
        return dut->csr_rdata;
    };
    uint32_t ctrl_r   = read_csr(0x0);
    uint32_t status_r = read_csr(0x1);
    uint32_t active_c = read_csr(0x2);
    uint32_t stall_c  = read_csr(0x3);
    uint32_t zero_c   = read_csr(0x4);
    uint32_t idle_c   = read_csr(0x5);
    uint32_t bad_r    = read_csr(0xF);
    if ((ctrl_r & 1U) != 1U || bad_r != 0xDEADBEEFU) {
        std::cerr << "[CPP_DV_FAIL] CSR decode mismatch!\n";
        mismatches++;
    }
    (void)status_r;

    // Exercise CSR W1C status + soft_clear + disable/re-enable
    dut->csr_wr_en = 1;
    dut->csr_addr = 0x1;
    dut->csr_wdata = 0x1;
    tick();
    dut->csr_addr = 0x0;
    dut->csr_wdata = 0x2; // disable + soft_clear
    tick();
    dut->csr_wdata = 0x1; // re-enable
    tick();
    dut->csr_wr_en = 0;
    tick();

    VerilatedCov::write(cov_path.c_str());

    std::cout << "[CPP_COSIM] cycles=" << cycles
              << " beats=" << beats_sent
              << " vectors_checked=" << vectors_checked
              << " mismatches=" << mismatches
              << " active=" << active_c
              << " stall=" << stall_c
              << " zero_skip=" << zero_c
              << " idle=" << idle_c << "\n";

    if (tfp) {
        tfp->close();
        delete tfp;
    }
    delete dut;

    if (mismatches != 0) {
        std::cout << "[CPP_DV_RESULT] FAIL\n";
        return 1;
    }
    std::cout << "[CPP_DV_RESULT] PASS\n";
    return 0;
}
