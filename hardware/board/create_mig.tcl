# create_mig.tcl: create the MIG 7-series IP mig_ddr2 from mig/mig_nexys_a7.prj and generate
# its output products (Vivado 2024.1, batch mode).
# Standalone: cd hardware/board; vivado -mode batch -source create_mig.tcl
#   creates the project build/mig_ip just for the IP.
# Sourced by build_mig_test.tcl with its project open: adds mig_ddr2 to that project.
# Writes reports/mig_ddr2.veo (instantiation template, to check mig_test_top's port list) and
# reports/mig_params.txt (generated clocking, address and ordering parameters).

set board_dir [file dirname [file normalize [info script]]]
set part xc7a100tcsg324-1
file mkdir $board_dir/reports

if {[llength [get_projects -quiet]] == 0} {
    create_project -force mig_ip $board_dir/build/mig_ip -part $part
}

if {[llength [get_ips -quiet mig_ddr2]] == 0} {
    create_ip -name mig_7series -vendor xilinx.com -library ip -module_name mig_ddr2
}
set mig [get_ips mig_ddr2]
set ip_dir [get_property IP_DIR $mig]

# MIG reads its settings from a .prj file placed in the IP directory
file copy -force $board_dir/mig/mig_nexys_a7.prj $ip_dir/mig_nexys_a7.prj
set_property -dict [list \
    CONFIG.XML_INPUT_FILE [file normalize [file join $ip_dir mig_nexys_a7.prj]] \
    CONFIG.RESET_BOARD_INTERFACE {Custom} \
    CONFIG.MIG_DONT_TOUCH_PARAM {Custom} \
    CONFIG.BOARD_MIG_PARAM {Custom}] $mig
generate_target all $mig

# Instantiation template for the port list check
foreach veo [glob -nocomplain $ip_dir/*.veo $ip_dir/mig_ddr2/*.veo] {
    file copy -force $veo $board_dir/reports/[file tail $veo]
}

# Parameters of the generated controller that MemPort64ToMig and the clocking depend on
set names {nCK_PER_CLK tCK CLKIN_PERIOD CLKFBOUT_MULT DIVCLK_DIVIDE CLKOUT0_DIVIDE \
    ADDR_WIDTH ROW_WIDTH COL_WIDTH BANK_WIDTH RANK_WIDTH DQ_WIDTH PAYLOAD_WIDTH \
    APP_DATA_WIDTH APP_MASK_WIDTH BURST_MODE ORDERING SYSCLK_TYPE REFCLK_TYPE \
    REFCLK_FREQ RST_ACT_LOW MEM_ADDR_ORDER TEMP_MON_EN}
set out [open $board_dir/reports/mig_params.txt w]
foreach src [glob -nocomplain $ip_dir/mig_ddr2/user_design/rtl/*.v] {
    set fh [open $src r]
    set lines [split [read $fh] "\n"]
    close $fh
    foreach line $lines {
        foreach name $names {
            if {[regexp "^\\s*(parameter|localparam)\\s+$name\\s*=" $line]} {
                puts $out "[file tail $src]: [string trim $line]"
            }
        }
    }
}
close $out
puts "create_mig.tcl: mig_ddr2 generated in $ip_dir"
