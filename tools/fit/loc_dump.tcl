# Placement dump (quartus_sta, after the fit): every placed register under the given hierarchy patterns, so a
# passing fit leaves its placement behind as location assignments a later card can carry forward (track R).
#   loc_dump arm9_loc.qsf arm9_loc.txt {"*|arm9_core:g_a9c.u_core9|*" "*|arm9_mem:u_mem9|*"}
# The .txt lists "<location> <name>" for every register and block. The .qsf pins fabric registers to their LAB
# (LAB_X_Y, so the fitter may still pack other logic there and pick the ALM), and RAM blocks (M10K, MLAB) and
# DSP blocks, found through their input / output registers, to their exact site. Combinational cells are not
# pinned: their ~names change from one synthesis to the next and they follow the pinned registers.
# get_registers + get_node_info (not get_cells): #2526's get_cells matched nothing with entity-qualified
# patterns, while get_registers matches them (ds.sdc, timing_receipt.tcl) and get_node_info -name keeps them.
proc loc_dump {qsf txt pats} {
    set fq [open $qsf w]
    set ft [open $txt w]
    puts $fq "# placement of [join $pats { }] (tools/fit/loc_dump.tcl)"
    set nreg 0; set nblk 0; set nother 0
    foreach p $pats {
        set regs [get_registers -nowarn $p]
        if {[get_collection_size $regs] == 0} {
            # the same pattern without entity names (u_mem9 instead of arm9_mem:u_mem9)
            regsub -all {[A-Za-z0-9_]+:} $p "" q
            set regs [get_registers -nowarn $q]
        }
        post_message -type info "loc_dump: [get_collection_size $regs] registers match $p"
        foreach_in_collection n $regs {
            set loc [get_node_info -location $n]
            if {[regexp {^FF_X([0-9]+)_Y([0-9]+)_} $loc -> x y]} {
                set name [get_node_info -name $n]
                if {[info exists seen($name)]} continue
                set seen($name) 1
                puts $ft "$loc $name"
                puts $fq "set_location_assignment LAB_X${x}_Y${y} -to \"$name\""
                incr nreg
            } elseif {[regexp {^(M10K|DSP|MLABCELL|MLAB)_} $loc]} {
                # a block's port register: pin the block (its cell) once
                set name [get_cell_info -name [get_node_info -cell $n]]
                if {[info exists seen($name)]} continue
                set seen($name) 1
                puts $ft "$loc $name"
                puts $fq "set_location_assignment $loc -to \"$name\""
                incr nblk
            } else {
                incr nother
            }
        }
    }
    close $fq
    close $ft
    post_message -type info "loc_dump: $nreg registers (LAB), $nblk RAM / DSP blocks pinned; $nother others skipped"
    return [list $nreg $nblk $nother]
}
