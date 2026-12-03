set board_dir [file dirname [file normalize [info script]]]
set hw_dir [file dirname $board_dir]
set variant 8x8
if {[llength $argv] > 1} {error "Specify at most one array variant: 8x8, 8x16, or 8x24"}
if {[llength $argv] == 1} {set variant [lindex $argv 0]}
if {$variant ni {8x8 8x16 8x24}} {error "Unsupported array variant: $variant"}
set rtl_dir [file join $hw_dir ${variant}_array rtl]
set part xc7a100tcsg324-1
set build [file join $::env(TEMP) ee354_board_build_$variant]
set reports [file join $board_dir reports $variant]
file mkdir $build $reports

create_project -force PicoTPU_Top $build/PicoTPU_Top -part $part
set_property target_language Verilog [current_project]

add_files [glob [file join $rtl_dir *.sv]]
add_files [glob [file join $rtl_dir *.mem]]
add_files -fileset constrs_1 [list [file join $board_dir PicoTPU_Top.xdc]]
foreach constraint {read_descriptor_cdc.xdc write_tile_cdc.xdc control_cdc.xdc} {
    set cdc_xdc [file join $board_dir $constraint]
    add_files -fileset constrs_1 [list $cdc_xdc]
    set_property USED_IN_SYNTHESIS false [get_files [list $cdc_xdc]]
}
set_property top PicoTPU_Top [current_fileset]
set_property XPM_LIBRARIES {XPM_CDC XPM_FIFO XPM_MEMORY} [current_project]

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
    error "build_PicoTPU_Top.tcl: implementation did not finish, see $build/PicoTPU_Top/PicoTPU_Top.runs"
}

open_run impl_1
report_utilization -file $reports/system_top_utilization.txt
report_timing_summary -max_paths 10 -file $reports/system_top_timing_summary.txt
report_clocks -file $reports/system_top_clocks.txt

# WNS and TNS (setup) per clock; ui_clk is the clock on the top-level ui_clk net
set ui_clocks [get_clocks -quiet -of_objects [get_nets -quiet ui_clk]]
set out [open $reports/system_top_clock_slack.txt w]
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

set bitstream [file join [file dirname $rtl_dir] PicoTPU_Top.bit]
file copy -force [file join $build PicoTPU_Top PicoTPU_Top.runs impl_1 PicoTPU_Top.bit] $bitstream
puts "build_PicoTPU_Top.tcl: bitstream $bitstream"
