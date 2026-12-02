# synth_core.tcl: out-of-context synthesis of InferenceCore (Vivado 2024.1, non-project batch
# mode) on xc7a100tcsg324-1 with clk at 12.308 ns (81.25 MHz, the MIG ui_clk), then
# out-of-context place and route for routed timing.
# Run: cd hardware/board; vivado -mode batch -source synth_core.tcl
# Reports (reports/): core_utilization_synth.txt, core_utilization_hier_synth.txt,
# core_timing_synth.txt, core_worst10_synth.txt, and the same four with _routed.
# Checkpoints go to build/core/ (gitignored).

set board_dir [file dirname [file normalize [info script]]]
set hw_dir [file dirname $board_dir]
set part xc7a100tcsg324-1
set build $board_dir/build/core
set reports $board_dir/reports
file mkdir $build $reports

# NetworkController reads layer_table_256.mem with $readmemh by file name; synthesis runs
# with the build directory as working directory and a copy of the table there
file copy -force $hw_dir/rtl/layer_table_256.mem $build/layer_table_256.mem
cd $build

read_verilog -sv [glob $hw_dir/rtl/*.sv]
read_mem $build/layer_table_256.mem
set xdc [open $build/core_clock.xdc w]
puts $xdc "create_clock -period 12.308 -name ui_clk \[get_ports clk\]"
close $xdc
read_xdc -mode out_of_context $build/core_clock.xdc

synth_design -top InferenceCore -part $part -mode out_of_context
write_checkpoint -force $build/core_synth.dcp

proc core_reports {reports tag} {
    report_utilization -file $reports/core_utilization_$tag.txt
    report_utilization -hierarchical -file $reports/core_utilization_hier_$tag.txt
    report_timing_summary -max_paths 10 -file $reports/core_timing_$tag.txt
    report_timing -setup -max_paths 10 -nworst 1 -sort_by slack -input_pins \
        -file $reports/core_worst10_$tag.txt
}
core_reports $reports synth

opt_design
place_design
route_design
write_checkpoint -force $build/core_routed.dcp
core_reports $reports routed

set wns [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1 -nworst 1] 0]]
puts "synth_core.tcl: routed WNS at 12.308 ns = $wns ns"
