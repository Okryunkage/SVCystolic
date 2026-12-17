# Add the sources listed in a design's files.f to the open Vivado project.
#
#   source <repo>/scripts/vivadoAddSources.tcl
#   addSources designs/cnn_mnist/files.f
#
# files.f format (paths relative to the repository root):
#   // comment
#   +incdir+<dir>      include directory
#   <path>             source file

set repoRoot [file normalize [file join [file dirname [info script]] ..]]

proc addSources {listFile} {
	global repoRoot
	set listPath [file join $repoRoot $listFile]
	set fp [open $listPath r]
	set includeDirs {}
	set sources {}
	foreach line [split [read $fp] "\n"] {
		set line [string trim $line]
		if {$line eq "" || [string match "//*" $line]} { continue }
		if {[string match "+incdir+*" $line]} {
			lappend includeDirs [file join $repoRoot [string range $line 8 end]]
		} else {
			lappend sources [file join $repoRoot $line]
		}
	}
	close $fp
	add_files -norecurse $sources
	if {[llength $includeDirs] > 0} {
		set current [get_property include_dirs [current_fileset]]
		set_property include_dirs [concat $current $includeDirs] [current_fileset]
	}
	puts "addSources: [llength $sources] files, [llength $includeDirs] include dirs from $listFile"
}
