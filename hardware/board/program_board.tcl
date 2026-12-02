# program_board.tcl: program the Nexys A7 over USB-JTAG (Vivado 2024.1 Hardware Manager, batch
# mode) with build/mig_test_top.bit, or the bitstream given after -tclargs.
# Run: cd hardware/board; vivado -mode batch -source program_board.tcl
#      vivado -mode batch -source program_board.tcl -tclargs build/uart_test_top.bit

set board_dir [file dirname [file normalize [info script]]]
set bit $board_dir/build/mig_test_top.bit
if {[info exists argv] && [llength $argv] > 0} {
    set bit [file normalize [lindex $argv 0]]
}
if {![file exists $bit]} {
    error "program_board.tcl: $bit not found, run the build script first"
}
open_hw_manager
connect_hw_server
open_hw_target
set device [lindex [get_hw_devices xc7a100t*] 0]
current_hw_device $device
set_property PROGRAM.FILE $bit $device
program_hw_devices $device
puts "program_board.tcl: programmed $device with $bit"
close_hw_target
