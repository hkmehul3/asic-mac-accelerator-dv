#!/usr/bin/env tclsh
# Standalone TCL Physical Design Sign-Off & SDC Constraint Auditor
# Validates SDC clock/boundary constraints and checks Yosys/ABC synthesized PPA metrics
# (area, cell count, register-to-register depth, and ABC NLDM STA critical-path delay).

if {$argc < 5} {
    puts stderr "Usage: tclsh eda/tcl/ppa_check.tcl <sdc_file> <stat_file> <abc_delay_ps> <mapped_levels> ?max_area? ?max_levels?"
    exit 1
}

set sdc_file     [lindex $argv 0]
set stat_file    [lindex $argv 1]
set abc_delay_ps [lindex $argv 2]
set logic_levels [lindex $argv 3]
set max_area     [expr {$argc >= 5 ? [lindex $argv 4] : 25000.0}]
set max_levels   [expr {$argc >= 6 ? [lindex $argv 5] : 40}]

proc read_file {path} {
    set fh [open $path r]
    set data [read $fh]
    close $fh
    return $data
}

set sdc_txt  [read_file $sdc_file]
set stat_txt [read_file $stat_file]

# Parse SDC clock period & required physical constraints
set clk_period_ns 0.0
if {[regexp {create_clock[^\n]*-period\s+([0-9.]+)} $sdc_txt -> p]} {
    set clk_period_ns $p
}
set has_uncertainty [regexp {set_clock_uncertainty} $sdc_txt]
set has_in_delay    [regexp {set_input_delay} $sdc_txt]
set has_out_delay   [regexp {set_output_delay} $sdc_txt]
set has_max_fanout  [regexp {set_max_fanout} $sdc_txt]

# Parse Yosys 0.71 stat -liberty report (columns: count  area  name)
set chip_area 0.0
if {[regexp {Chip area for (?:top )?module[^\n]*:\s*([0-9.]+)} $stat_txt -> a]} {
    set chip_area $a
}
set total_cells 0
if {[regexp -line {^\s*([0-9]+)\s+[0-9.]+\s+cells\M} $stat_txt -> c]} {
    set total_cells $c
}
set seq_cells 0
if {[regexp -line {^\s*([0-9]+)\s+[0-9.]+\s+DFF_X1\M} $stat_txt -> d]} {
    set seq_cells $d
}

# Full register-to-register path: DFF clk->Q (70ps) + ABC combinational NLDM delay + DFF setup (35ps)
set total_path_ps [expr {70.0 + $abc_delay_ps + 35.0}]
set eff_period_ps [expr {$clk_period_ns * 1000.0 - 120.0}]
set slack_ps      [expr {$eff_period_ps - $total_path_ps}]
set est_fmax      [expr {1000000.0 / ($total_path_ps + 120.0)}]

set violations 0
if {$clk_period_ns <= 0.0 || !$has_uncertainty || !$has_in_delay || !$has_out_delay || !$has_max_fanout} {
    puts "FAIL: Incomplete SDC timing/physical constraints."
    incr violations
}
if {$chip_area <= 0.0 || $chip_area > $max_area} {
    puts "FAIL: Synthesized area ($chip_area um^2) out of budget (<= $max_area um^2)."
    incr violations
}
if {$logic_levels <= 0 || $logic_levels > $max_levels} {
    puts "FAIL: Combinational depth ($logic_levels levels) exceeds budget (<= $max_levels)."
    incr violations
}
if {$slack_ps < 0.0} {
    puts [format "FAIL: Negative setup slack (%.1f ps) at %.1f MHz target." $slack_ps [expr {1000.0 / $clk_period_ns}]]
    incr violations
}

puts "================ TCL PPA SIGN-OFF AUDIT ================"
puts [format "  SDC Clock Target : %.3f ns (%.1f MHz)" $clk_period_ns [expr {1000.0 / $clk_period_ns}]]
puts [format "  Total Std Cells  : %d (Sequential DFFs: %d)" $total_cells $seq_cells]
puts [format "  Synthesized Area : %.2f um^2 (Budget <= %.1f um^2)" $chip_area $max_area]
puts [format "  Logic Depth (LTP): %d levels | ABC STA Delay: %.1f ps" $logic_levels $abc_delay_ps]
puts [format "  Reg-to-Reg Path  : %.1f ps | Setup Slack: %+.1f ps | Fmax: %.1f MHz" $total_path_ps $slack_ps $est_fmax]
puts [format "  Sign-Off Status  : %s" [expr {$violations == 0 ? "PASS" : "FAIL"}]]
puts "========================================================"

exit [expr {$violations == 0 ? 0 : 1}]
