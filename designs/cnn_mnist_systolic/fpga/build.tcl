# Nexys A7-100T bitstream for cnnTop (cialEEngine CNN), Vivado non-project batch flow.
#
#   vivado -mode batch -source designs/cnn_mnist_systolic/fpga/build.tcl
#
# Reads files.f, constraints/constraints.xdc and data/mcdc_int8_fixed/*.mem (trained parameters,
# regenerate with tools/exportParams.py). Writes everything to designs/cnn_mnist_systolic/fpga/build/:
#   cnnTop.bit, post_synth/route checkpoints, utilization / timing / DRC reports.
# Keep the repository on a local Windows drive without spaces in the path (not \\wsl$).

set part      xc7a100tcsg324-1
set top       cnnTop
set fpgaDir   [file normalize [file dirname [info script]]]
set designDir [file normalize [file join $fpgaDir ..]]
set repoRoot  [file normalize [file join $designDir .. ..]]
set outDir    [file join $fpgaDir build]
set memDir    [file join $designDir data mcdc_int8_fixed]
file mkdir $outDir

#########################################
##               Sources               ##
#########################################
set svFiles {}
set vFiles  {}
set fp [open [file join $designDir files.f] r]
foreach line [split [read $fp] "\n"] {
	set line [string trim $line]
	if {$line eq "" || [string match "//*" $line]} { continue }
	set path [file join $repoRoot $line]
	if {![file exists $path]} { error "files.f: missing $path" }
	if {[string match "*.sv" $path]} { lappend svFiles $path } else { lappend vFiles $path }
}
close $fp
read_verilog -sv $svFiles
read_verilog $vFiles
read_xdc [file join $designDir constraints constraints.xdc]

set memFiles [glob -nocomplain [file join $memDir *.mem]]
if {[llength $memFiles] != 6} { error "expected 6 .mem files in $memDir, found [llength $memFiles] (run tools/exportParams.py)" }
read_mem $memFiles
puts "build: [llength $svFiles] .sv, [llength $vFiles] .v, parameters from $memDir"

#########################################
##              Synthesis              ##
#########################################
synth_design -top $top -part $part -generic "parameterDir=\"$memDir\""
write_checkpoint -force [file join $outDir post_synth.dcp]
report_utilization -file [file join $outDir utilization_synth.rpt]
report_utilization -hierarchical -hierarchical_depth 4 -file [file join $outDir utilization_hier.rpt]

set roNets [get_nets -quiet -hier -filter {NAME =~ *maskGenerator/rng/GEN_RO*}]
puts "build: [llength $roNets] RO nets marked ALLOW_COMBINATORIAL_LOOPS"
if {[llength $roNets] == 0} { error "RO nets not found: check the rngSource instance path in constraints.xdc" }

#########################################
##           Implementation            ##
#########################################
opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force [file join $outDir post_route.dcp]

report_utilization     -file [file join $outDir utilization_route.rpt]
report_timing_summary  -max_paths 20 -file [file join $outDir timing_summary.rpt]
report_drc             -file [file join $outDir drc.rpt]
report_power           -file [file join $outDir power.rpt]

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]

#########################################
##              Bitstream              ##
#########################################
write_bitstream -force [file join $outDir $top.bit]

puts ""
puts "=================================================="
puts " bitstream : [file join $outDir $top.bit]"
puts " WNS (setup) = $wns ns,  WHS (hold) = $whs ns"
if {$wns < 0 || $whs < 0} {
	puts " WARNING: timing NOT met at 100 MHz - see timing_summary.rpt before trusting the board"
} else {
	puts " timing met at 100 MHz"
}
puts "=================================================="
