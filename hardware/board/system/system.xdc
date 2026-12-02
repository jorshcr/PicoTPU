## system_top constraints for the Nexys A7-100T (xc7a100tcsg324-1). Built from mig_test.xdc,
## uart_test.xdc and camera_test.xdc: same pins, the camera block unchanged, LED[5] added.
##
## =====================  ASSUMED OV7670 WIRING: CONFIRM AGAINST THE BOARD  =====================
## OV7670 module without FIFO, 8-bit parallel, on Pmod JA (data) and JB (control). Pin numbers are
## the Pmod header pins (1-4 top row, 7-10 bottom row; 5/11 GND, 6/12 3.3 V).
##   JA1  C17  CAM_D[0]     JA7  D17  CAM_D[4]
##   JA2  D18  CAM_D[1]     JA8  E17  CAM_D[5]
##   JA3  E18  CAM_D[2]     JA9  F18  CAM_D[6]
##   JA4  G17  CAM_D[3]     JA10 G18  CAM_D[7]
##   JB1  D14  CAM_PCLK     JB7  E16  CAM_SIOC
##   JB2  F16  CAM_HREF     JB8  F13  CAM_SIOD  (pull-up enabled below)
##   JB3  G16  CAM_VSYNC    JB9  G13  CAM_RESET (active low, driven high)
##   JB4  H14  CAM_XCLK     JB10 H16  CAM_PWDN  (active high, driven low)
## If the physical wiring differs, change only the PACKAGE_PIN values in the camera block below.
## JB1 (D14) is not clock capable; JB3 (G16) and JB10 (H16) are MRCC pins, so wiring PCLK there
## would let the CLOCK_DEDICATED_ROUTE FALSE line be removed.
## ==============================================================================================
## Pin lines are taken from Digilent's master XDC, uncommented and otherwise unchanged:
##   https://github.com/Digilent/digilent-xdc/blob/master/Nexys-A7-100T-Master.xdc
##   (last commit touching it: 7583b4e7a6b8178afdb7f9e07f18162c48a89b0d, 2024-04-15)
## DDR2 pins and the DDR2 timing come from the MIG IP's own constraints (mig_nexys_a7.prj).

## Clock signal (100 MHz oscillator, into clk_wiz_cam)
set_property -dict { PACKAGE_PIN E3    IOSTANDARD LVCMOS33 } [get_ports { CLK100MHZ }]; #IO_L12P_T1_MRCC_35 Sch=clk100mhz
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports {CLK100MHZ}];

## LEDs
set_property -dict { PACKAGE_PIN H17   IOSTANDARD LVCMOS33 } [get_ports { LED[0] }]; #IO_L18P_T2_A24_15 Sch=led[0]
set_property -dict { PACKAGE_PIN K15   IOSTANDARD LVCMOS33 } [get_ports { LED[1] }]; #IO_L24P_T3_RS1_15 Sch=led[1]
set_property -dict { PACKAGE_PIN J13   IOSTANDARD LVCMOS33 } [get_ports { LED[2] }]; #IO_L17N_T2_A25_15 Sch=led[2]
set_property -dict { PACKAGE_PIN N14   IOSTANDARD LVCMOS33 } [get_ports { LED[3] }]; #IO_L8P_T1_D11_14 Sch=led[3]
set_property -dict { PACKAGE_PIN R18   IOSTANDARD LVCMOS33 } [get_ports { LED[4] }]; #IO_L7P_T1_D09_14 Sch=led[4]
set_property -dict { PACKAGE_PIN V17   IOSTANDARD LVCMOS33 } [get_ports { LED[5] }]; #IO_L18N_T2_A11_D27_14 Sch=led[5]

## 7 segment display
set_property -dict { PACKAGE_PIN T10   IOSTANDARD LVCMOS33 } [get_ports { CA }]; #IO_L24N_T3_A00_D16_14 Sch=ca
set_property -dict { PACKAGE_PIN R10   IOSTANDARD LVCMOS33 } [get_ports { CB }]; #IO_25_14 Sch=cb
set_property -dict { PACKAGE_PIN K16   IOSTANDARD LVCMOS33 } [get_ports { CC }]; #IO_25_15 Sch=cc
set_property -dict { PACKAGE_PIN K13   IOSTANDARD LVCMOS33 } [get_ports { CD }]; #IO_L17P_T2_A26_15 Sch=cd
set_property -dict { PACKAGE_PIN P15   IOSTANDARD LVCMOS33 } [get_ports { CE }]; #IO_L13P_T2_MRCC_14 Sch=ce
set_property -dict { PACKAGE_PIN T11   IOSTANDARD LVCMOS33 } [get_ports { CF }]; #IO_L19P_T3_A10_D26_14 Sch=cf
set_property -dict { PACKAGE_PIN L18   IOSTANDARD LVCMOS33 } [get_ports { CG }]; #IO_L4P_T0_D04_14 Sch=cg
set_property -dict { PACKAGE_PIN H15   IOSTANDARD LVCMOS33 } [get_ports { DP }]; #IO_L19N_T3_A21_VREF_15 Sch=dp
set_property -dict { PACKAGE_PIN J17   IOSTANDARD LVCMOS33 } [get_ports { AN[0] }]; #IO_L23P_T3_FOE_B_15 Sch=an[0]
set_property -dict { PACKAGE_PIN J18   IOSTANDARD LVCMOS33 } [get_ports { AN[1] }]; #IO_L23N_T3_FWE_B_15 Sch=an[1]
set_property -dict { PACKAGE_PIN T9    IOSTANDARD LVCMOS33 } [get_ports { AN[2] }]; #IO_L24P_T3_A01_D17_14 Sch=an[2]
set_property -dict { PACKAGE_PIN J14   IOSTANDARD LVCMOS33 } [get_ports { AN[3] }]; #IO_L19P_T3_A22_15 Sch=an[3]
set_property -dict { PACKAGE_PIN P14   IOSTANDARD LVCMOS33 } [get_ports { AN[4] }]; #IO_L8N_T1_D12_14 Sch=an[4]
set_property -dict { PACKAGE_PIN T14   IOSTANDARD LVCMOS33 } [get_ports { AN[5] }]; #IO_L14P_T2_SRCC_14 Sch=an[5]
set_property -dict { PACKAGE_PIN K2    IOSTANDARD LVCMOS33 } [get_ports { AN[6] }]; #IO_L23P_T3_35 Sch=an[6]
set_property -dict { PACKAGE_PIN U13   IOSTANDARD LVCMOS33 } [get_ports { AN[7] }]; #IO_L23N_T3_A02_D18_14 Sch=an[7]

## Buttons
set_property -dict { PACKAGE_PIN C12   IOSTANDARD LVCMOS33 } [get_ports { CPU_RESETN }]; #IO_L3P_T0_DQS_AD1P_15 Sch=cpu_resetn
set_property -dict { PACKAGE_PIN N17   IOSTANDARD LVCMOS33 } [get_ports { BTNC }]; #IO_L9P_T1_DQS_14 Sch=btnc
set_property -dict { PACKAGE_PIN M18   IOSTANDARD LVCMOS33 } [get_ports { BTNU }]; #IO_L4N_T0_D05_14 Sch=btnu

## USB-UART Interface (names from the PC side: UART_TXD_IN is the FTDI transmit line)
set_property -dict { PACKAGE_PIN C4    IOSTANDARD LVCMOS33 } [get_ports { UART_TXD_IN }]; #IO_L7P_T1_AD6P_35 Sch=uart_txd_in
set_property -dict { PACKAGE_PIN D4    IOSTANDARD LVCMOS33 } [get_ports { UART_RXD_OUT }]; #IO_L11N_T1_SRCC_35 Sch=uart_rxd_out

## Pmod Header JA: camera data (port names renamed from JA[n] to the camera signals above)
set_property -dict { PACKAGE_PIN C17   IOSTANDARD LVCMOS33 } [get_ports { CAM_D[0] }]; #IO_L20N_T3_A19_15 Sch=ja[1]
set_property -dict { PACKAGE_PIN D18   IOSTANDARD LVCMOS33 } [get_ports { CAM_D[1] }]; #IO_L21N_T3_DQS_A18_15 Sch=ja[2]
set_property -dict { PACKAGE_PIN E18   IOSTANDARD LVCMOS33 } [get_ports { CAM_D[2] }]; #IO_L21P_T3_DQS_15 Sch=ja[3]
set_property -dict { PACKAGE_PIN G17   IOSTANDARD LVCMOS33 } [get_ports { CAM_D[3] }]; #IO_L18N_T2_A23_15 Sch=ja[4]
set_property -dict { PACKAGE_PIN D17   IOSTANDARD LVCMOS33 } [get_ports { CAM_D[4] }]; #IO_L16N_T2_A27_15 Sch=ja[7]
set_property -dict { PACKAGE_PIN E17   IOSTANDARD LVCMOS33 } [get_ports { CAM_D[5] }]; #IO_L16P_T2_A28_15 Sch=ja[8]
set_property -dict { PACKAGE_PIN F18   IOSTANDARD LVCMOS33 } [get_ports { CAM_D[6] }]; #IO_L22N_T3_A16_15 Sch=ja[9]
set_property -dict { PACKAGE_PIN G18   IOSTANDARD LVCMOS33 } [get_ports { CAM_D[7] }]; #IO_L22P_T3_A17_15 Sch=ja[10]

## Pmod Header JB: camera control (port names renamed from JB[n] to the camera signals above)
set_property -dict { PACKAGE_PIN D14   IOSTANDARD LVCMOS33 } [get_ports { CAM_PCLK }]; #IO_L1P_T0_AD0P_15 Sch=jb[1]
set_property -dict { PACKAGE_PIN F16   IOSTANDARD LVCMOS33 } [get_ports { CAM_HREF }]; #IO_L14N_T2_SRCC_15 Sch=jb[2]
set_property -dict { PACKAGE_PIN G16   IOSTANDARD LVCMOS33 } [get_ports { CAM_VSYNC }]; #IO_L13N_T2_MRCC_15 Sch=jb[3]
set_property -dict { PACKAGE_PIN H14   IOSTANDARD LVCMOS33 } [get_ports { CAM_XCLK }]; #IO_L15P_T2_DQS_15 Sch=jb[4]
set_property -dict { PACKAGE_PIN E16   IOSTANDARD LVCMOS33 } [get_ports { CAM_SIOC }]; #IO_L11N_T1_SRCC_15 Sch=jb[7]
set_property -dict { PACKAGE_PIN F13   IOSTANDARD LVCMOS33 } [get_ports { CAM_SIOD }]; #IO_L5P_T0_AD9P_15 Sch=jb[8]
set_property -dict { PACKAGE_PIN G13   IOSTANDARD LVCMOS33 } [get_ports { CAM_RESET }]; #IO_0_15 Sch=jb[9]
set_property -dict { PACKAGE_PIN H16   IOSTANDARD LVCMOS33 } [get_ports { CAM_PWDN }]; #IO_L13P_T2_MRCC_15 Sch=jb[10]

## Not from the master XDC: camera timing.
## PCLK (24 MHz = XCLK, CLKRC/DBLV in ov7670_rgb565_vga.mem) is its own clock, asynchronous to
## every other clock; the only crossings are Ov7670Capture's AsyncFifo and 2-flop synchronizers.
create_clock -name cam_pclk -period 41.667 [get_ports { CAM_PCLK }]
set_clock_groups -asynchronous -group [get_clocks cam_pclk]
## PCLK enters on a pin that is not clock capable, so it reaches its BUFG over general routing;
## this allows that (more clock insertion delay, which the timing analysis includes; fine at 24 MHz).
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets CAM_PCLK_IBUF]
## Data, HREF and VSYNC change after the PCLK falling edge (datasheet output delay, assumed at
## most 5 ns) and are registered on the rising edge.
set_input_delay -clock cam_pclk -clock_fall -max 5.000 [get_ports { CAM_D[*] CAM_HREF CAM_VSYNC }]
set_input_delay -clock cam_pclk -clock_fall -min 0.000 [get_ports { CAM_D[*] CAM_HREF CAM_VSYNC }]
## SCCB is open drain on SIO_D; the module may also have its own pull-ups.
set_property PULLUP TRUE [get_ports { CAM_SIOD }]

## Not from the master XDC: board I/O is asynchronous to every clock (buttons and the UART input
## are synchronized in logic, the UART output is registered and only needs to be stable over a
## 333 ns bit, SCCB runs at 100 kHz from registers, XCLK is forwarded by an ODDR, the camera
## RESET/PWDN are constants, LEDs and the display are human-speed).
set_false_path -from [get_ports { CPU_RESETN BTNC BTNU UART_TXD_IN CAM_SIOD }]
set_false_path -to [get_ports { UART_RXD_OUT LED[*] CA CB CC CD CE CF CG DP AN[*] }]
set_false_path -to [get_ports { CAM_XCLK CAM_SIOC CAM_SIOD CAM_RESET CAM_PWDN }]

## Not from the master XDC: configuration bank voltage (bank 0 is 3.3 V on the Nexys A7)
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
