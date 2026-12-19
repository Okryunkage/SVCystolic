# Program the Nexys A7-100T over USB-JTAG with fpga/build/cnnTop.bit (volatile: lost at power-off).
#
#   vivado -mode batch -source designs/cnn_mnist_systolic/fpga/program.tcl

set bitFile [file normalize [file join [file dirname [info script]] build cnnTop.bit]]
if {![file exists $bitFile]} { error "$bitFile not found: run build.tcl first" }

open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target
set device [lindex [get_hw_devices xc7a100t*] 0]
if {$device eq ""} { error "no xc7a100t on the JTAG chain: is the Nexys A7 connected and powered on?" }
current_hw_device $device
refresh_hw_device -update_hw_probes false $device
set_property PROGRAM.FILE $bitFile $device
program_hw_devices $device
puts "programmed $device with $bitFile"
close_hw_target
disconnect_hw_server
close_hw_manager
