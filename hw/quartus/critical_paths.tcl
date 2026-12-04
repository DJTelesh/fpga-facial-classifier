# critical_paths.tcl -- slowest setup paths of the last compile, worst corner (slow, 0C).
# Run from hw/quartus after a full compile (read-only; does not change the .sof):
#   quartus_sta -t critical_paths.tcl [project]          (default project: video_vga)
# Writes output_files/<project>.paths_all.txt (the 400 worst CLOCK_50 paths, any
# module) and .paths_cnn.txt / .paths_mlp.txt (the 3 worst ending inside each network),
# plus .paths_worst.txt (the worst path in full detail).
set proj [expr {[llength $argv] > 0 ? [lindex $argv 0] : "video_vga"}]
project_open $proj
create_timing_netlist
read_sdc
update_timing_netlist
set_operating_conditions 6_slow_1100mv_0c
update_timing_netlist
set o "output_files/$proj"
report_timing -setup -to_clock CLOCK_50 -npaths 400 -detail summary -file "$o.paths_all.txt"
report_timing -setup -to_clock CLOCK_50 -npaths 1 -detail full_path -file "$o.paths_worst.txt"
if {[llength [get_registers -nowarn {cnn:cnn_net|*}]] > 0} {
    report_timing -setup -to_clock CLOCK_50 -to {cnn:cnn_net|*} -npaths 3 -detail summary -file "$o.paths_cnn.txt"
}
if {[llength [get_registers -nowarn {network:net|*}]] > 0} {
    report_timing -setup -to_clock CLOCK_50 -to {network:net|*} -npaths 3 -detail summary -file "$o.paths_mlp.txt"
}
project_close
