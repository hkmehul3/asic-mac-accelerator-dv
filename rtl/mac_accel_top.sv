`timescale 1ns/1ps

// Top-level Data Center AI MAC Accelerator IP with input/output decoupling FIFOs,
// CSR control/performance counters, and AXI-Stream-style ready/valid handshakes.
module mac_accel_top #(
    parameter int IN_FIFO_DEPTH  = 8,
    parameter int OUT_FIFO_DEPTH = 8
) (
    input  logic               clk,
    input  logic               rst_n,

    // Control / Status Register (CSR) interface
    input  logic               csr_wr_en,
    input  logic [3:0]         csr_addr,
    input  logic [31:0]        csr_wdata,
    output logic [31:0]        csr_rdata,

    // Input AXI-Stream operand channel (a, b, last)
    input  logic               s_axis_tvalid,
    output logic               s_axis_tready,
    input  logic signed [7:0]  s_axis_a,
    input  logic signed [7:0]  s_axis_b,
    input  logic               s_axis_tlast,

    // Output AXI-Stream dot-product channel (result, overflow)
    output logic               m_axis_tvalid,
    input  logic               m_axis_tready,
    output logic signed [31:0] m_axis_result,
    output logic               m_axis_overflow
);
    // CSR Address Map:
    // 0x0: CTRL        [0]=enable, [1]=soft_clear (self-clearing pulse)
    // 0x1: STATUS      [0]=sticky_overflow, [7:4]=in_fifo_count, [11:8]=out_fifo_count
    // 0x2: PERF_ACTIVE 32-bit active cycle counter
    // 0x3: PERF_STALL  32-bit backpressure/stall cycle counter
    // 0x4: PERF_ZERO   32-bit zero-skip (green power-saving) cycle counter
    // 0x5: PERF_IDLE   32-bit idle cycle counter
    // 0x6: SCRATCH     32-bit R/W bringup scratch register

    logic        reg_enable;
    logic        soft_clear_pulse;
    logic        sticky_overflow;
    logic [31:0] perf_active_cnt;
    logic [31:0] perf_stall_cnt;
    logic [31:0] perf_zero_cnt;
    logic [31:0] perf_idle_cnt;
    logic [31:0] reg_scratch;

    logic [16:0] in_fifo_wdata;
    logic [16:0] in_fifo_rdata;
    logic        in_fifo_valid;
    logic        in_fifo_ready;
    logic [$clog2(IN_FIFO_DEPTH+1)-1:0] in_fifo_count;

    logic        pe_out_valid;
    logic        pe_out_ready;
    logic signed [31:0] pe_out_result;
    logic        pe_out_ovf;
    logic        pe_zero_skip;
    logic        pe_active;
    logic        pe_stall;

    logic [32:0] out_fifo_wdata;
    logic [32:0] out_fifo_rdata;
    logic [$clog2(OUT_FIFO_DEPTH+1)-1:0] out_fifo_count;

    assign in_fifo_wdata = {s_axis_tlast, s_axis_a, s_axis_b};

    skid_fifo #(
        .DATA_W (17),
        .DEPTH  (IN_FIFO_DEPTH)
    ) u_in_fifo (
        .clk       (clk),
        .rst_n     (rst_n),
        .flush     (soft_clear_pulse),
        .in_valid  (s_axis_tvalid),
        .in_ready  (s_axis_tready),
        .in_data   (in_fifo_wdata),
        .out_valid (in_fifo_valid),
        .out_ready (in_fifo_ready),
        .out_data  (in_fifo_rdata),
        .count     (in_fifo_count)
    );

    mac_pe_pipe u_mac_pe (
        .clk             (clk),
        .rst_n           (rst_n),
        .enable          (reg_enable),
        .clear_acc       (soft_clear_pulse),
        .in_valid        (in_fifo_valid),
        .in_ready        (in_fifo_ready),
        .in_a            (in_fifo_rdata[15:8]),
        .in_b            (in_fifo_rdata[7:0]),
        .in_last         (in_fifo_rdata[16]),
        .out_valid       (pe_out_valid),
        .out_ready       (pe_out_ready),
        .out_result      (pe_out_result),
        .out_overflow    (pe_out_ovf),
        .zero_skip_pulse (pe_zero_skip),
        .active_pulse    (pe_active),
        .stall_pulse     (pe_stall)
    );

    assign out_fifo_wdata = {pe_out_ovf, pe_out_result};

    skid_fifo #(
        .DATA_W (33),
        .DEPTH  (OUT_FIFO_DEPTH)
    ) u_out_fifo (
        .clk       (clk),
        .rst_n     (rst_n),
        .flush     (soft_clear_pulse),
        .in_valid  (pe_out_valid),
        .in_ready  (pe_out_ready),
        .in_data   (out_fifo_wdata),
        .out_valid (m_axis_tvalid),
        .out_ready (m_axis_tready),
        .out_data  (out_fifo_rdata),
        .count     (out_fifo_count)
    );

    assign m_axis_result   = out_fifo_rdata[31:0];
    assign m_axis_overflow = out_fifo_rdata[32];

    // CSR write logic & performance counters
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            reg_enable       <= 1'b1;
            soft_clear_pulse <= 1'b0;
            sticky_overflow  <= 1'b0;
            perf_active_cnt  <= 32'd0;
            perf_stall_cnt   <= 32'd0;
            perf_zero_cnt    <= 32'd0;
            perf_idle_cnt    <= 32'd0;
            reg_scratch      <= 32'd0;
        end else begin
            soft_clear_pulse <= 1'b0;

            if (csr_wr_en) begin
                case (csr_addr)
                    4'h0: begin
                        reg_enable       <= csr_wdata[0];
                        soft_clear_pulse <= csr_wdata[1];
                        if (csr_wdata[1]) begin
                            sticky_overflow <= 1'b0;
                        end
                    end
                    4'h1: begin
                        // Write-1-to-clear sticky overflow bit
                        if (csr_wdata[0]) begin
                            sticky_overflow <= 1'b0;
                        end
                    end
                    4'h6: begin
                        reg_scratch <= csr_wdata;
                    end
                    default: ;
                endcase
            end

            if (pe_out_valid && pe_out_ready && pe_out_ovf) begin
                sticky_overflow <= 1'b1;
            end

            if (pe_active) begin
                perf_active_cnt <= perf_active_cnt + 32'd1;
            end else if (!pe_stall) begin
                perf_idle_cnt <= perf_idle_cnt + 32'd1;
            end

            if (pe_stall) begin
                perf_stall_cnt <= perf_stall_cnt + 32'd1;
            end

            if (pe_zero_skip) begin
                perf_zero_cnt <= perf_zero_cnt + 32'd1;
            end
        end
    end

    // Combinational CSR readback mux
    always_comb begin
        case (csr_addr)
            4'h0:    csr_rdata = {31'd0, reg_enable};
            4'h1:    csr_rdata = {20'd0, 4'(out_fifo_count), 4'(in_fifo_count), 3'd0, sticky_overflow};
            4'h2:    csr_rdata = perf_active_cnt;
            4'h3:    csr_rdata = perf_stall_cnt;
            4'h4:    csr_rdata = perf_zero_cnt;
            4'h5:    csr_rdata = perf_idle_cnt;
            4'h6:    csr_rdata = reg_scratch;
            default: csr_rdata = 32'hDEAD_BEEF;
        endcase
    end

`ifdef FORMAL_TOP
    `include "formal/mac_accel_top_formal.svh"
`endif
endmodule
