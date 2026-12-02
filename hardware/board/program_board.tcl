# program_board.tcl: program the Nexys A7 over USB-JTAG with build/mig_test_top.bit
# (Vivado 2024.1 Hardware Manager, batch mode).
# Run: cd hardware/board; vivado -mode batch -source program_board.tcl

set board_dir [file dirname [file normalize [info script]]]
set bit $board_dir/build/mig_test_top.bit
if {![file exists $bit]} {
    error "program_board.tcl: $bit not found, run build_mig_test.tcl first"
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
