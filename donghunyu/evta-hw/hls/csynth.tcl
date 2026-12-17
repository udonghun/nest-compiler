# EVTA HLS synthesis: fetch / load / compute / store as four IP cores,
# the same split as TVM vta-hw hardware/xilinx/scripts/hls.tcl.
#
#   EVTA_HLS_DIR=hls EVTA_OUT=out/hls [EVTA_PERIOD=2] [EVTA_TOPS="fetch load"] \
#     vitis-run --mode hls --tcl hls/csynth.tcl
# (vitis-run has no -tclargs, so the arguments come in through the environment)
#
# Memory reshape/partition follows TVM pkg_config.py for this configuration
# (identical to TVM's zcu104 sample: inp 15, wgt 18, acc 17):
#   inp 128-bit rows: 1 bank, AXI ratio 1
#   wgt 2048-bit rows: 2 banks of 1024 bits, AXI ratio 8 (Vivado caps BRAM ports at 1024)
#   out 128-bit rows: 1 bank, AXI ratio 1
# TVM targets a 2 ns HLS clock for its 333 MHz UltraScale+ builds; that is the default here.

proc env_or {name default} {
  if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
  return $default
}
set hls_dir [file normalize [env_or EVTA_HLS_DIR hls]]
set out_dir [file normalize [env_or EVTA_OUT out/hls]]
set period  [env_or EVTA_PERIOD 2]
set tops    [env_or EVTA_TOPS {fetch load compute store}]
set part    xczu9eg-ffvb1156-2-e

file mkdir $out_dir
cd $out_dir

set inp_reshape 1 ; set inp_banks 1
set wgt_reshape 8 ; set wgt_banks 2
set out_reshape 1 ; set out_banks 1

proc mem_directives {fn mem reshape banks} {
  if {$reshape > 1} { set_directive_array_reshape -type block -factor $reshape -dim 2 $fn $mem }
  if {$banks > 1}   { set_directive_array_partition -type block -factor $banks -dim 2 $fn $mem }
}

foreach top $tops {
  open_project -reset evta_$top
  set_top $top
  add_files $hls_dir/vta.cc -cflags "-I$hls_dir -std=c++14"
  open_solution -reset soln -flow_target vivado
  set_part $part
  create_clock -period $period -name default
  # 32-bit DRAM address registers, 8 bytes apart, like the Vivado HLS cores the ETRI
  # runtime was written for (it writes 32-bit physical addresses at 0x10/0x18/0x20/0x28).
  config_interface -m_axi_addr64=false
  switch $top {
    load    { mem_directives load inp_mem $inp_reshape $inp_banks
              mem_directives load wgt_mem $wgt_reshape $wgt_banks }
    compute { mem_directives compute inp_mem $inp_reshape $inp_banks
              mem_directives compute wgt_mem $wgt_reshape $wgt_banks
              mem_directives compute out_mem $out_reshape $out_banks }
    store   { mem_directives store out_mem $out_reshape $out_banks }
  }
  csynth_design
  export_design -format ip_catalog
  close_project
}
exit
