// =============================================================================
// Top-Level SoC Integration Formal Property Verification Suite for mac_accel_top.sv
// =============================================================================
// Abstraction: FIFO Depth Reduction (IN_FIFO_DEPTH=2, OUT_FIFO_DEPTH=2)
// Proves end-to-end CSR + Input Skid FIFO + 3-Stage MAC PE + Output Skid FIFO
// integration properties cleanly in SMT-BMC.
// =============================================================================
reg f_past_valid = 1'b0;
always @(posedge clk) f_past_valid <= 1'b1;

initial assume (!rst_n);

always @(posedge clk) begin
    if (f_past_valid) begin
        // P1: Input & Output decoupling FIFO occupancy bounds
        assert (in_fifo_count  <= IN_FIFO_DEPTH[$clog2(IN_FIFO_DEPTH+1)-1:0]);
        assert (out_fifo_count <= OUT_FIFO_DEPTH[$clog2(OUT_FIFO_DEPTH+1)-1:0]);

        // P2: Combinational CSR readback mux correctness
        if (csr_addr == 4'h0) assert (csr_rdata == {31'd0, reg_enable});
        if (csr_addr == 4'h6) assert (csr_rdata == reg_scratch);
        if (csr_addr >= 4'h7) assert (csr_rdata == 32'hDEAD_BEEF);

        // P3: Reset recovery invariants
        if ($past(!rst_n)) begin
            assert (!m_axis_tvalid);
            assert (!sticky_overflow);
            assert (reg_enable == 1'b1);
            assert (in_fifo_count  == '0);
            assert (out_fifo_count == '0);
        end

        // P4: Top-level AXI-Stream output stability under downstream backpressure
        if ($past(rst_n && !soft_clear_pulse && m_axis_tvalid && !m_axis_tready)) begin
            assert (m_axis_tvalid);
            assert (m_axis_result   == $past(m_axis_result));
            assert (m_axis_overflow == $past(m_axis_overflow));
        end

        // P5: Soft-clear pulse flushes both FIFOs and clears output valid
        if ($past(rst_n && soft_clear_pulse)) begin
            assert (!m_axis_tvalid);
            assert (in_fifo_count  == '0);
            assert (out_fifo_count == '0);
        end

        // P6: CSR scratch register write/readback retention
        if ($past(rst_n && csr_wr_en && (csr_addr == 4'h6))) begin
            assert (reg_scratch == $past(csr_wdata));
        end

        // Non-Vacuity Cover Witnesses: full end-to-end transaction through SoC
        cover (rst_n && m_axis_tvalid && m_axis_tready && (m_axis_result != 32'sd0));
        cover (rst_n && m_axis_tvalid && !m_axis_tready);
    end
end
