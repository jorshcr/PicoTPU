`timescale 1ns / 1ps

// system_top: the full demo on the Nexys A7-100T (OV7670 camera, Tiny YOLOv2 INT8 on
// InferenceCore, DDR2 through the MIG, USB-UART to software/host/demo.py). Board wrapper around
// SystemCore (SystemController, Ov7670Sccb, Ov7670Capture, FramePrep, UartDdrBridge,
// InferenceCore, MemPort64ToMig) with the same clocking, MIG and camera pins as camera_test_top.
// CLK100MHZ -> clk_wiz_cam (Clocking Wizard IP): 100 MHz MIG sys_clk_i, 200 MHz clk_ref_i
// (both No Buffer, per mig_nexys_a7.prj) and 24 MHz camera XCLK.
// XCLK leaves through an ODDR (D1 = 1, D2 = 0) so the clock is forwarded, not routed as data.
// mig_ddr2 runs the DDR2 at 325 MHz with a 4:1 PHY, so ui_clk is 81.25 MHz.
// Camera: RESET is held inactive and PWDN low from configuration, so PCLK runs before the user
// logic leaves reset (Ov7670Capture needs it); the camera is reset by the SCCB table instead.
// SIO_D is open-drain style: driven when cam_siod_oe, else high impedance (pull-up in the XDC).
// CPU_RESETN (active low) resets the clock wizard and the MIG.
// Timing: MIG calibration takes a few hundred microseconds after reset release, then the SCCB
// table about 70 ms; one inference about 652 ms.

module system_top (
    input  logic CLK100MHZ,
    input  logic CPU_RESETN,
    input  logic BTNC,            // capture, then run
    input  logic BTNU,            // capture and run in one press
    input  logic UART_TXD_IN,     // from the PC (FTDI TXD)
    output logic UART_RXD_OUT,    // to the PC (FTDI RXD)
    output logic [5:0] LED,
    output logic CA, CB, CC, CD, CE, CF, CG, DP,
    output logic [7:0] AN,

    // OV7670 (pin mapping in system.xdc)
    input  logic [7:0] CAM_D,
    input  logic CAM_PCLK,
    input  logic CAM_HREF,
    input  logic CAM_VSYNC,
    output logic CAM_XCLK,
    output logic CAM_SIOC,
    inout  wire CAM_SIOD,
    output logic CAM_RESET,       // active low on the module
    output logic CAM_PWDN,        // active high on the module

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
    logic clk_mig_sys, clk_mig_ref, clk_xclk, clk_locked;
    logic ui_clk, ui_clk_sync_rst, init_calib_complete;
    logic [6:0] seg;
    logic siod_out, siod_oe;

    // MIG user interface
    logic [26:0] app_addr;
    logic [2:0] app_cmd;
    logic app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    logic app_rd_data_valid, app_rd_data_end;
    logic [127:0] app_wdf_data, app_rd_data;
    logic [15:0] app_wdf_mask;

    assign {CG, CF, CE, CD, CC, CB, CA} = seg;
    assign CAM_SIOD = siod_oe ? siod_out : 1'bz;
    assign CAM_RESET = 1'b1;
    assign CAM_PWDN = 1'b0;

    clk_wiz_cam clocks (
        .clk_in1(CLK100MHZ),
        .reset(!CPU_RESETN),
        .clk_out1(clk_mig_sys),
        .clk_out2(clk_mig_ref),
        .clk_out3(clk_xclk),
        .locked(clk_locked)
    );

    // Forward the 24 MHz XCLK to the camera pin
    ODDR #(.DDR_CLK_EDGE("OPPOSITE_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) xclk_forward (
        .Q(CAM_XCLK), .C(clk_xclk), .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(1'b0)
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

    SystemCore core (
        .ui_clk(ui_clk), .ui_clk_sync_rst(ui_clk_sync_rst),
        .init_calib_complete(init_calib_complete),
        .btnc(BTNC), .btnu(BTNU),
        .uart_rx_pin(UART_TXD_IN), .uart_tx_pin(UART_RXD_OUT),
        .led(LED), .seg(seg), .dp(DP), .an(AN),
        .cam_pclk(CAM_PCLK), .cam_vsync(CAM_VSYNC), .cam_href(CAM_HREF), .cam_data(CAM_D),
        .cam_sioc(CAM_SIOC), .cam_siod_out(siod_out), .cam_siod_oe(siod_oe),
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy),
        .app_wdf_data(app_wdf_data), .app_wdf_end(app_wdf_end), .app_wdf_wren(app_wdf_wren),
        .app_wdf_mask(app_wdf_mask), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_valid(app_rd_data_valid),
        .app_rd_data_end(app_rd_data_end)
    );

endmodule
