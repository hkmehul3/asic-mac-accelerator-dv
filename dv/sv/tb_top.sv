`timescale 1ns/1ps

import mac_dv_pkg::*;

module tb_top;
    logic               clk;
    logic               rst_n;

    logic               csr_wr_en;
    logic [3:0]         csr_addr;
    logic [31:0]        csr_wdata;
    logic [31:0]        csr_rdata;

    logic               s_axis_tvalid;
    logic               s_axis_tready;
    logic signed [7:0]  s_axis_a;
    logic signed [7:0]  s_axis_b;
    logic               s_axis_tlast;

    logic               m_axis_tvalid;
    logic               m_axis_tready;
    logic signed [31:0] m_axis_result;
    logic               m_axis_overflow;

    // 100 MHz clock (10 ns period)
    initial clk = 1'b0;
    always #5 clk = ~clk;

    mac_accel_top #(
        .IN_FIFO_DEPTH  (8),
        .OUT_FIFO_DEPTH (8)
    ) dut (
        .clk             (clk),
        .rst_n           (rst_n),
        .csr_wr_en       (csr_wr_en),
        .csr_addr        (csr_addr),
        .csr_wdata       (csr_wdata),
        .csr_rdata       (csr_rdata),
        .s_axis_tvalid   (s_axis_tvalid),
        .s_axis_tready   (s_axis_tready),
        .s_axis_a        (s_axis_a),
        .s_axis_b        (s_axis_b),
        .s_axis_tlast    (s_axis_tlast),
        .m_axis_tvalid   (m_axis_tvalid),
        .m_axis_tready   (m_axis_tready),
        .m_axis_result   (m_axis_result),
        .m_axis_overflow (m_axis_overflow)
    );

    // Protocol & microarchitecture assertion checker
    mac_accel_sva #(
        .IN_FIFO_DEPTH  (8),
        .OUT_FIFO_DEPTH (8)
    ) u_sva (
        .clk             (clk),
        .rst_n           (rst_n),
        .soft_clear      (dut.soft_clear_pulse),
        .s_axis_tvalid   (s_axis_tvalid),
        .s_axis_tready   (s_axis_tready),
        .s_axis_a        (s_axis_a),
        .s_axis_b        (s_axis_b),
        .s_axis_tlast    (s_axis_tlast),
        .m_axis_tvalid   (m_axis_tvalid),
        .m_axis_tready   (m_axis_tready),
        .m_axis_result   (m_axis_result),
        .m_axis_overflow (m_axis_overflow),
        .in_fifo_count   (dut.in_fifo_count),
        .out_fifo_count  (dut.out_fifo_count)
    );

    mac_scoreboard sb;
    mac_coverage   cov;

    int unsigned rng_state;
    int          bp_mode; // 0=always ready, 1=random 50%, 2=heavy backpressure 20% ready
    int unsigned sim_cycles;
    bit          monitor_enable;

    // Deterministic Xorshift32 PRNG for reproducible multi-seed regression
    function automatic int unsigned next_rand();
        int unsigned x = rng_state;
        x ^= (x << 13);
        x ^= (x >> 17);
        x ^= (x << 5);
        rng_state = (x == 0) ? 32'hACE1_1234 : x;
        return rng_state;
    endfunction

    function automatic logic signed [7:0] rand_int8();
        int unsigned r = next_rand();
        case (r[3:0])
            4'h0: return 8'sd0;
            4'h1: return -8'sd128;
            4'h2: return 8'sd127;
            4'h3: return -8'sd1;
            4'h4: return 8'sd1;
            default: return byte'(r[11:4]);
        endcase
    endfunction

    // Output backpressure generator & passive input/output monitors
    always @(posedge clk) begin
        sim_cycles <= sim_cycles + 1;
        if (!rst_n) begin
            m_axis_tready <= 1'b0;
        end else begin
            // Passive input monitor -> Golden Reference Model
            if (monitor_enable && s_axis_tvalid && s_axis_tready) begin
                sb.observe_input(s_axis_a, s_axis_b, s_axis_tlast);
                cov.sample_operand(s_axis_a, s_axis_b);
            end

            // Passive output monitor -> Scoreboard checker
            if (monitor_enable && m_axis_tvalid && m_axis_tready) begin
                sb.check_output(m_axis_result, m_axis_overflow);
            end

            // Backpressure driver for next cycle
            case (bp_mode)
                0: m_axis_tready <= 1'b1;
                1: m_axis_tready <= (next_rand() % 2 == 0);
                2: m_axis_tready <= (next_rand() % 5 == 0);
                default: m_axis_tready <= 1'b1;
            endcase
        end
    end

    task automatic apply_reset(int cycles);
        begin
            monitor_enable = 1'b0;
            rst_n          = 1'b0;
            csr_wr_en      = 1'b0;
            csr_addr       = 4'h0;
            csr_wdata      = 32'd0;
            s_axis_tvalid  = 1'b0;
            s_axis_a       = 8'sd0;
            s_axis_b       = 8'sd0;
            s_axis_tlast   = 1'b0;
            repeat (cycles) @(posedge clk);
            #1;
            rst_n          = 1'b1;
            sb.reset_state();
            monitor_enable = 1'b1;
            @(posedge clk);
            #1;
        end
    endtask

    task automatic csr_write(logic [3:0] addr, logic [31:0] data);
        begin
            csr_wr_en = 1'b1;
            csr_addr  = addr;
            csr_wdata = data;
            @(posedge clk);
            #1;
            csr_wr_en = 1'b0;
        end
    endtask

    task automatic csr_read(logic [3:0] addr, output logic [31:0] val);
        begin
            csr_addr = addr;
            #1;
            val = csr_rdata;
        end
    endtask

    task automatic drive_beat(logic signed [7:0] a, logic signed [7:0] b, logic last, int gap_cycles);
        begin
            if (gap_cycles > 0) begin
                s_axis_tvalid = 1'b0;
                repeat (gap_cycles) @(posedge clk);
                #1;
            end
            s_axis_tvalid = 1'b1;
            s_axis_a      = a;
            s_axis_b      = b;
            s_axis_tlast  = last;
            do begin
                @(posedge clk);
                #1;
            end while (!s_axis_tready);
            s_axis_tvalid = 1'b0;
            s_axis_tlast  = 1'b0;
        end
    endtask

    task automatic drain_outputs(int max_wait);
        int waited = 0;
        begin
            bp_mode = 0;
            while (sb.exp_q.size() > 0 && waited < max_wait) begin
                @(posedge clk);
                #1;
                waited++;
            end
            if (sb.exp_q.size() > 0) begin
                $error("[TIMEOUT] %0d expected vector(s) did not drain within %0d cycles!",
                       sb.exp_q.size(), max_wait);
                sb.mismatches++;
            end
        end
    endtask

    task automatic run_random_vectors(int num_vecs, int min_len, int max_len, int regime_id);
        int v, k, vlen, gap;
        logic signed [7:0] a_val, b_val;
        begin
            bp_mode = (regime_id == 3) ? 1 : regime_id;
            cov.sample_regime(regime_id);
            for (v = 0; v < num_vecs; v++) begin
                vlen = min_len + int'(next_rand() % (max_len - min_len + 1));
                cov.sample_vector_len(vlen);
                for (k = 0; k < vlen; k++) begin
                    a_val = rand_int8();
                    b_val = rand_int8();
                    gap   = (regime_id == 3) ? int'(next_rand() % 3) : 0;
                    drive_beat(a_val, b_val, (k == vlen - 1), gap);
                end
            end
            drain_outputs(500);
        end
    endtask

    initial begin
        int seed;
        logic [31:0] rval;
        logic [31:0] active_c, stall_c, zero_c, idle_c;

        seed = 32'h2026_1205;
        void'($value$plusargs("SEED=%d", seed));
        rng_state = (seed == 0) ? 32'h1337_CAFE : seed;

        if ($test$plusargs("TRACE")) begin
            $dumpfile("reports/mac_accel_wave.vcd");
            $dumpvars(0, tb_top);
        end

        sb         = new();
        cov        = new();
        sim_cycles = 0;
        bp_mode    = 0;

        $display("[DV_START] Meta-Style ASIC MAC Accelerator DV | SEED=%0d", seed);
        apply_reset(4);

        // Test 1: CSR Scratch Register & Default Control Verification
        csr_write(4'h6, 32'hCAFE_BABE);
        csr_read(4'h6, rval);
        if (rval !== 32'hCAFE_BABE) begin
            $error("[CSR_FAIL] Scratch readback mismatch: got 0x%08x", rval);
            sb.mismatches++;
        end

        // Test 2: Directed Corner Cases (INT8_MIN * INT8_MIN = +16384, zero-skip, single-beat)
        bp_mode = 0;
        cov.sample_regime(0);
        cov.sample_vector_len(1);
        drive_beat(-8'sd128, -8'sd128, 1'b1, 0);
        drive_beat(8'sd0, 8'sd127, 1'b1, 0);
        drive_beat(8'sd127, -8'sd128, 1'b1, 0);
        drive_beat(-8'sd127, 8'sd127, 1'b1, 0);
        drive_beat(8'sd127, 8'sd127, 1'b1, 0);
        drain_outputs(100);

        // Test 3: Constrained-Random Sweep across all length & backpressure regimes
        run_random_vectors(80,  1,  4, 0); // No backpressure, short vectors
        run_random_vectors(100, 2, 16, 1); // Random 50% backpressure, medium vectors
        run_random_vectors(80,  5, 32, 2); // Heavy 80% backpressure (fills FIFOs)
        run_random_vectors(80, 17, 64, 3); // Input bubbles + long vectors

        // Test 4: CSR Soft-Clear mid-vector (partial accumulation flush & clean recovery)
        bp_mode = 0;
        drive_beat(8'sd50, 8'sd50, 1'b0, 0);
        drive_beat(8'sd25, 8'sd25, 1'b0, 0);
        @(posedge clk); #1;
        monitor_enable = 1'b0;
        csr_write(4'h0, 32'h0000_0003); // enable=1, soft_clear=1
        sb.reset_state();
        cov.bin_csr_soft_clear++;
        @(posedge clk); #1;
        monitor_enable = 1'b1;
        drive_beat(8'sd12, 8'sd10, 1'b1, 0);
        drain_outputs(100);

        // Test 5: Mid-Stream Hard Reset Recovery
        bp_mode = 2;
        drive_beat(8'sd99, 8'sd99, 1'b0, 0);
        drive_beat(-8'sd40, 8'sd30, 1'b0, 0);
        cov.bin_mid_stream_rst++;
        apply_reset(3);
        run_random_vectors(40, 1, 16, 1);

        // Read Green Accelerator Performance Counters
        csr_read(4'h2, active_c);
        csr_read(4'h3, stall_c);
        csr_read(4'h4, zero_c);
        csr_read(4'h5, idle_c);

        cov.report();
        $display("[PERF_CSR] active_cycles=%0d stall_cycles=%0d zero_skip_cycles=%0d idle_cycles=%0d",
                 active_c, stall_c, zero_c, idle_c);
        $display("[DV_SUMMARY] beats=%0d vectors_checked=%0d sb_mismatches=%0d sva_checks=%0d sva_errors=%0d",
                 sb.beats_observed, sb.vectors_checked, sb.mismatches, u_sva.sva_checks_passed, u_sva.sva_errors);

        if (sb.mismatches != 0 || u_sva.sva_errors != 0 || cov.coverage_pct() < 100.0) begin
            $display("[DV_RESULT] FAIL");
            $fatal(1, "Verification failed!");
        end else begin
            $display("[DV_RESULT] PASS");
            $finish;
        end
    end
endmodule
