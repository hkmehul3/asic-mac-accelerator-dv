`timescale 1ns/1ps

// UVM-style SystemVerilog Design Verification package containing:
// - Transaction item (mac_txn)
// - Bit-accurate Golden Reference Model + Scoreboard (mac_scoreboard)
// - Functional Coverage Collector across operand, vector-length, stall, and control bins (mac_coverage)
package mac_dv_pkg;

    typedef struct {
        logic signed [31:0] expected_result;
        logic               expected_overflow;
        int                 vector_len;
    } expected_pkt_t;

    class mac_txn;
        logic signed [7:0] a;
        logic signed [7:0] b;
        logic              last;
        int                valid_gap;

        function new(
            logic signed [7:0] a_in = 8'sd0,
            logic signed [7:0] b_in = 8'sd0,
            logic              last_in = 1'b0,
            int                gap_in = 0
        );
            this.a         = a_in;
            this.b         = b_in;
            this.last      = last_in;
            this.valid_gap = gap_in;
        endfunction
    endclass

    class mac_scoreboard;
        expected_pkt_t exp_q[$];
        longint        acc_model;
        bit            ovf_model;
        int            cur_vec_len;

        int unsigned   beats_observed;
        int unsigned   vectors_expected;
        int unsigned   vectors_checked;
        int unsigned   mismatches;

        function new();
            reset_state();
            beats_observed   = 0;
            vectors_expected = 0;
            vectors_checked  = 0;
            mismatches       = 0;
        endfunction

        function void reset_state();
            exp_q.delete();
            acc_model   = 64'sd0;
            ovf_model   = 1'b0;
            cur_vec_len = 0;
        endfunction

        // Golden Reference Model step on every accepted input handshake (s_axis_tvalid && s_axis_tready)
        function void observe_input(logic signed [7:0] a, logic signed [7:0] b, logic last);
            longint prod;
            longint next_sum;
            longint signed32_max = 64'sd2147483647;
            longint signed32_min = -64'sd2147483648;

            beats_observed++;
            cur_vec_len++;

            prod     = longint'(a) * longint'(b);
            next_sum = acc_model + prod;

            if (next_sum > signed32_max || next_sum < signed32_min) begin
                ovf_model = 1'b1;
            end
            // Wrap to 32-bit two's complement to match RTL datapath
            acc_model = longint'(int'(next_sum[31:0]));

            if (last) begin
                expected_pkt_t pkt;
                pkt.expected_result   = acc_model[31:0];
                pkt.expected_overflow = ovf_model;
                pkt.vector_len        = cur_vec_len;
                exp_q.push_back(pkt);
                vectors_expected++;
                acc_model   = 64'sd0;
                ovf_model   = 1'b0;
                cur_vec_len = 0;
            end
        endfunction

        // Scoreboard comparison on every accepted output handshake (m_axis_tvalid && m_axis_tready)
        function void check_output(logic signed [31:0] actual_result, logic actual_overflow);
            expected_pkt_t exp;
            if (exp_q.size() == 0) begin
                $error("[SB_FAIL] Unexpected output result=%0d ovf=%0b when expected queue is empty!",
                       actual_result, actual_overflow);
                mismatches++;
                return;
            end

            exp = exp_q.pop_front();
            vectors_checked++;

            if (actual_result !== exp.expected_result || actual_overflow !== exp.expected_overflow) begin
                $error("[SB_FAIL] Vector #%0d (len=%0d) mismatch! Expected=(res=%0d, ovf=%0b) Actual=(res=%0d, ovf=%0b)",
                       vectors_checked, exp.vector_len,
                       exp.expected_result, exp.expected_overflow,
                       actual_result, actual_overflow);
                mismatches++;
            end
        endfunction
    endclass

    class mac_coverage;
        // 6 Operand sign & corner bins
        int unsigned bin_pos_pos;
        int unsigned bin_pos_neg;
        int unsigned bin_neg_pos;
        int unsigned bin_neg_neg;
        int unsigned bin_zero_skip;
        int unsigned bin_int8_min_sq;

        // 4 Vector length bins
        int unsigned bin_len_1;
        int unsigned bin_len_2_4;
        int unsigned bin_len_5_16;
        int unsigned bin_len_17_64;

        // 4 Backpressure & traffic regime bins
        int unsigned bin_no_stall;
        int unsigned bin_rand_stall;
        int unsigned bin_heavy_bp;
        int unsigned bin_input_bubble;

        // 2 Control / Reset corner bins
        int unsigned bin_csr_soft_clear;
        int unsigned bin_mid_stream_rst;

        function void sample_operand(logic signed [7:0] a, logic signed [7:0] b);
            if (a == 8'sd0 || b == 8'sd0) begin
                bin_zero_skip++;
            end else if (a == -8'sd128 && b == -8'sd128) begin
                bin_int8_min_sq++;
                bin_neg_neg++;
            end else if (a > 0 && b > 0) begin
                bin_pos_pos++;
            end else if (a > 0 && b < 0) begin
                bin_pos_neg++;
            end else if (a < 0 && b > 0) begin
                bin_neg_pos++;
            end else begin
                bin_neg_neg++;
            end
        endfunction

        function void sample_vector_len(int vlen);
            if (vlen == 1)                bin_len_1++;
            else if (vlen <= 4)           bin_len_2_4++;
            else if (vlen <= 16)          bin_len_5_16++;
            else                          bin_len_17_64++;
        endfunction

        function void sample_regime(int regime_id);
            case (regime_id)
                0: bin_no_stall++;
                1: bin_rand_stall++;
                2: bin_heavy_bp++;
                3: bin_input_bubble++;
                default: ;
            endcase
        endfunction

        function real coverage_pct();
            int hit = 0;
            int total = 16;
            if (bin_pos_pos > 0)        hit++;
            if (bin_pos_neg > 0)        hit++;
            if (bin_neg_pos > 0)        hit++;
            if (bin_neg_neg > 0)        hit++;
            if (bin_zero_skip > 0)      hit++;
            if (bin_int8_min_sq > 0)    hit++;
            if (bin_len_1 > 0)          hit++;
            if (bin_len_2_4 > 0)        hit++;
            if (bin_len_5_16 > 0)       hit++;
            if (bin_len_17_64 > 0)      hit++;
            if (bin_no_stall > 0)       hit++;
            if (bin_rand_stall > 0)     hit++;
            if (bin_heavy_bp > 0)       hit++;
            if (bin_input_bubble > 0)   hit++;
            if (bin_csr_soft_clear > 0) hit++;
            if (bin_mid_stream_rst > 0) hit++;
            return (100.0 * real'(hit)) / real'(total);
        endfunction

        function void report();
            $display("================ FUNCTIONAL COVERAGE REPORT ================");
            $display("  Operands : pos*pos=%0d pos*neg=%0d neg*pos=%0d neg*neg=%0d zero=%0d min8^2=%0d",
                     bin_pos_pos, bin_pos_neg, bin_neg_pos, bin_neg_neg, bin_zero_skip, bin_int8_min_sq);
            $display("  VecLens  : len1=%0d len2_4=%0d len5_16=%0d len17_64=%0d",
                     bin_len_1, bin_len_2_4, bin_len_5_16, bin_len_17_64);
            $display("  Regimes  : no_stall=%0d rand_stall=%0d heavy_bp=%0d bubble=%0d",
                     bin_no_stall, bin_rand_stall, bin_heavy_bp, bin_input_bubble);
            $display("  Corners  : csr_soft_clear=%0d mid_stream_rst=%0d",
                     bin_csr_soft_clear, bin_mid_stream_rst);
            $display("  TOTAL FUNCTIONAL COVERAGE: %0.2f%% (16/16 bins target)", coverage_pct());
            $display("============================================================");
        endfunction
    endclass

endpackage
