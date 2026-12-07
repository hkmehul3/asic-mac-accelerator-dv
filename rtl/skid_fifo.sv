`timescale 1ns/1ps

// Parameterizable synchronous FIFO with ready/valid handshake interface.
// Supports simultaneous push and pop when full/non-empty without bubble loss.
module skid_fifo #(
    parameter int DATA_W = 32,
    parameter int DEPTH  = 8
) (
    input  logic              clk,
    input  logic              rst_n,
    input  logic              flush,

    // Upstream (producer) interface
    input  logic              in_valid,
    output logic              in_ready,
    input  logic [DATA_W-1:0] in_data,

    // Downstream (consumer) interface
    output logic              out_valid,
    input  logic              out_ready,
    output logic [DATA_W-1:0] out_data,

    output logic [$clog2(DEPTH+1)-1:0] count
);
    localparam int PTR_W = (DEPTH > 1) ? $clog2(DEPTH) : 1;

    logic [DATA_W-1:0] mem [0:DEPTH-1];
    logic [PTR_W-1:0]  wr_ptr;
    logic [PTR_W-1:0]  rd_ptr;
    logic [$clog2(DEPTH+1)-1:0] occ;

    logic do_push;
    logic do_pop;

    assign out_valid = (occ != 0);
    assign out_data  = mem[rd_ptr];
    // Allow push when not full, or when a simultaneous pop frees a slot
    assign in_ready  = (occ < DEPTH[$clog2(DEPTH+1)-1:0]) || out_ready;
    assign count     = occ;

    assign do_push = in_valid && in_ready;
    assign do_pop  = out_valid && out_ready;

    always_ff @(posedge clk) begin
        if (!rst_n || flush) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
            occ    <= '0;
        end else begin
            if (do_push) begin
                mem[wr_ptr] <= in_data;
                wr_ptr      <= (wr_ptr == PTR_W'(DEPTH - 1)) ? '0 : (wr_ptr + PTR_W'(1));
            end
            if (do_pop) begin
                rd_ptr <= (rd_ptr == PTR_W'(DEPTH - 1)) ? '0 : (rd_ptr + PTR_W'(1));
            end
            case ({do_push, do_pop})
                2'b10:   occ <= occ + 1'b1;
                2'b01:   occ <= occ - 1'b1;
                default: occ <= occ;
            endcase
        end
    end

`ifdef FORMAL_SKID_FIFO
    `include "formal/skid_fifo_formal.svh"
`endif
endmodule
