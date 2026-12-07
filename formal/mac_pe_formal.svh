// =============================================================================
// Formal Property Verification (FPV) Suite for mac_pe_pipe.sv
// =============================================================================
// Proves mathematically across ALL INT8 operand streams & backpressure patterns:
//   1. Exact 32-bit signed MAC arithmetic equivalence against golden reference model
//   2. Exact signed INT32 overflow detection equivalence
//   3. Zero-operand power-skipping soundness (never corrupts non-zero products)
//   4. AXI-Stream backpressure stability & stall freeze invariants
//   5. Bounded liveness (forward progress within 1 cycle of non-stalled last beat)
//   6. Mutation sensitivity: -DBUG_INJECT_SKIP_LAST triggers automatic Z3 CEX
// =============================================================================
reg f_past_valid = 1'b0;
always @(posedge clk) f_past_valid <= 1'b1;

initial assume (!rst_n);

// Independent Formal Golden Reference Model
reg               ref_s1_valid;
reg signed [15:0] ref_s1_prod;
reg               ref_s1_last;
reg signed [31:0] ref_acc;
reg               ref_acc_ovf;
reg               ref_out_valid;
reg signed [31:0] ref_out_result;
reg               ref_out_ovf;
reg [3:0]         ref_vec_beats;
reg               ref_saw_multi_beat_emit;
reg               ref_saw_stall;
reg               ref_saw_zero_skip;

wire ref_out_blocked = ref_out_valid && !out_ready;
wire ref_pipe_stall  = ref_s1_valid && ref_s1_last && ref_out_blocked;
wire ref_in_ready    = enable && !ref_pipe_stall;

wire signed [32:0] ref_prod_ext = {{17{ref_s1_prod[15]}}, ref_s1_prod};
wire signed [32:0] ref_acc_ext  = {ref_acc[31], ref_acc};
wire signed [32:0] ref_sum_ext  = ref_acc_ext + ref_prod_ext;
wire               ref_step_ovf = (ref_sum_ext[32] != ref_sum_ext[31]);

always @(posedge clk) begin
    if (!rst_n || clear_acc) begin
        ref_s1_valid            <= 1'b0;
        ref_s1_prod             <= 16'sd0;
        ref_s1_last             <= 1'b0;
        ref_acc                 <= 32'sd0;
        ref_acc_ovf             <= 1'b0;
        ref_out_valid           <= 1'b0;
        ref_out_result          <= 32'sd0;
        ref_out_ovf             <= 1'b0;
        ref_vec_beats           <= 4'd0;
        ref_saw_multi_beat_emit <= 1'b0;
        ref_saw_stall           <= 1'b0;
        ref_saw_zero_skip       <= 1'b0;
    end else begin
        if (ref_out_valid && out_ready) begin
            ref_out_valid <= 1'b0;
        end
        if (ref_s1_valid && !ref_pipe_stall) begin
            if (ref_s1_last) begin
                ref_out_valid  <= 1'b1;
                ref_out_result <= ref_sum_ext[31:0];
                ref_out_ovf    <= ref_acc_ovf | ref_step_ovf;
                ref_acc        <= 32'sd0;
                ref_acc_ovf    <= 1'b0;
                if (ref_vec_beats >= 4'd2 && ref_sum_ext[31:0] != 32'sd0) begin
                    ref_saw_multi_beat_emit <= 1'b1;
                end
                ref_vec_beats <= 4'd0;
            end else begin
                ref_acc       <= ref_sum_ext[31:0];
                ref_acc_ovf   <= ref_acc_ovf | ref_step_ovf;
                ref_vec_beats <= (ref_vec_beats == 4'hF) ? 4'hF : (ref_vec_beats + 4'd1);
            end
        end
        if (!ref_pipe_stall) begin
            if (in_valid && ref_in_ready) begin
                ref_s1_valid <= 1'b1;
                ref_s1_last  <= in_last;
                // Pure arithmetic multiply independent of DUT zero-skip logic
                ref_s1_prod  <= $signed(in_a) * $signed(in_b);
            end else begin
                ref_s1_valid <= 1'b0;
                ref_s1_last  <= 1'b0;
            end
        end
        if (ref_pipe_stall) begin
            ref_saw_stall <= 1'b1;
        end
        if (zero_skip_pulse) begin
            ref_saw_zero_skip <= 1'b1;
        end
    end
end

always @(posedge clk) begin
    if (f_past_valid) begin
        // P1: Full inductive state & arithmetic equivalence to golden reference model
        assert (s1_valid      == ref_s1_valid);
        assert (s1_last       == ref_s1_last);
        if (ref_s1_valid) begin
            assert (s1_prod   == ref_s1_prod);
        end
        assert (acc_reg       == ref_acc);
        assert (acc_ovf_reg   == ref_acc_ovf);
        assert (in_ready      == ref_in_ready);
        assert (out_valid     == ref_out_valid);
        if (out_valid) begin
            assert (out_result   == ref_out_result);
            assert (out_overflow == ref_out_ovf);
        end

        // P2: Zero-operand power-skipping soundness
        if (s1_valid && s1_zero_skip) begin
            assert (s1_prod == 16'sd0);
        end
        if (zero_skip_pulse) begin
            assert (s1_valid && (s1_prod == 16'sd0) && !pipe_stall);
        end

        // P3: Stall & backpressure consistency
        if (pipe_stall) begin
            assert (!in_ready);
            assert (stall_pulse);
        end

        // P4: Reset / clear_acc clears all pipeline registers cleanly
        if ($past(!rst_n || clear_acc)) begin
            assert (!out_valid);
            assert (!s1_valid);
            assert (acc_reg == 32'sd0);
            assert (!acc_ovf_reg);
        end

        // P5: AXI-Stream output stability under downstream backpressure
        if ($past(rst_n && !clear_acc && out_valid && !out_ready)) begin
            assert (out_valid);
            assert (out_result   == $past(out_result));
            assert (out_overflow == $past(out_overflow));
        end

        // P6: Pipeline stall preserves Stage 1 beat without loss/corruption
        if ($past(rst_n && !clear_acc && pipe_stall)) begin
            assert (s1_valid == $past(s1_valid));
            assert (s1_prod  == $past(s1_prod));
            assert (s1_last  == $past(s1_last));
        end

        // P7: Bounded liveness (forward progress on unblocked last beat)
        if ($past(rst_n && !clear_acc && s1_valid && s1_last && !pipe_stall)) begin
            assert (out_valid);
        end

        // Non-Vacuity Cover Witnesses
        cover (rst_n && !clear_acc && ref_saw_multi_beat_emit && out_valid && out_ready);
        cover (rst_n && !clear_acc && ref_saw_stall && out_valid && out_ready);
        cover (rst_n && !clear_acc && ref_saw_zero_skip && out_valid);
    end
end
