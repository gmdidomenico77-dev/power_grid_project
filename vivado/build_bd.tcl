# Builds the PYNQ-Z2 bitstream for the relay-local LR consensus detector.
# Run from inside vivado/:  vivado -mode batch -source build_bd.tcl
# Needs the exported HLS IP (hls/run_hls.tcl) and the PYNQ-Z2 board files.
#
# Session pre-flight on the build machine:
#   tmux new -s build
#   source ~/Xilinx/Vivado/2024.1/settings64.sh
#   source ~/Xilinx/Vitis_HLS/2024.1/settings64.sh
#   export XILINX_VCXX=$XILINX_HLS/vcxx

set PROJ      pynq_lr
set BUILD     [file normalize ./build]
set PART      xc7z020clg400-1
set IP_REPO   [file normalize ../hls/lr_consensus_proj/solution1/impl/ip]
set USE_TIMER 1

# ---- project ----
# XHub installs board files here but batch Vivado does not always search it
set_param board.repoPaths [list $::env(HOME)/.Xilinx/Vivado/2024.1/xhub/board_store/xilinx_board_store/XilinxBoardStore/Vivado/2024.1/boards]
set BOARD [lindex [lsort [get_board_parts *pynq-z2*]] end]
if {$BOARD eq ""} { error "PYNQ-Z2 board files not found, install them with xhub first" }
puts "board part: $BOARD"

create_project $PROJ $BUILD -part $PART -force
set_property board_part $BOARD [current_project]
set_property ip_repo_paths $IP_REPO [current_project]
update_ip_catalog

set LR_VLNV [get_ipdefs -filter {NAME == lr_consensus}]
if {$LR_VLNV eq ""} { error "lr_consensus IP not found in $IP_REPO" }
puts "kernel IP: $LR_VLNV"

if {$USE_TIMER} {
    add_files -norecurse [file normalize src/stream_timer.v]
    update_compile_order -fileset sources_1
}

create_bd_design design_1

# ---- processing system: PYNQ-Z2 preset, 100 MHz fabric clock, HP0 for DMA ----
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 processing_system7_0]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "1" Master "Disable" Slave "Disable"} $ps
set_property -dict [list CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} CONFIG.PCW_USE_S_AXI_HP0 {1}] $ps

# ---- DMA in simple mode (no scatter-gather), 32-bit stream ----
set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 axi_dma_0]
set_property -dict [list \
    CONFIG.c_include_sg {0} \
    CONFIG.c_sg_length_width {26} \
    CONFIG.c_m_axis_mm2s_tdata_width {32} \
    CONFIG.c_include_mm2s {1} \
    CONFIG.c_include_s2mm {1}] $dma

# ---- the kernel, exactly as verified in cosim ----
create_bd_cell -type ip -vlnv $LR_VLNV lr_consensus_0
puts "kernel interfaces: [get_bd_intf_pins lr_consensus_0/*]"

# ---- streams: DMA -> kernel -> DMA, with the timer watching both links ----
if {$USE_TIMER} {
    create_bd_cell -type module -reference stream_timer stream_timer_0
    connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXIS_MM2S]     [get_bd_intf_pins stream_timer_0/s_axis_in]
    connect_bd_intf_net [get_bd_intf_pins stream_timer_0/m_axis_in]  [get_bd_intf_pins lr_consensus_0/in_r]
    connect_bd_intf_net [get_bd_intf_pins lr_consensus_0/out_r]      [get_bd_intf_pins stream_timer_0/s_axis_out]
    connect_bd_intf_net [get_bd_intf_pins stream_timer_0/m_axis_out] [get_bd_intf_pins axi_dma_0/S_AXIS_S2MM]
} else {
    connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXIS_MM2S] [get_bd_intf_pins lr_consensus_0/in_r]
    connect_bd_intf_net [get_bd_intf_pins lr_consensus_0/out_r]  [get_bd_intf_pins axi_dma_0/S_AXIS_S2MM]
}

# ---- AXI wiring: control ports on GP0, DMA data on HP0 ----
# automation adds the interconnects, the clock and the processor system reset
foreach s {axi_dma_0/S_AXI_LITE lr_consensus_0/s_axi_CONTROL} {
    apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
        -config {Master "/processing_system7_0/M_AXI_GP0" intc_ip "Auto" Clk_master "Auto" Clk_slave "Auto" Clk_xbar "Auto"} \
        [get_bd_intf_pins $s]
}
# DMA data path to DDR, wired by hand: both DMA masters share one SmartConnect into HP0
set rst [lindex [get_bd_cells -filter {VLNV =~ "xilinx.com:ip:proc_sys_reset:*"}] 0]
set smc [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 axi_smc_hp0]
set_property CONFIG.NUM_SI {2} $smc
connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXI_MM2S]   [get_bd_intf_pins axi_smc_hp0/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXI_S2MM]   [get_bd_intf_pins axi_smc_hp0/S01_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_smc_hp0/M00_AXI]    [get_bd_intf_pins processing_system7_0/S_AXI_HP0]

# everything runs on the one 100 MHz fabric clock; connect only pins still unconnected
foreach p {axi_smc_hp0/aclk axi_dma_0/m_axi_mm2s_aclk axi_dma_0/m_axi_s2mm_aclk processing_system7_0/S_AXI_HP0_ACLK} {
    if {[get_bd_nets -quiet -of_objects [get_bd_pins $p]] eq ""} {
        connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] [get_bd_pins $p]
    }
}
connect_bd_net [get_bd_pins $rst/peripheral_aresetn] [get_bd_pins axi_smc_hp0/aresetn]

# ---- timer readout through AXI GPIO, plus its clock and reset ----
if {$USE_TIMER} {
    set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 axi_gpio_0]
    set_property -dict [list CONFIG.C_ALL_INPUTS {1} CONFIG.C_GPIO_WIDTH {32}] $gpio
    apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
        -config {Master "/processing_system7_0/M_AXI_GP0" intc_ip "Auto" Clk_master "Auto" Clk_slave "Auto" Clk_xbar "Auto"} \
        [get_bd_intf_pins axi_gpio_0/S_AXI]
    connect_bd_net [get_bd_pins stream_timer_0/count] [get_bd_pins axi_gpio_0/gpio_io_i]

    set rst [lindex [get_bd_cells -filter {VLNV =~ "xilinx.com:ip:proc_sys_reset:*"}] 0]
    connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] [get_bd_pins stream_timer_0/aclk]
    connect_bd_net [get_bd_pins $rst/peripheral_aresetn]       [get_bd_pins stream_timer_0/aresetn]
}

# ---- addresses, check, wrapper ----
assign_bd_address
validate_bd_design
save_bd_design

make_wrapper -files [get_files design_1.bd] -top
add_files -norecurse $BUILD/$PROJ.gen/sources_1/bd/design_1/hdl/design_1_wrapper.v
set_property top design_1_wrapper [current_fileset]
update_compile_order -fileset sources_1

# ---- synthesis, implementation, bitstream ----
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "implementation failed, see $BUILD/$PROJ.runs/impl_1/runme.log"
}

# ---- deliverables: PYNQ needs the .bit and .hwh with matching base names ----
file mkdir output
file copy -force $BUILD/$PROJ.runs/impl_1/design_1_wrapper.bit output/design_1.bit
file copy -force $BUILD/$PROJ.gen/sources_1/bd/design_1/hw_handoff/design_1.hwh output/design_1.hwh

open_run impl_1
report_timing_summary -file output/timing_summary.rpt
report_utilization    -file output/utilization.rpt
puts "WNS (ns): [get_property SLACK [get_timing_paths -setup -max_paths 1]]"
puts "done: output/design_1.bit and output/design_1.hwh"