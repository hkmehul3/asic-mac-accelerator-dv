# Yosys TCL Synthesis & Technology-Mapping Recipe for mac_accel_top
# Supports parameterized FIFO depth and distinct ABC PPA strategies (area / balanced / speed)
yosys -import

set fifo_depth [expr {[info exists ::env(FIFO_DEPTH)] ? $::env(FIFO_DEPTH) : 8}]
set recipe     [expr {[info exists ::env(PPA_RECIPE)] ? $::env(PPA_RECIPE) : "balanced"}]
set target_ps  [expr {[info exists ::env(TARGET_DELAY_PS)] ? $::env(TARGET_DELAY_PS) : 1800}]
set out_dir    [expr {[info exists ::env(EDA_OUT_DIR)] ? $::env(EDA_OUT_DIR) : "build/eda"}]
set lib_file   "eda/lib/cmos_stdcells.lib"

file mkdir $out_dir
puts "=== YOSYS SYNTHESIS RECIPE: $recipe | FIFO_DEPTH=$fifo_depth | TARGET_DELAY=${target_ps}ps ==="

# 1. Read SystemVerilog RTL
read_verilog -sv rtl/skid_fifo.sv rtl/mac_pe_pipe.sv rtl/mac_accel_top.sv

# 2. Parameterize, Elaborate & Flatten for Full-Chip PPA Exploration
chparam -set IN_FIFO_DEPTH $fifo_depth -set OUT_FIFO_DEPTH $fifo_depth mac_accel_top
hierarchy -check -top mac_accel_top
flatten

# 3. High-Level Synthesis
yosys proc
opt -full
fsm
opt
memory
opt -full

if {$recipe eq "area"} {
    share -aggressive
    opt -full
}

techmap
opt -full

# Measure clean register-to-register combinational logic depth (while FFs are native $dff cells)
tee -o "${out_dir}/ltp_${recipe}_d${fifo_depth}.txt" ltp

# 4. Map Flip-Flops & Run Recipe-Specific ABC NLDM PPA Mapping + STA (`stime`)
dfflibmap -liberty $lib_file

if {$recipe eq "area"} {
    # Area-recovery recipe: structural hashing + sequential/combinational collapsing + relaxed delay
    abc -liberty $lib_file -script "+strash;ifraig;scorr;dc2;strash;&get,-n;&dch,-f;&nf,-R,5000;&put;topo;stime;print_stats"
} elseif {$recipe eq "speed"} {
    # Speed-driven recipe: tree-height balancing (`balance`) + tight timing-driven NLDM mapping
    abc -liberty $lib_file -D $target_ps -script "+strash;balance;dch;&get,-n;&nf,{D};&put;topo;stime;print_stats"
} else {
    # Balanced PPA recipe: meet 500 MHz target while conserving area
    abc -liberty $lib_file -D $target_ps -script "+strash;dch;&get,-n;&nf,{D};&put;topo;stime;print_stats"
}

opt_clean -purge

# 5. Export Synthesized Gate-Level Netlist & Standard-Cell Area Statistics
write_verilog -noattr "${out_dir}/mac_accel_top_${recipe}_d${fifo_depth}_syn.v"
tee -o "${out_dir}/stat_${recipe}_d${fifo_depth}.txt" stat -liberty $lib_file
puts "=== SYNTHESIS COMPLETE ==="
