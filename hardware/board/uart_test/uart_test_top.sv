`timescale 1ns / 1ps

// uart_test_top: USB-UART to DDR2 link test for the Nexys A7-100T. Board wrapper around
// UartTestCore (UartDdrBridge on MemArbiter port 2), driven from the PC by fpga_link.py.
// CLK100MHZ -> clk_wiz_mig (Clocking Wizard IP): 100 MHz to the MIG sys_clk_i (No Buffer)
// and 200 MHz to clk_ref_i (IDELAYCTRL reference, No Buffer), per mig_nexys_a7.prj.
// mig_ddr2 (MIG 7-series IP, native interface) runs the DDR2 at 325 MHz with a 4:1 PHY,
// so ui_clk is 81.25 MHz; all user logic is in UartTestCore on ui_clk (3 Mbaud UART).
// CPU_RESETN (active low) resets the clock wizard and the MIG.
// Only the MIG ports every DDR2 native configuration has are connected: unlisted request
// inputs (app_sr_req, app_ref_req, app_zq_req) tie to 0 and status outputs are unused.
// Timing: MIG calibration takes a few hundred microseconds after reset release.

module uart_test_top #(
    parameter int CLKS_PER_BIT = 27    // 3 Mbaud at 81.25 MHz; 88 for 921600 baud
) (
    input  logic CLK100MHZ,
    input  logic CPU_RESETN,
    input  logic UART_TXD_IN,     // from the PC (FTDI TXD)
    output logic UART_RXD_OUT,    // to the PC (FTDI RXD)
    output logic [3:0] LED,
    output logic CA, CB, CC, CD, CE, CF, CG, DP,
    output logic [7:0] AN,

    //-------------------------------------------//

    // DDR2 pins, placed by the MIG IP constraints
    inout  wire [15:0] ddr2_dq,
    inout  wire [1:0] ddr2_dqs_n,
    inout  wire [1:0] ddr2_dqs_p,
    output wire [12:0] ddr2_addr,
    output wire [2:0] ddr2_ba,
    output wire ddr2_ras_n,
    output wire ddr2_cas_n,
    output wire ddr2_we_n,
    output wire [0:0] ddr2_ck_p,
    output wire [0:0] ddr2_ck_n,
    output wire [0:0] ddr2_cke,
    output wire [0:0] ddr2_cs_n,
    output wire [1:0] ddr2_dm,
    output wire [0:0] ddr2_odt
);
    logic clk_mig_sys, clk_mig_ref, clk_locked;
    logic ui_clk, ui_clk_sync_rst, init_calib_complete;
    logic [6:0] seg;

    // MIG user interface
    logic [26:0] app_addr;
    logic [2:0] app_cmd;
    logic app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    logic app_rd_data_valid, app_rd_data_end;
    logic [127:0] app_wdf_data, app_rd_data;
    logic [15:0] app_wdf_mask;

    assign {CG, CF, CE, CD, CC, CB, CA} = seg;

    clk_wiz_mig clocks (
        .clk_in1(CLK100MHZ),
        .reset(!CPU_RESETN),
        .clk_out1(clk_mig_sys),
        .clk_out2(clk_mig_ref),
        .locked(clk_locked)
    );

    mig_ddr2 mig (
        .ddr2_dq(ddr2_dq), .ddr2_dqs_n(ddr2_dqs_n), .ddr2_dqs_p(ddr2_dqs_p),
        .ddr2_addr(ddr2_addr), .ddr2_ba(ddr2_ba), .ddr2_ras_n(ddr2_ras_n),
        .ddr2_cas_n(ddr2_cas_n), .ddr2_we_n(ddr2_we_n), .ddr2_ck_p(ddr2_ck_p),
        .ddr2_ck_n(ddr2_ck_n), .ddr2_cke(ddr2_cke), .ddr2_cs_n(ddr2_cs_n),
        .ddr2_dm(ddr2_dm), .ddr2_odt(ddr2_odt),
        .sys_clk_i(clk_mig_sys),
        .clk_ref_i(clk_mig_ref),
        .sys_rst(CPU_RESETN && clk_locked),   // active low per the .prj
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy),
        .app_wdf_data(app_wdf_data), .app_wdf_end(app_wdf_end), .app_wdf_mask(app_wdf_mask),
        .app_wdf_wren(app_wdf_wren), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_end(app_rd_data_end),
        .app_rd_data_valid(app_rd_data_valid),
        .ui_clk(ui_clk), .ui_clk_sync_rst(ui_clk_sync_rst),
        .init_calib_complete(init_calib_complete)
    );

    UartTestCore #(.CLKS_PER_BIT(CLKS_PER_BIT)) core (
        .ui_clk(ui_clk), .ui_clk_sync_rst(ui_clk_sync_rst),
        .init_calib_complete(init_calib_complete),
        .uart_rx_pin(UART_TXD_IN), .uart_tx_pin(UART_RXD_OUT),
        .led(LED), .seg(seg), .dp(DP), .an(AN),
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy),
        .app_wdf_data(app_wdf_data), .app_wdf_end(app_wdf_end), .app_wdf_wren(app_wdf_wren),
        .app_wdf_mask(app_wdf_mask), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_valid(app_rd_data_valid),
        .app_rd_data_end(app_rd_data_end)
    );

endmodule
