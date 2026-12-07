// =============================================================================
// Formal Property Verification (FPV) Suite for skid_fifo.sv
// =============================================================================
// Techniques:
//   1. Parameter & Data-Width Abstraction (DATA_W=8, DEPTH=4)
//   2. Jasper-style 2-Packet Symbolic Shadow Queue ($anyconst) proving data
//      integrity & strict FIFO ordering without duplicating the memory array
//   3. Inductive Helper Invariants enabling unbounded k-induction (t = 0..inf)
//   4. Non-vacuity Cover Witnesses (full, simultaneous push+pop on full, ordered pops)
// =============================================================================
localparam int F_CNT_W = $clog2(DEPTH + 1);

reg f_past_valid = 1'b0;
always @(posedge clk) f_past_valid <= 1'b1;

// Constrain cycle 0 to reset for BMC / cover; k-induction proves all reachable states
initial assume (!rst_n);

// Symbolic 2-Packet Data-Independence & Strict Ordering Abstraction
(* anyconst *) wire [DATA_W-1:0] f_d1;
(* anyconst *) wire [DATA_W-1:0] f_d2;
(* anyseq *)   wire              f_select_1;
(* anyseq *)   wire              f_select_2;

reg [1:0]         f_state;       // 0=IDLE, 1=D1_IN, 2=BOTH_IN, 3=D2_ONLY
reg [F_CNT_W-1:0] f_pos1;        // 0-indexed distance of d1 from rd_ptr
reg [F_CNT_W-1:0] f_pos2;        // 0-indexed distance of d2 from rd_ptr
reg               f_both_popped;

wire f_push_1 = (f_state == 2'd0) && f_select_1 && do_push && (in_data == f_d1);
wire f_push_2 = (f_state == 2'd1) && f_select_2 && do_push && (in_data == f_d2);

wire [PTR_W-1:0] f_idx1 = rd_ptr + f_pos1[PTR_W-1:0];
wire [PTR_W-1:0] f_idx2 = rd_ptr + f_pos2[PTR_W-1:0];

always @(posedge clk) begin
    if (!rst_n || flush) begin
        f_state       <= 2'd0;
        f_pos1        <= '0;
        f_pos2        <= '0;
        f_both_popped <= 1'b0;
    end else begin
        case (f_state)
            2'd0: begin
                if (f_push_1) begin
                    f_state <= 2'd1;
                    f_pos1  <= do_pop ? (occ - 1'b1) : occ;
                end
            end
            2'd1: begin
                if (do_pop && (f_pos1 == '0)) begin
                    f_state <= 2'd0;
                    f_pos1  <= '0;
                end else begin
                    if (do_pop) f_pos1 <= f_pos1 - 1'b1;
                    if (f_push_2) begin
                        f_state <= 2'd2;
                        f_pos2  <= do_pop ? (occ - 1'b1) : occ;
                    end
                end
            end
            2'd2: begin
                if (do_pop && (f_pos1 == '0)) begin
                    f_state <= 2'd3;
                    f_pos2  <= f_pos2 - 1'b1;
                end else if (do_pop) begin
                    f_pos1 <= f_pos1 - 1'b1;
                    f_pos2 <= f_pos2 - 1'b1;
                end
            end
            2'd3: begin
                if (do_pop && (f_pos2 == '0)) begin
                    f_state       <= 2'd0;
                    f_pos2        <= '0;
                    f_both_popped <= 1'b1;
                end else if (do_pop) begin
                    f_pos2 <= f_pos2 - 1'b1;
                end
            end
        endcase
    end
end

// Inductive Helper Invariants + Core Safety / Protocol Assertions
wire [PTR_W-1:0] f_ptr_diff = wr_ptr - rd_ptr;

always @(posedge clk) begin
    if (f_past_valid) begin
        // P1: Occupancy bounds (no overflow or underflow)
        assert (occ <= DEPTH[F_CNT_W-1:0]);
        assert (count == occ);

        // P2: Pointer-to-occupancy structural invariant (enables unbounded k-induction)
        if (occ == DEPTH[F_CNT_W-1:0]) begin
            assert (wr_ptr == rd_ptr);
        end else begin
            assert (f_ptr_diff == occ[PTR_W-1:0]);
        end

        // P3: Handshake consistency
        assert (out_valid == (occ != '0));
        assert (in_ready  == ((occ < DEPTH[F_CNT_W-1:0]) || out_ready));

        // P4: Symbolic 2-packet data integrity & strict FIFO ordering
        if (f_state == 2'd1) begin
            assert (f_pos1 < occ);
            assert (mem[f_idx1] == f_d1);
            if (f_pos1 == '0) begin
                assert (out_valid && (out_data == f_d1));
            end
        end
        if (f_state == 2'd2) begin
            assert (f_pos1 < f_pos2);
            assert (f_pos2 < occ);
            assert (mem[f_idx1] == f_d1);
            assert (mem[f_idx2] == f_d2);
            assert (f_pos2 != '0); // d2 can NEVER overtake d1
            if (f_pos1 == '0) begin
                assert (out_valid && (out_data == f_d1));
            end
        end
        if (f_state == 2'd3) begin
            assert (f_pos2 < occ);
            assert (mem[f_idx2] == f_d2);
            if (f_pos2 == '0) begin
                assert (out_valid && (out_data == f_d2));
            end
        end

        // P5: Synchronous reset / flush clears FIFO state cleanly
        if ($past(!rst_n || flush)) begin
            assert (occ == '0);
            assert (!out_valid);
            assert (wr_ptr == '0);
            assert (rd_ptr == '0);
        end

        // P6: AXI-Stream output stability under downstream backpressure
        if ($past(rst_n && !flush && out_valid && !out_ready)) begin
            assert (out_valid);
            assert (out_data == $past(out_data));
        end

        // P7: Simultaneous push + pop while full preserves full occupancy cleanly
        if ($past(rst_n && !flush && (occ == DEPTH[F_CNT_W-1:0]) && do_push && do_pop)) begin
            assert (occ == DEPTH[F_CNT_W-1:0]);
            assert (out_valid);
        end

        // Non-Vacuity Cover Witnesses
        cover (rst_n && !flush && (occ == DEPTH[F_CNT_W-1:0]));
        cover (rst_n && !flush && (occ == DEPTH[F_CNT_W-1:0]) && do_push && do_pop);
        cover (rst_n && !flush && f_both_popped);
    end
end
