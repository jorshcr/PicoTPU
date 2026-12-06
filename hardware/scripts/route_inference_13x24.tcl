set hardware [file normalize [file join [file dirname [info script]] ..]]
set base [file join $hardware 8x24_array rtl]
set variant [file join $hardware 13x24_array]
set sources [dict create]
foreach directory [list $base [file join $variant rtl]] {
    foreach source [glob -directory $directory *.sv] {
        dict set sources [file tail $source] $source
    }
}
set rtl {}
foreach name [lsort [dict keys $sources]] {
    lappend rtl [dict get $sources $name]
}

set output [file join $hardware sim routed_13x24]
file mkdir $output
file copy -force [file join $base planar_network_416.mem] $output
cd $output
set_param general.maxThreads 4
create_project -in_memory -part xc7a100tcsg324-1
set_property XPM_LIBRARIES {XPM_FIFO XPM_CDC XPM_MEMORY} [current_project]
read_verilog -sv $rtl
read_xdc [file join $variant clocks.xdc]
synth_design -top inference_top -part xc7a100tcsg324-1 -mode out_of_context -generic TABLE_FILE=planar_network_416.mem
opt_design
place_design
phys_opt_design
route_design
phys_opt_design -directive Explore
phys_opt_design -directive AggressiveExplore
report_route_status -file [file join $output route_status.rpt]
report_timing_summary -delay_type min_max -report_unconstrained -max_paths 5 -file [file join $output routed_timing.rpt]
report_utilization -file [file join $output routed_util.rpt]
report_timing -from [get_clocks engine] -to [get_clocks engine] -delay_type max -max_paths 1 -file [file join $output engine_setup.rpt]
