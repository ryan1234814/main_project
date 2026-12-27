# Compile the Bluespec-generated Shakti-C Verilog and elaborate an XSim snapshot.
set repo [file normalize [file join [file dirname [info script]] ..]]
if {[info exists ::env(SHAKTI_DIR)]} {
  set shakti [file normalize $::env(SHAKTI_DIR)]
} else {
  set shakti [file join $repo shakti-c]
}
set work [file join $repo vivado xsim-work]
set vdir [file join $shakti build hw verilog]
set tb [file join $repo vivado tb_mkTbSoc.sv]

if {![file exists [file join $vdir mkTbSoc.v]]} {
  error "Missing generated Shakti Verilog. Run gmake generate_verilog in $shakti first."
}
if {![file exists [file join $work code.mem]]} {
  error "Missing $work/code.mem. Run bash vivado/build-aiss-image.sh first."
}

file mkdir $work
foreach boot_file {boot.MSB boot.LSB} {
  set boot_source [file join $shakti bin $boot_file]
  if {![file exists $boot_source]} {
    error "Missing generated Shakti boot ROM: $boot_source. Run gmake generate_boot_files in $shakti first."
  }
  file copy -force $boot_source [file join $work $boot_file]
}
cd $work
set sources [glob -nocomplain [file join $vdir *.v]]
if {[llength $sources] == 0} {
  error "No Verilog sources found in $vdir"
}
set bram1 [file join $shakti common_verilog BRAM1Load.v]
if {![file exists $bram1]} {
  error "Missing required Shakti support module: $bram1"
}

# BRAM1Load is not copied by the upstream Shakti generate_verilog target.
# The include paths mirror its Verilator build's library search paths.
exec xvlog --sv -i $vdir -i [file join $shakti common_verilog] \
     -i [file join $shakti src fpu hardfloat verilog_src] {*}$sources $bram1 $tb \
     >@stdout 2>@stderr
exec xelab tb_mkTbSoc -debug typical -s aiss_xsim >@stdout 2>@stderr
puts "Created XSim snapshot: $work/aiss_xsim"
