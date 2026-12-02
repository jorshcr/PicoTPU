# build_uart_test.tcl: synthesis, implementation and bitstream for uart_test_top (UartDdrBridge
# over the USB-UART to the DDR2) with the MIG (mig_ddr2, from create_mig.tcl) and Clocking
# Wizard (clk_wiz_mig) IPs (Vivado 2024.1, project batch mode). Same flow as build_mig_test.tcl.
# Run: cd hardware/board; vivado -mode batch -source build_uart_test.tcl
#   (921600 baud fallback: UART_CLKS_PER_BIT=88 vivado -mode batch -source build_uart_test.tcl)
# Project: build/uart_test (gitignored). Bitstream: build/uart_test_top.bit (copied from
# build/uart_test/uart_test.runs/impl_1/uart_test_top.bit).
# Reports (reports/): uart_test_utilization.txt, uart_test_timing_summary.txt,
# uart_test_clocks.txt, uart_test_clock_slack.txt (WNS/TNS per clock, ui_clk named),
# plus mig_ddr2.veo and mig_params.txt from create_mig.tcl.

set board_dir [file dirname [file normalize [info script]]]
set hw_dir [file dirname $board_dir]
set part xc7a100tcsg324-1
set build $board_dir/build
set reports $board_dir/reports
file mkdir $build $reports

create_project -force uart_test $build/uart_test -part $part
set_property target_language Verilog [current_project]

set rtl {MemPort64ToMig MemArbiter UartDdrBridge UartRx UartTx UartFrameParser UartResponseSender WordFifo32}
foreach name $rtl {
    add_files $hw_dir/rtl/$name.sv
}
add_files $board_dir/mig_test/SevenSegHex.sv
add_files [glob $board_dir/uart_test/*.sv]
set_property file_type SystemVerilog [get_files *.sv]
add_files -fileset constrs_1 $board_dir/uart_test/uart_test.xdc
set_property top uart_test_top [current_fileset]

# Baud fallback: UART_CLKS_PER_BIT=88 in the environment builds for 921600 baud (default 27,
# 3 Mbaud); run fpga_link.py with the matching --baud
if {[info exists ::env(UART_CLKS_PER_BIT)]} {
    set_property generic "CLKS_PER_BIT=$::env(UART_CLKS_PER_BIT)" [current_fileset]
}

# MIG from the Digilent-derived .prj
source $board_dir/create_mig.tcl

# 100 MHz board clock -> 100 MHz MIG system clock and 200 MHz IDELAYCTRL reference
create_ip -name clk_wiz -vendor xilinx.com -library ip -module_name clk_wiz_mig
set_property -dict [list \
    CONFIG.PRIM_IN_FREQ {100.000} \
    CONFIG.NUM_OUT_CLKS {2} \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {100.000} \
    CONFIG.CLKOUT2_USED {true} \
    CONFIG.CLKOUT2_REQUESTED_OUT_FREQ {200.000} \
    CONFIG.USE_RESET {true} \
    CONFIG.RESET_TYPE {ACTIVE_HIGH} \
    CONFIG.USE_LOCKED {true}] [get_ips clk_wiz_mig]
generate_target all [get_ips clk_wiz_mig]

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "build_uart_test.tcl: implementation did not finish, see $build/uart_test/uart_test.runs"
}

open_run impl_1
report_utilization -file $reports/uart_test_utilization.txt
report_timing_summary -max_paths 10 -file $reports/uart_test_timing_summary.txt
report_clocks -file $reports/uart_test_clocks.txt

# WNS and TNS (setup) per clock; ui_clk is the clock on the top-level ui_clk net
set ui_clocks [get_clocks -quiet -of_objects [get_nets -quiet ui_clk]]
set out [open $reports/uart_test_clock_slack.txt w]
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

file copy -force $build/uart_test/uart_test.runs/impl_1/uart_test_top.bit $build/uart_test_top.bit
puts "build_uart_test.tcl: bitstream $build/uart_test_top.bit"
