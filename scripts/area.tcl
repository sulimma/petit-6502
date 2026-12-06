# Reproduce the out-of-context area measurement for the released 6502 core.
if {$argc != 0} {
  error "This flow uses a fixed configuration and takes no Tcl arguments."
}

set release_root [file normalize [file join [file dirname [info script]] ..]]
set output [file join $release_root temp]
file mkdir $output
cd $output

set part xcau10p-ffvb676-1-e
set_param general.maxThreads 2
set_param synth.maxThreads 1
create_project -in_memory -part $part

foreach source_file {
  36_cpu6502_pkg.vhd
  36_cpu6502_decode_grouped.vhd
  36_cpu6502_rf.vhd
  36_cpu6502_alu.vhd
  36_cpu6502_au10p.vhd
} {
  puts "AREA_SOURCE $source_file"
  read_vhdl -vhdl2008 [list [file join $release_root rtl $source_file]]
}
set options [list G_RF_STYLE=packed G_FSM_ENCODING=one_hot G_OPCODE_STORAGE=distributed]
puts "AREA_VARIANT $part [version -short] $options decoder=grouped datapath=pcpush"
synth_design -top cpu6502_au10p -part $part -mode out_of_context -flatten_hierarchy rebuilt \
    -directive AreaOptimized_high -resource_sharing on -generic $options
report_utilization -file utilization-synthesized.rpt

opt_design -directive ExploreArea
place_design -directive Default
report_utilization -file utilization-placed.rpt
set bram_cells [get_cells -quiet -hierarchical -filter {IS_PRIMITIVE && (REF_NAME =~ RAMB* || REF_NAME =~ FIFO18* || REF_NAME =~ FIFO36*)}]
if {[llength $bram_cells]} {
  error "Expected zero block RAM cells after placement, found $bram_cells"
}
puts "AREA_BRAM 0"
report_utilization -hierarchical -hierarchical_min_primitive_count 0 -file utilization-hierarchy.rpt
foreach block [get_cells -quiet -filter {IS_PRIMITIVE == 0}] {
  set fname [string map {/ _ : _} [get_property NAME $block]]
  report_utilization -cells $block -file "block-$fname.rpt"
}

route_design
report_route_status -file route-status.rpt
report_utilization -file utilization-routed.rpt

# Apply the analysis clock only after routing the out-of-context core.
set clock_period 10.000
create_clock -period $clock_period -name cpu_clk [get_ports clk_i]
set cpu_clock [get_clocks cpu_clk]
set registers [all_registers]
foreach {delay check} {max setup min hold} {
  report_timing -from $registers -to $registers -delay_type $delay -max_paths 1 -file timing-$check-register.rpt
  report_timing -from $cpu_clock -to $cpu_clock -delay_type $delay -max_paths 1 -file timing-$check-cpu.rpt
  set path [get_timing_paths -from $cpu_clock -to $cpu_clock -delay_type $delay -max_paths 1]
  if {![llength $path]} {
    error "No internal CPU $check timing path"
  }
  set slack [get_property SLACK $path]
  puts "AREA_TIMING $check slack_ns=$slack [get_property STARTPOINT_PIN $path] -> [get_property ENDPOINT_PIN $path]"
  if {$check eq "setup"} {
    set period [expr {$clock_period - $slack}]
    puts [format "AREA_MAX_FREQUENCY period_ns=%.3f mhz=%.3f" $period [expr {1000.0 / $period}]]
  }
}
report_timing_summary -file timing-routed.rpt
puts "AREA_ROUTED pcpush"

# Count the mapped LUTs nearest each write-data output of the routed core.
set cone_report [open write-data-cones.rpt w]
if {[catch {
  set all_luts {}
  puts $cone_report "LUT primitives in the first two cell levels of routed data_o fan-in."
  for {set bit 0} {$bit < 8} {incr bit} {
    set port_name [format {data_o[%d]} $bit]
    set port [get_ports -quiet -regexp [format {^data_o\[%d\]$} $bit]]
    if {![llength $port]} {
      error "Output port $port_name is missing"
    }
    puts $cone_report $port_name
    foreach levels {1 2} {
      set luts {}
      set cells [all_fanin -flat -only_cells -levels $levels -to $port]
      foreach cell $cells {
        set ref [get_property REF_NAME $cell]
        if {[string match LUT* $ref]} {
          lappend luts "[get_property NAME $cell] ($ref)"
        }
      }
      set luts [lsort -unique $luts]
      puts $cone_report "  $levels level(s): [llength $luts] LUT(s)"
      foreach lut $luts {
        puts $cone_report "    $lut"
      }
      if {$levels == 2} {
        lappend all_luts {*}$luts
      }
    }
  }
  puts $cone_report "Distinct LUTs across all bits through two levels: [llength [lsort -unique $all_luts]]"
} cone_error]} {
  puts $cone_report "Write-data cone diagnostic failed: $cone_error"
}
close $cone_report
exit
