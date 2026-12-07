`timescale 1ns/1ps

// Pipelined signed INT8 x INT8 -> INT32 Multiply-Accumulate (MAC) Processing Element
// with AXI-Stream ready/valid backpressure, zero-operand clock-gating hint,
// signed INT32 overflow detection, and end-of-vector (last) emit/reset.
module mac_pe_pipe (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               enable,
    input  logic               clear_acc,

    // Input operand stream
    input  logic               in_valid,
    output logic               in_ready,
    input  logic signed [7:0]  in_a,
    input  logic signed [7:0]  in_b,
    input  logic               in_last,

    // Output dot-product result stream
    output logic               out_valid,
    input  logic               out_ready,
    output logic signed [31:0] out_result,
    output logic               out_overflow,

    // Green accelerator telemetry signals
    output logic               zero_skip_pulse,
    output logic               active_pulse,
    output logic               stall_pulse
);
    // Stage 1: Registered signed 8x8 -> 16-bit product
    logic               s1_valid;
    logic signed [15:0] s1_prod;
    logic               s1_last;
    logic               s1_zero_skip;

    // Stage 2: Accumulator state
    logic signed [31:0] acc_reg;
    logic               acc_ovf_reg;

    // Output holding register (Stage 3)
    logic               out_valid_reg;
    logic signed [31:0] out_result_reg;
    logic               out_ovf_reg;

    // Stall pipeline when Stage 1 holds a `last` item waiting to emit into an occupied output register
    logic out_blocked;
    logic pipe_stall;

    assign out_blocked = out_valid_reg && !out_ready;
    assign pipe_stall  = s1_valid && s1_last && out_blocked;
    assign in_ready    = enable && !pipe_stall;

    assign out_valid    = out_valid_reg;
    assign out_result   = out_result_reg;
    assign out_overflow = out_ovf_reg;

    // Telemetry pulses for power/performance profiling
    assign zero_skip_pulse = s1_valid && s1_zero_skip && !pipe_stall;
    assign active_pulse    = (in_valid && in_ready) || (s1_valid && !pipe_stall);
    assign stall_pulse     = pipe_stall || (out_valid_reg && !out_ready);

    // 33-bit extended addition for exact signed INT32 overflow detection
    logic signed [32:0] prod_ext;
    logic signed [32:0] acc_ext;
    logic signed [32:0] sum_ext;
    logic               step_ovf;
    logic signed [31:0] next_sum;
    logic               next_ovf;

    always_comb begin
        prod_ext = {{17{s1_prod[15]}}, s1_prod};
        acc_ext  = {acc_reg[31], acc_reg};
        sum_ext  = acc_ext + prod_ext;
        // Signed 32-bit overflow occurs when bit 32 differs from bit 31
        step_ovf = (sum_ext[32] != sum_ext[31]);
        next_sum = sum_ext[31:0];
        next_ovf = acc_ovf_reg | step_ovf;
    end

    always_ff @(posedge clk) begin
        if (!rst_n || clear_acc) begin
            s1_valid       <= 1'b0;
            s1_prod        <= 16'sd0;
            s1_last        <= 1'b0;
            s1_zero_skip   <= 1'b0;
            acc_reg        <= 32'sd0;
            acc_ovf_reg    <= 1'b0;
            out_valid_reg  <= 1'b0;
            out_result_reg <= 32'sd0;
            out_ovf_reg    <= 1'b0;
        end else begin
            // Output register handshake drain
            if (out_valid_reg && out_ready) begin
                out_valid_reg <= 1'b0;
            end

            // Stage 2: Accumulate & emit on `s1_last`
            if (s1_valid && !pipe_stall) begin
                if (s1_last) begin
                    `ifdef BUG_INJECT_SKIP_LAST
                        // Deliberate mutation bug used by DV regression to prove scoreboard detection
                        out_valid_reg  <= 1'b1;
                        out_result_reg <= next_sum + 32'sd1;
                        out_ovf_reg    <= next_ovf;
                    `else
                        out_valid_reg  <= 1'b1;
                        out_result_reg <= next_sum;
                        out_ovf_reg    <= next_ovf;
                    `endif
                    acc_reg     <= 32'sd0;
                    acc_ovf_reg <= 1'b0;
                end else begin
                    acc_reg     <= next_sum;
                    acc_ovf_reg <= next_ovf;
                end
            end

            // Stage 1: Multiply (with zero-operand operand-isolation tracking)
            if (!pipe_stall) begin
                if (in_valid && in_ready) begin
                    s1_valid     <= 1'b1;
                    s1_last      <= in_last;
                    s1_zero_skip <= (in_a == 8'sd0) || (in_b == 8'sd0);
                    s1_prod      <= ((in_a == 8'sd0) || (in_b == 8'sd0))
                                    ? 16'sd0
                                    : (in_a * in_b);
                end else begin
                    s1_valid     <= 1'b0;
                    s1_last      <= 1'b0;
                    s1_zero_skip <= 1'b0;
                end
            end
        end
    end

`ifdef FORMAL_MAC_PE
    `include "formal/mac_pe_formal.svh"
`endif
endmodule
