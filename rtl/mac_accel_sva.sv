`timescale 1ns/1ps

// Protocol & microarchitectural SystemVerilog Assertion (SVA) checker module
// bound or instantiated alongside mac_accel_top during DV simulation.
module mac_accel_sva #(
    parameter int IN_FIFO_DEPTH  = 8,
    parameter int OUT_FIFO_DEPTH = 8
) (
    input logic               clk,
    input logic               rst_n,
    input logic               soft_clear,

    input logic               s_axis_tvalid,
    input logic               s_axis_tready,
    input logic signed [7:0]  s_axis_a,
    input logic signed [7:0]  s_axis_b,
    input logic               s_axis_tlast,

    input logic               m_axis_tvalid,
    input logic               m_axis_tready,
    input logic signed [31:0] m_axis_result,
    input logic               m_axis_overflow,

    input logic [$clog2(IN_FIFO_DEPTH+1)-1:0]  in_fifo_count,
    input logic [$clog2(OUT_FIFO_DEPTH+1)-1:0] out_fifo_count
);
    logic               prev_m_valid;
    logic               prev_m_ready;
    logic signed [31:0] prev_m_result;
    logic               prev_m_ovf;
    logic               prev_rst_n;
    logic               prev_clear;

    int unsigned sva_checks_passed;
    int unsigned sva_errors;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            prev_m_valid  <= 1'b0;
            prev_m_ready  <= 1'b0;
            prev_m_result <= 32'sd0;
            prev_m_ovf    <= 1'b0;
            prev_rst_n    <= 1'b0;
            prev_clear    <= 1'b0;
        end else begin
            // 1. AXI-Stream Output Stability Checker:
            // If m_axis_tvalid was asserted while m_axis_tready was deasserted (and not cleared),
            // m_axis_tvalid MUST remain high and payload MUST remain stable on the next cycle.
            if (prev_rst_n && !prev_clear && !soft_clear && prev_m_valid && !prev_m_ready) begin
                if (!m_axis_tvalid || (m_axis_result !== prev_m_result) || (m_axis_overflow !== prev_m_ovf)) begin
                    $error("[SVA_FAIL] AXI-Stream m_axis instability under backpressure! prev=(v=%0b,d=%0d) curr=(v=%0b,d=%0d)",
                           prev_m_valid, prev_m_result, m_axis_tvalid, m_axis_result);
                    sva_errors <= sva_errors + 1;
                end else begin
                    sva_checks_passed <= sva_checks_passed + 1;
                end
            end

            // 2. FIFO Occupancy Bounds Invariants
            if (int'(in_fifo_count) > IN_FIFO_DEPTH) begin
                $error("[SVA_FAIL] Input FIFO overflow: count=%0d > depth=%0d", in_fifo_count, IN_FIFO_DEPTH);
                sva_errors <= sva_errors + 1;
            end else begin
                sva_checks_passed <= sva_checks_passed + 1;
            end

            if (int'(out_fifo_count) > OUT_FIFO_DEPTH) begin
                $error("[SVA_FAIL] Output FIFO overflow: count=%0d > depth=%0d", out_fifo_count, OUT_FIFO_DEPTH);
                sva_errors <= sva_errors + 1;
            end else begin
                sva_checks_passed <= sva_checks_passed + 1;
            end

            // 3. Reset Recovery Check: immediately after reset release, output valid must be 0
            if (!prev_rst_n && rst_n) begin
                if (m_axis_tvalid !== 1'b0) begin
                    $error("[SVA_FAIL] m_axis_tvalid must be 0 right after reset release!");
                    sva_errors <= sva_errors + 1;
                end else begin
                    sva_checks_passed <= sva_checks_passed + 1;
                end
            end

            prev_m_valid  <= m_axis_tvalid;
            prev_m_ready  <= m_axis_tready;
            prev_m_result <= m_axis_result;
            prev_m_ovf    <= m_axis_overflow;
            prev_rst_n    <= rst_n;
            prev_clear    <= soft_clear;
        end
    end
endmodule
