# build_system.tcl: synthesis, implementation and bitstream for system_top (the full demo:
# camera, FramePrep, InferenceCore, UartDdrBridge) with the MIG (mig_ddr2, from create_mig.tcl)
# and the camera test's Clocking Wizard (clk_wiz_cam, third output for the camera XCLK)
# (Vivado 2024.1, project batch mode). Same flow as build_camera_test.tcl.
# Run: cd hardware/board; vivado -mode batch -source build_system.tcl
# Project: build/system (gitignored). Bitstream: build/system_top.bit (copied from
# build/system/system.runs/impl_1/system_top.bit).
# Reports (reports/), all post-route: system_utilization.txt, system_timing_summary.txt,
# system_worst_paths.txt (the 10 worst setup paths), system_clocks.txt, system_clock_slack.txt
# (WNS/TNS per clock, ui_clk named), plus mig_ddr2.veo and mig_params.txt from create_mig.tcl.

set board_dir [file dirname [file normalize [info script]]]
set hw_dir [file dirname $board_dir]
set part xc7a100tcsg324-1
set build $board_dir/build
set reports $board_dir/reports
file mkdir $build $reports

create_project -force system $build/system -part $part
set_property target_language Verilog [current_project]

# Every RTL module (InferenceCore uses most of hardware/rtl; unused ones are not elaborated)
add_files [glob $hw_dir/rtl/*.sv]
# NetworkController and Ov7670Sccb read their tables with $readmemh by file name
add_files $hw_dir/rtl/layer_table_256.mem
add_files $hw_dir/rtl/ov7670_rgb565_vga.mem
add_files $board_dir/mig_test/SevenSegHex.sv
add_files $board_dir/mig_test/ButtonDebounce.sv
add_files [glob $board_dir/system/*.sv]
set_property file_type SystemVerilog [get_files *.sv]
add_files -fileset constrs_1 $board_dir/system/system.xdc
set_property top system_top [current_fileset]

# MIG from the Digilent-derived .prj
source $board_dir/create_mig.tcl

# 100 MHz board clock -> 100 MHz MIG system clock, 200 MHz IDELAYCTRL reference and the
# 24 MHz camera XCLK (one MMCM, VCO 1200 MHz: divide 12, 6 and 50)
create_ip -name clk_wiz -vendor xilinx.com -library ip -module_name clk_wiz_cam
set_property -dict [list \
    CONFIG.PRIM_IN_FREQ {100.000} \
    CONFIG.NUM_OUT_CLKS {3} \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {100.000} \
    CONFIG.CLKOUT2_USED {true} \
    CONFIG.CLKOUT2_REQUESTED_OUT_FREQ {200.000} \
    CONFIG.CLKOUT3_USED {true} \
    CONFIG.CLKOUT3_REQUESTED_OUT_FREQ {24.000} \
    CONFIG.USE_RESET {true} \
    CONFIG.RESET_TYPE {ACTIVE_HIGH} \
    CONFIG.USE_LOCKED {true}] [get_ips clk_wiz_cam]
generate_target all [get_ips clk_wiz_cam]

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "build_system.tcl: implementation did not finish, see $build/system/system.runs"
}

open_run impl_1
report_utilization -file $reports/system_utilization.txt
report_timing_summary -max_paths 10 -file $reports/system_timing_summary.txt
report_timing -setup -max_paths 10 -nworst 1 -sort_by slack -input_pins \
    -file $reports/system_worst_paths.txt
report_clocks -file $reports/system_clocks.txt

# WNS and TNS (setup) per clock; ui_clk is the clock on the top-level ui_clk net
set ui_clocks [get_clocks -quiet -of_objects [get_nets -quiet ui_clk]]
set out [open $reports/system_clock_slack.txt w]
puts $out [format "%-36s %10s %12s %10s  %s" clock WNS_ns TNS_ns failing note]
foreach clk [get_clocks] {
    set worst [get_timing_paths -quiet -setup -to $clk -max_paths 1 -nworst 1]
    if {[llength $worst] == 0} {
        continue
    }
    set wns [get_property SLACK [lindex $worst 0]]
    set failing [get_timing_paths -quiet -setup -to $clk -max_paths 100000 -nworst 1 \
        -slack_lesser_than 0]
    set tns 0.0
    foreach p $failing {
        set tns [expr {$tns + [get_property SLACK $p]}]
    }
    set note ""
    if {[lsearch -exact $ui_clocks $clk] >= 0} {
        set note "ui_clk"
    }
    puts $out [format "%-36s %10s %12.3f %10d  %s" $clk $wns $tns [llength $failing] $note]
}
close $out

file copy -force $build/system/system.runs/impl_1/system_top.bit $build/system_top.bit
puts "build_system.tcl: bitstream $build/system_top.bit"
