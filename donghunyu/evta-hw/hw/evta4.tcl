# EVTA multi-core block design for ZCU102 -> bitstream.
#
#   EVTA_IP=<dir with the four HLS IP zips> EVTA_OUT=<project dir> \
#   [EVTA_FREQ=300] [EVTA_CORES=4] [EVTA_JOBS=8] \
#     vivado -mode batch -source hw/evta4.tcl
#
# Based on TVM vta-hw hardware/xilinx/scripts/vivado.tcl (one core), extended to
# the layout the ETRI NEST-C runtime expects (vta_lib CMakeLists.txt, zcu102):
#   core n registers: fetch 0xA00n0000, load +0x1000, compute +0x2000, store +0x3000
#   (4 KB each, s_axi_CONTROL_BUS of the HLS cores, behind M_AXI_HPM0_FPD)
#   data: all m_axi ports of all cores -> S_AXI_HPC0_FPD (coherent), AxCACHE 1111,
#   AxPROT 010 as in TVM's UltraScale+ configs. The runtime is built with
#   VTA_COHERENT_ACCESSES=true and never flushes CPU caches, so the port must be
#   the coherent one.
#   clock: pl_clk0 (100 MHz at boot on the lab board, measured 2026-12-17) -> MMCM.
#
# Outputs in $EVTA_OUT/export: evta<cores>.bit, .hwh, timing and utilization reports,
# result.txt (WNS etc.).

proc env_or {name default} {
  if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
  return $default
}
set ip_dir [file normalize [env_or EVTA_IP out/ip]]
set out    [file normalize [env_or EVTA_OUT out/evta]]
set freq   [env_or EVTA_FREQ 300]
set cores  [env_or EVTA_CORES 4]
set jobs   [env_or EVTA_JOBS 8]
set part   xczu9eg-ffvb1156-2-e
set name   evta$cores

# memory geometry (hls/evta_spec.h defaults, banks as in hls/csynth.tcl)
set inp_width 128  ; set inp_depth 2048
set wgt_width 1024 ; set wgt_depth 1024 ; set wgt_banks 2
set out_width 128  ; set out_depth 2048
set insn_bytes 32  ; # 256-bit instructions

file mkdir $out
cd $out
create_project -force $name $out -part $part
set bp [lindex [lsort [get_board_parts -quiet *zcu102*]] end]
if {$bp ne ""} { set_property board_part $bp [current_project] }
puts "EVTA: board part '$bp', $cores cores at $freq MHz"

file mkdir ip_repo
set_property ip_repo_paths [list [file normalize ip_repo]] [current_project]
update_ip_catalog
foreach t {fetch load compute store} {
  update_ip_catalog -add_ip $ip_dir/xilinx_com_hls_${t}_1_0.zip -repo_path [file normalize ip_repo]
}
update_ip_catalog

# newest installed version of a Xilinx IP
proc vlnv {ip} {
  set defs [lsort -dictionary [get_ipdefs -all -filter "VLNV =~ xilinx.com:ip:${ip}:*"]]
  if {$defs eq ""} { error "IP $ip not found" }
  return [lindex $defs end]
}
proc hlsv {t} { return [lindex [lsort [get_ipdefs -all -filter "VLNV =~ xilinx.com:hls:${t}:*"]] end] }

create_bd_design $name
current_bd_design $name

# ---- processing system ----
set ps [create_bd_cell -type ip -vlnv [vlnv zynq_ultra_ps_e] processing_system]
if {$bp ne ""} {
  apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config {apply_board_preset "1"} $ps
}
set_property -dict [list \
  CONFIG.PSU__FPGA_PL0_ENABLE {1} \
  CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ {100} \
  CONFIG.PSU__USE__M_AXI_GP0 {1} \
  CONFIG.PSU__USE__M_AXI_GP1 {0} \
  CONFIG.PSU__USE__M_AXI_GP2 {0} \
  CONFIG.PSU__USE__S_AXI_GP0 {1} \
  CONFIG.PSU__SAXIGP0__DATA_WIDTH {128} \
] $ps

set clk [create_bd_cell -type ip -vlnv [vlnv clk_wiz] pll_clk]
# input frequency propagates from pl_clk0 (99.99 MHz as the PS really makes it)
set_property -dict [list \
  CONFIG.CLKOUT1_REQUESTED_OUT_FREQ $freq \
  CONFIG.RESET_PORT {resetn} \
  CONFIG.RESET_TYPE {ACTIVE_LOW} \
  CONFIG.USE_LOCKED {true} \
] $clk
set rst [create_bd_cell -type ip -vlnv [vlnv proc_sys_reset] proc_sys_reset]

connect_bd_net [get_bd_pins processing_system/pl_clk0] [get_bd_pins pll_clk/clk_in1]
connect_bd_net [get_bd_pins processing_system/pl_resetn0] [get_bd_pins pll_clk/resetn] \
  [get_bd_pins proc_sys_reset/ext_reset_in]
connect_bd_net [get_bd_pins pll_clk/locked] [get_bd_pins proc_sys_reset/dcm_locked]
set aclk [get_bd_pins pll_clk/clk_out1]
connect_bd_net $aclk [get_bd_pins proc_sys_reset/slowest_sync_clk] \
  [get_bd_pins processing_system/maxihpm0_fpd_aclk] [get_bd_pins processing_system/saxihpc0_fpd_aclk]
set peri_rstn [get_bd_pins proc_sys_reset/peripheral_aresetn]
set ic_rstn   [get_bd_pins proc_sys_reset/interconnect_aresetn]

# ---- control path: HPM0 -> one AXI interconnect -> 4 register files per core ----
set ctl [create_bd_cell -type ip -vlnv [vlnv axi_interconnect] ctl_xbar]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI [expr {4 * $cores}]] $ctl
connect_bd_intf_net [get_bd_intf_pins processing_system/M_AXI_HPM0_FPD] [get_bd_intf_pins ctl_xbar/S00_AXI]
connect_bd_net $aclk [get_bd_pins ctl_xbar/ACLK] [get_bd_pins ctl_xbar/S00_ACLK]
connect_bd_net $ic_rstn [get_bd_pins ctl_xbar/ARESETN]
connect_bd_net $peri_rstn [get_bd_pins ctl_xbar/S00_ARESETN]

# ---- data path: per-core SmartConnect (5 masters) -> top SmartConnect -> HPC0 ----
set top_smc [create_bd_cell -type ip -vlnv [vlnv smartconnect] data_smc]
set_property -dict [list CONFIG.NUM_SI $cores CONFIG.NUM_MI {1}] $top_smc
connect_bd_intf_net [get_bd_intf_pins data_smc/M00_AXI] [get_bd_intf_pins processing_system/S_AXI_HPC0_FPD]
connect_bd_net $aclk [get_bd_pins data_smc/aclk]
connect_bd_net $peri_rstn [get_bd_pins data_smc/aresetn]

proc fifo {cellname width_bytes depth} {
  set f [create_bd_cell -type ip -vlnv [vlnv fifo_generator] $cellname]
  set_property -dict [list \
    CONFIG.INTERFACE_TYPE {AXI_STREAM} \
    CONFIG.TDATA_NUM_BYTES $width_bytes \
    CONFIG.Input_Depth_axis $depth \
    CONFIG.Reset_Type {Asynchronous_Reset} \
    CONFIG.Full_Flags_Reset_Value {1} \
  ] $f
  return $f
}
# True dual-port RAM driven by two HLS bram ports. BRAM_Controller mode: the width
# and size come from the HLS ports (MEM_WIDTH / MEM_SIZE), one-cycle read latency.
proc bram {cellname width depth} {
  set b [create_bd_cell -type ip -vlnv [vlnv blk_mem_gen] $cellname]
  set_property -dict [list \
    CONFIG.use_bram_block {BRAM_Controller} \
    CONFIG.Memory_Type {True_Dual_Port_RAM} \
    CONFIG.Assume_Synchronous_Clk {true} \
  ] $b
  return $b
}
set cache {"1111"}
set prot  {"010"}
for {set n 0} {$n < $cores} {incr n} {
  set f [create_bd_cell -type ip -vlnv [hlsv fetch]   fetch_$n]
  set l [create_bd_cell -type ip -vlnv [hlsv load]    load_$n]
  set c [create_bd_cell -type ip -vlnv [hlsv compute] compute_$n]
  set s [create_bd_cell -type ip -vlnv [hlsv store]   store_$n]
  set_property -dict [list CONFIG.C_M_AXI_INS_PORT_CACHE_VALUE $cache CONFIG.C_M_AXI_INS_PORT_PROT_VALUE $prot] $f
  set_property -dict [list CONFIG.C_M_AXI_DATA_PORT_CACHE_VALUE $cache CONFIG.C_M_AXI_DATA_PORT_PROT_VALUE $prot] $l
  set_property -dict [list CONFIG.C_M_AXI_DATA_PORT_CACHE_VALUE $cache CONFIG.C_M_AXI_DATA_PORT_PROT_VALUE $prot \
                           CONFIG.C_M_AXI_UOP_PORT_CACHE_VALUE $cache  CONFIG.C_M_AXI_UOP_PORT_PROT_VALUE $prot] $c
  set_property -dict [list CONFIG.C_M_AXI_DATA_PORT_CACHE_VALUE $cache CONFIG.C_M_AXI_DATA_PORT_PROT_VALUE $prot] $s

  # instruction queues (fetch -> stages) and dependence token queues, as in TVM
  foreach q {load_queue gemm_queue store_queue} { fifo ${q}_$n $insn_bytes 512 }
  foreach q {l2g g2l g2s s2g} { fifo ${q}_queue_$n 1 1024 }
  connect_bd_intf_net [get_bd_intf_pins fetch_$n/load_queue]  [get_bd_intf_pins load_queue_$n/S_AXIS]
  connect_bd_intf_net [get_bd_intf_pins fetch_$n/gemm_queue]  [get_bd_intf_pins gemm_queue_$n/S_AXIS]
  connect_bd_intf_net [get_bd_intf_pins fetch_$n/store_queue] [get_bd_intf_pins store_queue_$n/S_AXIS]
  connect_bd_intf_net [get_bd_intf_pins load_queue_$n/M_AXIS]  [get_bd_intf_pins load_$n/load_queue]
  connect_bd_intf_net [get_bd_intf_pins gemm_queue_$n/M_AXIS]  [get_bd_intf_pins compute_$n/gemm_queue]
  connect_bd_intf_net [get_bd_intf_pins store_queue_$n/M_AXIS] [get_bd_intf_pins store_$n/store_queue]
  connect_bd_intf_net [get_bd_intf_pins load_$n/l2g_dep_queue]    [get_bd_intf_pins l2g_queue_$n/S_AXIS]
  connect_bd_intf_net [get_bd_intf_pins l2g_queue_$n/M_AXIS]      [get_bd_intf_pins compute_$n/l2g_dep_queue]
  connect_bd_intf_net [get_bd_intf_pins compute_$n/g2l_dep_queue] [get_bd_intf_pins g2l_queue_$n/S_AXIS]
  connect_bd_intf_net [get_bd_intf_pins g2l_queue_$n/M_AXIS]      [get_bd_intf_pins load_$n/g2l_dep_queue]
  connect_bd_intf_net [get_bd_intf_pins compute_$n/g2s_dep_queue] [get_bd_intf_pins g2s_queue_$n/S_AXIS]
  connect_bd_intf_net [get_bd_intf_pins g2s_queue_$n/M_AXIS]      [get_bd_intf_pins store_$n/g2s_dep_queue]
  connect_bd_intf_net [get_bd_intf_pins store_$n/s2g_dep_queue]   [get_bd_intf_pins s2g_queue_$n/S_AXIS]
  connect_bd_intf_net [get_bd_intf_pins s2g_queue_$n/M_AXIS]      [get_bd_intf_pins compute_$n/s2g_dep_queue]

  # on-chip buffers shared between stages (port A: writer side, port B: reader side)
  bram inp_mem_$n $inp_width $inp_depth
  connect_bd_intf_net [get_bd_intf_pins inp_mem_$n/BRAM_PORTA] [get_bd_intf_pins load_$n/inp_mem_PORTA]
  connect_bd_intf_net [get_bd_intf_pins inp_mem_$n/BRAM_PORTB] [get_bd_intf_pins compute_$n/inp_mem_PORTA]
  for {set b 0} {$b < $wgt_banks} {incr b} {
    bram wgt_mem_${b}_$n $wgt_width $wgt_depth
    connect_bd_intf_net [get_bd_intf_pins wgt_mem_${b}_$n/BRAM_PORTA] [get_bd_intf_pins load_$n/wgt_mem_${b}_PORTA]
    connect_bd_intf_net [get_bd_intf_pins wgt_mem_${b}_$n/BRAM_PORTB] [get_bd_intf_pins compute_$n/wgt_mem_${b}_PORTA]
  }
  bram out_mem_$n $out_width $out_depth
  connect_bd_intf_net [get_bd_intf_pins out_mem_$n/BRAM_PORTA] [get_bd_intf_pins compute_$n/out_mem_PORTA]
  connect_bd_intf_net [get_bd_intf_pins out_mem_$n/BRAM_PORTB] [get_bd_intf_pins store_$n/out_mem_PORTA]

  # registers
  set k 0
  foreach u [list fetch_$n load_$n compute_$n store_$n] {
    set mi [format "M%02d" [expr {4 * $n + $k}]]
    connect_bd_intf_net [get_bd_intf_pins ctl_xbar/${mi}_AXI] [get_bd_intf_pins $u/s_axi_CONTROL_BUS]
    connect_bd_net $aclk [get_bd_pins ctl_xbar/${mi}_ACLK]
    connect_bd_net $peri_rstn [get_bd_pins ctl_xbar/${mi}_ARESETN]
    incr k
  }

  # data masters
  set smc [create_bd_cell -type ip -vlnv [vlnv smartconnect] data_smc_$n]
  set_property -dict [list CONFIG.NUM_SI {5} CONFIG.NUM_MI {1}] $smc
  connect_bd_intf_net [get_bd_intf_pins fetch_$n/m_axi_ins_port]    [get_bd_intf_pins data_smc_$n/S00_AXI]
  connect_bd_intf_net [get_bd_intf_pins load_$n/m_axi_data_port]    [get_bd_intf_pins data_smc_$n/S01_AXI]
  connect_bd_intf_net [get_bd_intf_pins compute_$n/m_axi_uop_port]  [get_bd_intf_pins data_smc_$n/S02_AXI]
  connect_bd_intf_net [get_bd_intf_pins compute_$n/m_axi_data_port] [get_bd_intf_pins data_smc_$n/S03_AXI]
  connect_bd_intf_net [get_bd_intf_pins store_$n/m_axi_data_port]   [get_bd_intf_pins data_smc_$n/S04_AXI]
  connect_bd_intf_net [get_bd_intf_pins data_smc_$n/M00_AXI] [get_bd_intf_pins data_smc/[format "S%02d_AXI" $n]]

  # clocks and resets
  foreach p [list fetch_$n/ap_clk load_$n/ap_clk compute_$n/ap_clk store_$n/ap_clk data_smc_$n/aclk] {
    connect_bd_net $aclk [get_bd_pins $p]
  }
  foreach p [list fetch_$n/ap_rst_n load_$n/ap_rst_n compute_$n/ap_rst_n store_$n/ap_rst_n data_smc_$n/aresetn] {
    connect_bd_net $peri_rstn [get_bd_pins $p]
  }
  foreach q {load_queue gemm_queue store_queue l2g_queue g2l_queue g2s_queue s2g_queue} {
    connect_bd_net $aclk [get_bd_pins ${q}_$n/s_aclk]
    connect_bd_net $peri_rstn [get_bd_pins ${q}_$n/s_aresetn]
  }
}

# ---- addresses ----
set psdata [get_bd_addr_spaces processing_system/Data]
for {set n 0} {$n < $cores} {incr n} {
  set k 0
  foreach u [list fetch_$n load_$n compute_$n store_$n] {
    set off [format 0x%08X [expr {0xA0000000 + 0x10000 * $n + 0x1000 * $k}]]
    assign_bd_address -target_address_space $psdata -offset $off -range 4K [get_bd_addr_segs $u/s_axi_CONTROL_BUS/Reg]
    incr k
  }
}
# every VTA master sees DDR through HPC0
assign_bd_address
puts "EVTA: address map"
foreach seg [get_bd_addr_segs -of_objects $psdata] {
  puts [format "  %-50s %s %s" [get_property NAME $seg] [get_property OFFSET $seg] [get_property RANGE $seg]]
}

validate_bd_design
save_bd_design
if {[env_or EVTA_STOP ""] eq "bd"} { puts "EVTA: block design valid, stopping (EVTA_STOP=bd)"; exit }
set bdfile [get_files $name.bd]
make_wrapper -files $bdfile -top
add_files -norecurse [file join [file dirname $bdfile] hdl ${name}_wrapper.v]
set_property top ${name}_wrapper [current_fileset]
update_compile_order -fileset sources_1

launch_runs impl_1 -to_step write_bitstream -jobs $jobs
wait_on_run impl_1

file mkdir export
open_run impl_1
report_timing_summary -file export/timing.txt
report_utilization -file export/utilization.txt
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
set bit [glob -nocomplain $out/$name.runs/impl_1/*.bit]
set fh [open export/result.txt w]
puts $fh "cores $cores"
puts $fh "freq_mhz $freq"
puts $fh "wns_ns $wns"
puts $fh "whs_ns $whs"
puts $fh "bitstream [expr {$bit ne "" ? "yes" : "no"}]"
close $fh
if {$bit ne ""} { file copy -force [lindex $bit 0] export/$name.bit }
foreach h [glob -nocomplain $out/$name.gen/sources_1/bd/$name/hw_handoff/*.hwh] { file copy -force $h export/$name.hwh }
puts "EVTA: done, WNS $wns ns, WHS $whs ns, bitstream [expr {$bit ne "" ? "yes" : "no"}]"
exit
