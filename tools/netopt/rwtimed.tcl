# what Quartus makes of the memories rwtimed.py has set (tables, top: written in front by run.sh). On the netlist after
# quartus_map: cell times are the chip's, wire times are estimates. Only says what it finds.
# In the mode "Constrained Dont Care" paths through a cell's output start inside the memory itself (the write); in the mode "Dont Care"
# they all start at the registers of the read address. The last line counts the memories that have such paths: only those of the list may
project_open $top
create_timing_netlist -post_map
read_sdc
update_timing_netlist
proc size {c} { if {$c eq "" || [catch {get_collection_size $c} n]} { return 0 }; return $n }
foreach t $tables {
  set slack ""; set from ""
  set k [get_keepers -nowarn "*$t*lutrama*"]
  set pins [get_pins -nowarn -compatibility_mode "*$t*lutrama*|portbdataout*"]
  if {[size $k] > 0 && [size $pins] > 0} {
    if {[catch {
      set c [get_timing_paths -setup -from $k -through $pins -npaths 1]
      if {[size $c] > 0} { foreach_in_collection p $c {
        set slack [get_path_info $p -slack]; set from [regsub {.*lutrama[0-9]+} [get_node_info -name [get_path_info $p -from]] {}]
      } }
    } e]} { puts "RWT error $t: $e" }
    catch { report_timing -setup -from $k -through $pins -npaths 2 -detail full_path -stdout }
  }
  puts "RWT $t: [size $pins] outputs, [expr {$slack eq "" ? "NOT TIMED from the write to the read in the next clock" : "timed from the write ($from) to the read in the next clock, least slack before placing $slack ns"}]"
}
if {[catch {
  unset -nocomplain rwt_mem
  set c [get_timing_paths -setup -from [get_keepers -nowarn "*lutrama*"] -through [get_pins -nowarn -compatibility_mode "*lutrama*|portbdataout*"] -npaths 4000 -nworst 1]
  if {[size $c] > 0} { foreach_in_collection p $c {
    if {[regexp {^(.*)\|lutrama[0-9]+~} [get_node_info -name [get_path_info $p -from]] -> i]} { incr rwt_mem($i) }
  } }
  set l {}; foreach i [lsort [array names rwt_mem]] { lappend l [join [lrange [split $i |] end-3 end-1] |] }
  puts "RWT memories in logic cells whose write is timed: [llength $l] ([join $l {, }])"
} e]} { puts "RWT error in the count: $e" }
project_close
