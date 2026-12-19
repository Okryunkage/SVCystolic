##############################
##    Universal  Setting    ##
##############################
set_property IOSTANDARD LVCMOS33 [get_ports *]
set_property CFGBVS VCCO [current_design]
#CFGBVS: Configuration Bank Voltage Select
set_property CONFIG_VOLTAGE 3.3 [current_design]

##############################
##          Clock           ##
##############################

set_property PACKAGE_PIN E3 [get_ports clk]
create_clock -name boardClock -period 10.000 [get_ports clk]

##############################
##           UART           ##
##############################

set_property PACKAGE_PIN C4 [get_ports uartRX]
set_false_path -from [get_ports uartRX] -to [get_cells -hier -filter {NAME =~ *serialPort/rxMeta_reg}]
#Only the asynchronous input to the FIRST receiver synchronizer is excluded.
set_property PACKAGE_PIN D4 [get_ports uartTX]

##############################
##          Switch          ##
##############################

set_property PACKAGE_PIN C12 [get_ports resetN]
set_false_path -from [get_ports resetN] -to [get_cells -hier -filter {NAME =~ *resetSync_reg*}]
#External reset asynchronously asserts the reset synchronizer. Its output is timed.

##############################
##           LEDs           ##
##############################

set_property PACKAGE_PIN H17 [get_ports {led[0]}]
set_property PACKAGE_PIN K15 [get_ports {led[1]}]
set_property PACKAGE_PIN J13 [get_ports {led[2]}]
set_property PACKAGE_PIN N14 [get_ports {led[3]}]
set_property PACKAGE_PIN R18 [get_ports {led[4]}]
set_property PACKAGE_PIN V17 [get_ports {led[5]}]
set_property PACKAGE_PIN U17 [get_ports {led[6]}]
set_property PACKAGE_PIN U16 [get_ports {led[7]}]

##############################
##            RNG           ##
##############################

set roNets [get_nets -hier -filter {NAME =~ *maskGenerator/rng/GEN_RO*}]
# Only intentionally preserved RO loops are allowed. No CNN loop is waived.
# Instance path: cnnTop/nn(cnnAccel)/maskGenerator(dropChannelMask)/rng(rngSource)/GEN_RO[*].uRO
set_property ALLOW_COMBINATORIAL_LOOPS TRUE $roNets
set_false_path -to [get_pins -hier -filter {NAME =~ *maskGenerator/rng/sampleMeta_reg*/D}]
# Asynchronous oscillator outputs terminate at the first sampling stage.

##############################
##      Min-Max  Delay      ##
##############################

set_max_delay -datapath_only 10.0 -from [get_clocks boardClock] -to [get_ports {uartTX led[*]}]
set_min_delay 0.0 -from [get_clocks boardClock] -to [get_ports {uartTX led[*]}]

