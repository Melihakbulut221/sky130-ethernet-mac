# Pad ring for sky130_ef_io pads (PAD_CFG of OpenROAD.PadRing; replaces LibreLane's default
# scripts/openroad/common/pad_cfg.tcl, which cannot place these pads as they are).
#
# What is specific to sky130_ef_io:
#   * The cells are drawn with the core side at y = 0 and the bond pad on top, the opposite of
#     what the OpenROAD pad placer assumes, so every row is rotated by R180.
#   * The corner cell is 200 x 204: rows on the south/north side start 200 um from the die
#     corner, rows on the west/east side 204 um.
#   * The gpiov2_pad_wrapped cell is 13 um taller than the supply pads and the bus slices; the
#     placer lines all of them up on the die edge, which is what the ring buses need.
#   * The *_lvc_clamped pads (vccd, vssd) carry clamp wiring on met1..met4 that reaches 11.2 um
#     past their own right edge. Only a plain bus slice may sit there, so every supply pad gets
#     CHIP_PAD_SUPPLY_GAP um of filler on both sides.
#   * Two gpiov2 pads must not abut. Side by side with no gap, their edge structures (licon and
#     mcon columns, nwell, deep nwell, hvi) merge or come too close: KLayout DRC gives about
#     1600 errors per abutment. With bus slices in between the deck is clean from 7 um on
#     (dnwell.2, 6.3 um, is the last rule to clear); CHIP_PAD_SIGNAL_GAP is 10 um.
#   * VCCHIB and VSWITCH have no pad. One connect slice per side shorts VCCHIB to VCCD and
#     VSWITCH to VDDIO. The slice has no Verilog model; it is created here.
#
# Positions are whole micrometres (the fake I/O site is 1 um wide; fillers are 1/5/10/20 um).

source $::env(SCRIPTS_DIR)/openroad/common/set_global_connections.tcl
set_global_connections

# LibreLane sources this file inside a procedure: anything the procedures below read must be
# declared global.
global block dbu supply_gap signal_gap connect_master

set block [ord::get_db_block]
set dbu [$block getDefUnits]

set supply_gap 12
set signal_gap 10
if { [info exists ::env(CHIP_PAD_SUPPLY_GAP)] } { set supply_gap $::env(CHIP_PAD_SUPPLY_GAP) }
if { [info exists ::env(CHIP_PAD_SIGNAL_GAP)] } { set signal_gap $::env(CHIP_PAD_SIGNAL_GAP) }
set connect_master sky130_ef_io__connect_vcchib_vccd_and_vswitch_vddio_slice_20um

set die_w [expr {[lindex $::env(DIE_AREA) 2] - [lindex $::env(DIE_AREA) 0]}]
set die_h [expr {[lindex $::env(DIE_AREA) 3] - [lindex $::env(DIE_AREA) 1]}]
set edge $::env(PAD_EDGE_SPACING)

set corner_site [pad::find_site $::env(PAD_CORNER_SITE_NAME)]
if { [pad::find_site $::env(PAD_SITE_NAME)] == "NULL" || $corner_site == "NULL" } {
    puts stderr "\[ERROR\] pad sites $::env(PAD_SITE_NAME) / $::env(PAD_CORNER_SITE_NAME) not found (PAD_FAKE_SITES?)"
    exit 1
}
set corner_w [expr {double([$corner_site getWidth]) / $dbu}]
set corner_h [expr {double([$corner_site getHeight]) / $dbu}]

make_io_sites \
    -horizontal_site $::env(PAD_SITE_NAME) \
    -vertical_site $::env(PAD_SITE_NAME) \
    -corner_site $::env(PAD_CORNER_SITE_NAME) \
    -offset $edge \
    -rotation_horizontal R180 \
    -rotation_vertical R180 \
    -rotation_corner R180

proc chip_is_supply { master_name } {
    return [regexp {__v(cc|ss|dd)\w+_pad$} $master_name]
}

# Places the instances of one side in the given order, from the low coordinate to the high one.
proc chip_place_side { side row first last insts } {
    global block dbu supply_gap signal_gap connect_master
    if { [llength $insts] == 0 } { return }
    set widths [list]
    set supply [list]
    foreach name $insts {
        set inst [$block findInst $name]
        if { $inst == "NULL" } {
            puts stderr "\[ERROR\] $side: no instance $name in the netlist"
            exit 1
        }
        set master [$inst getMaster]
        lappend widths [expr {double([$master getWidth]) / $dbu}]
        lappend supply [chip_is_supply [$master getName]]
    }
    # the connect slice goes first; it counts as a signal pad for the gap rule
    set connect_w [expr {double([[[ord::get_db] findMaster $connect_master] getWidth]) / $dbu}]
    set widths [linsert $widths 0 $connect_w]
    set supply [linsert $supply 0 0]
    set names [linsert $insts 0 "connect_[string tolower $side]"]

    set gaps [list]
    set total 0.0
    for { set i 0 } { $i < [llength $names] } { incr i } {
        set total [expr {$total + [lindex $widths $i]}]
        if { $i + 1 < [llength $names] } {
            set g $signal_gap
            if { [lindex $supply $i] || [lindex $supply [expr {$i + 1}]] } { set g $supply_gap }
            lappend gaps $g
            set total [expr {$total + $g}]
        }
    }
    lappend gaps 0
    set room [expr {$last - $first}]
    set slack [expr {$room - $total}]
    puts "\[INFO\] $side: [llength $insts] pads + connect slice need $total um of $room um"
    if { $slack < 0 } {
        puts stderr "\[ERROR\] $side: pads do not fit, [expr {-$slack}] um short. Enlarge DIE_AREA."
        exit 1
    }
    set pos [expr {$first + floor($slack / 2.0)}]
    for { set i 0 } { $i < [llength $names] } { incr i } {
        set name [lindex $names $i]
        if { $i == 0 } {
            place_pad -row $row -location $pos -master $connect_master $name
        } else {
            place_pad -row $row -location $pos $name
        }
        puts "  $name at $pos"
        set pos [expr {$pos + [lindex $widths $i] + [lindex $gaps $i]}]
    }
}

foreach { var row horizontal } { PAD_SOUTH IO_SOUTH 1 PAD_EAST IO_EAST 0 PAD_NORTH IO_NORTH 1 PAD_WEST IO_WEST 0 } {
    if { ![info exists ::env($var)] } { continue }
    if { $horizontal } {
        chip_place_side $var $row [expr {$edge + $corner_w}] [expr {$die_w - $edge - $corner_w}] $::env($var)
    } else {
        chip_place_side $var $row [expr {$edge + $corner_h}] [expr {$die_h - $edge - $corner_h}] $::env($var)
    }
}

puts "\[INFO\] Placing corner cells…"
place_corners {*}$::env(PAD_CORNER)

puts "\[INFO\] Placing filler cells…"
foreach row { IO_NORTH IO_SOUTH IO_WEST IO_EAST } {
    place_io_fill -row $row {*}$::env(PAD_FILLERS)
}

puts "\[INFO\] Connecting ring signals…"
connect_by_abutment

# Top-level pins on the bond pads. A supply pad's bond pad pin has a net (from the Verilog
# under USE_POWER_PINS) but no top-level terminal yet.
if { [info exists ::env(PAD_PLACE_IO_TERMINALS)] } {
    puts "\[INFO\] Placing I/O terminals…"
    foreach inst [$block getInsts] {
        set master_name [[$inst getMaster] getName]
        foreach master_pin $::env(PAD_PLACE_IO_TERMINALS) {
            lassign [split $master_pin /] want_master pin_name
            if { $master_name != $want_master } { continue }
            set iterm [$inst findITerm $pin_name]
            if { $iterm == "NULL" } { continue }
            set net [$iterm getNet]
            if { $net == "NULL" } {
                puts "\[WARNING\] [$inst getName]/$pin_name has no net; no terminal placed"
                continue
            }
            if { [llength [$net getBTerms]] == 0 } {
                set bterm [odb::dbBTerm_create $net [$net getName]]
                $bterm setSigType [$net getSigType]
                $bterm setIoType INOUT
                puts "  created terminal [$net getName] for [$inst getName]/$pin_name"
            }
            place_io_terminals [$inst getName]/$pin_name
        }
    }
}

puts "\[INFO\] Removing I/O rows…"
remove_io_rows
