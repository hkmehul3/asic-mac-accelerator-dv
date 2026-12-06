# Synopsys Design Constraints (SDC) for mac_accel_top
# Target: 500 MHz (2.0 ns period) Green Data Center AI MAC Accelerator

set_units -time ns -capacitance fF

# Primary Clock Definition (500 MHz)
create_clock -name core_clk -period 2.000 -waveform {0.000 1.000} [get_ports clk]

# Clock Uncertainty (jitter + CTS skew budget) & Slew
set_clock_uncertainty -setup 0.120 [get_clocks core_clk]
set_clock_uncertainty -hold  0.040 [get_clocks core_clk]
set_clock_transition         0.050 [get_clocks core_clk]

# Synchronous Reset False Path (non-timing-critical recovery path)
set_false_path -from [get_ports rst_n]

# AXI-Stream Input / Output Timing Budgets (25% of period external delay)
set_input_delay  -clock core_clk -max 0.500 [get_ports {s_axis_tvalid s_axis_a[*] s_axis_b[*] s_axis_tlast}]
set_input_delay  -clock core_clk -min 0.100 [get_ports {s_axis_tvalid s_axis_a[*] s_axis_b[*] s_axis_tlast}]
set_output_delay -clock core_clk -max 0.500 [get_ports {s_axis_tready m_axis_tvalid m_axis_result[*] m_axis_overflow}]
set_output_delay -clock core_clk -min 0.080 [get_ports {s_axis_tready m_axis_tvalid m_axis_result[*] m_axis_overflow}]

# CSR Interface Timing Budgets
set_input_delay  -clock core_clk -max 0.600 [get_ports {csr_wr_en csr_addr[*] csr_wdata[*]}]
set_output_delay -clock core_clk -max 0.600 [get_ports {csr_rdata[*]}]

# Physical Boundary Conditions
set_driving_cell -lib_cell BUF_X1 [all_inputs]
set_load 15.0 [all_outputs]
set_max_fanout 16 [current_design]
set_max_transition 0.180 [current_design]
