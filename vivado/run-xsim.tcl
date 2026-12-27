# Build the XSim snapshot and run the bare-metal AISS smoke test to completion.
set here [file dirname [file normalize [info script]]]
source [file join $here create-xsim.tcl]
exec xsim aiss_xsim -runall -testplusarg MAX_CYCLES=10000000 >@stdout 2>@stderr

set app_log [file join [pwd] app_log]
if {![file exists $app_log]} {
  error "XSim finished without producing app_log"
}
set fp [open $app_log r]
set app_output [read $fp]
close $fp
puts $app_output
if {[string first "AISS PASS" $app_output] < 0} {
  error "AISS smoke test did not report AISS PASS"
}
