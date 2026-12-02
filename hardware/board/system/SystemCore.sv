`timescale 1ns / 1ps

// SystemCore: the full demo's logic on the MIG ui_clk (camera bus on PCLK inside Ov7670Capture).
// SystemController sequences Ov7670Sccb, Ov7670Capture, FramePrep and InferenceCore; the PC
// talks to UartDdrBridge (model upload, START modes, STATUS, reading the frame and the output).
// Memory: InferenceCore's MemArbiter, port 0 conv, port 1 pool, port 2 the UART bridge, port 3
// Ov7670Capture or FramePrep through a mux that selects FramePrep while it is busy (the
// controller runs them one after the other), then MemPort64ToMig to the MIG.
// Outputs: led[5:0] = calibration done, model loaded, frame captured and prepared, network
// running, last run done, error; 7-segment: controller state code (left 4 hex digits) and the
// last run time in milliseconds (right 4 decimal digits). UART STATUS byte: SystemController.
// Timing: SCCB table about 70 ms after calibration; capture up to 2 frame times (67 ms);
// FramePrep 3.5 ms; network 652 ms (InferenceCore_real at 81.25 MHz).

module SystemCore #(
    parameter string TABLE_FILE = "layer_table_256.mem",
    parameter int NUM_STEPS = 15,
    parameter logic [23:0] FRAME_BASE = 24'h000000,    // export_ddr.py FRAME
    parameter logic [23:0] MAP_BASE = 24'h013000,      // export_ddr.py FMAP_A, network input
    parameter int CLKS_PER_BIT = 27,                   // 3 Mbaud at 81.25 MHz
    parameter int TIMEOUT_CLKS = 16777216,
    parameter int CLKS_PER_MS = 81250,
    parameter string SCCB_TABLE_FILE = "ov7670_rgb565_vga.mem",
    parameter int SCCB_QUARTER_CLKS = 203,
    parameter int SCCB_STARTUP_CLKS = 812500,
    parameter int SCCB_RESET_WAIT_CLKS = 812500
) (
    input  logic ui_clk,
    input  logic ui_clk_sync_rst,
    input  logic init_calib_complete,

    // Board I/O
    input  logic btnc, btnu,
    input  logic uart_rx_pin,
    output logic uart_tx_pin,
    output logic [5:0] led,
    output logic [6:0] seg,
    output logic dp,
    output logic [7:0] an,

    // Camera
    input  logic cam_pclk, cam_vsync, cam_href,
    input  logic [7:0] cam_data,
    output logic cam_sioc, cam_siod_out, cam_siod_oe,

    //-------------------------------------------//

    // MIG user interface
    output logic [26:0] app_addr,
    output logic [2:0] app_cmd,
    output logic app_en,
    input  logic app_rdy,
    output logic [127:0] app_wdf_data,
    output logic app_wdf_end,
    output logic app_wdf_wren,
    output logic [15:0] app_wdf_mask,
    input  logic app_wdf_rdy,
    input  logic [127:0] app_rd_data,
    input  logic app_rd_data_valid,
    input  logic app_rd_data_end
);
    logic user_rst, adapter_idle;
    logic btnc_level, btnu_level;
    logic sccb_done, capture_start, capture_busy, frame_done, capture_error;
    logic prep_start, prep_busy, prep_done;
    logic net_start, net_done, net_error, step_done;
    logic [4:0] error_step, step_index;
    logic [16:0] words_written;
    logic [7:0] entries_sent, start_mode, status_byte;
    logic [3:0] state_code;
    logic [15:0] frames_received, run_ms_bcd;
    logic start_pulse, rx_byte, tx_active, last_nak, frame_lost;

    // External arbiter ports: index 0 = port 2 (UART bridge), 1 = port 3 (camera mux)
    logic br_req_valid, br_req_we;
    logic [23:0] br_req_addr;
    logic [63:0] br_req_wdata;
    logic cap_req_valid, cap_req_we, fp_req_valid, fp_req_we;
    logic [23:0] cap_req_addr, fp_req_addr;
    logic [63:0] cap_req_wdata, fp_req_wdata;
    logic [1:0] ext_req_ready, ext_rsp_valid;
    logic [23:0] ext_req_addr [0:1];
    logic [63:0] ext_req_wdata [0:1];
    logic [63:0] ext_rsp_rdata;
    logic m_req_valid, m_req_we, m_req_ready, m_rsp_valid;
    logic [23:0] m_req_addr;
    logic [63:0] m_req_wdata, m_rsp_rdata;

    wire cam_req_valid = prep_busy ? fp_req_valid : cap_req_valid;
    wire cam_req_we = prep_busy ? fp_req_we : cap_req_we;

    // Registered reset: MIG reset or calibration not done (the camera itself is reset by SCCB)
    always_ff @(posedge ui_clk) user_rst <= ui_clk_sync_rst || !init_calib_complete;

    assign ext_req_addr[0] = br_req_addr;
    assign ext_req_wdata[0] = br_req_wdata;
    assign ext_req_addr[1] = prep_busy ? fp_req_addr : cap_req_addr;
    assign ext_req_wdata[1] = prep_busy ? fp_req_wdata : cap_req_wdata;

    ButtonDebounce debounce_c (.clk(ui_clk), .rst(user_rst), .button(btnc), .pressed(btnc_level));
    ButtonDebounce debounce_u (.clk(ui_clk), .rst(user_rst), .button(btnu), .pressed(btnu_level));

    SystemController #(.CLKS_PER_MS(CLKS_PER_MS)) controller (
        .clk(ui_clk), .rst(user_rst),
        .calib_done(init_calib_complete), .sccb_done(sccb_done),
        .btnc_level(btnc_level), .btnu_level(btnu_level),
        .uart_start(start_pulse), .uart_mode(start_mode),
        .capture_start(capture_start), .frame_done(frame_done), .capture_error(capture_error),
        .prep_start(prep_start), .prep_done(prep_done),
        .net_start(net_start), .net_done(net_done), .net_error(net_error),
        .error_step(error_step),
        .state_code(state_code), .status_byte(status_byte), .leds(led), .run_ms_bcd(run_ms_bcd)
    );

    Ov7670Sccb #(.TABLE_FILE(SCCB_TABLE_FILE), .QUARTER_CLKS(SCCB_QUARTER_CLKS), .STARTUP_CLKS(SCCB_STARTUP_CLKS),
                 .RESET_WAIT_CLKS(SCCB_RESET_WAIT_CLKS)) sccb (
        .clk(ui_clk), .rst(user_rst), .done(sccb_done), .entries_sent(entries_sent),
        .sioc(cam_sioc), .siod_out(cam_siod_out), .siod_oe(cam_siod_oe)
    );

    Ov7670Capture capture (
        .clk(ui_clk), .rst(user_rst), .capture_start(capture_start), .frame_base(FRAME_BASE),
        .busy(capture_busy), .frame_done(frame_done), .capture_error(capture_error),
        .words_written(words_written),
        .pclk(cam_pclk), .cam_vsync(cam_vsync), .cam_href(cam_href), .cam_data(cam_data),
        .m_req_valid(cap_req_valid), .m_req_we(cap_req_we), .m_req_addr(cap_req_addr),
        .m_req_wdata(cap_req_wdata), .m_req_ready(ext_req_ready[1] && !prep_busy)
    );

    FramePrep prep (
        .clk(ui_clk), .rst(user_rst), .start(prep_start), .frame_base(FRAME_BASE),
        .map_base(MAP_BASE), .busy(prep_busy), .done(prep_done),
        .m_req_valid(fp_req_valid), .m_req_we(fp_req_we), .m_req_addr(fp_req_addr),
        .m_req_wdata(fp_req_wdata), .m_req_ready(ext_req_ready[1] && prep_busy),
        .m_rsp_valid(ext_rsp_valid[1]), .m_rsp_rdata(ext_rsp_rdata)
    );

    UartDdrBridge #(.CLKS_PER_BIT(CLKS_PER_BIT), .TIMEOUT_CLKS(TIMEOUT_CLKS)) bridge (
        .clk(ui_clk), .rst(user_rst),
        .uart_rx_pin(uart_rx_pin), .uart_tx_pin(uart_tx_pin),
        .status_in(status_byte), .start_pulse(start_pulse), .start_mode(start_mode),
        .rx_byte(rx_byte), .tx_active(tx_active), .frames_received(frames_received),
        .last_nak(last_nak), .frame_lost(frame_lost),
        .m_req_valid(br_req_valid), .m_req_we(br_req_we), .m_req_addr(br_req_addr),
        .m_req_wdata(br_req_wdata), .m_req_ready(ext_req_ready[0]),
        .m_rsp_valid(ext_rsp_valid[0]), .m_rsp_rdata(ext_rsp_rdata)
    );

    InferenceCore #(.TABLE_FILE(TABLE_FILE), .NUM_STEPS(NUM_STEPS)) core (
        .clk(ui_clk), .rst(user_rst),
        .net_start(net_start), .net_done(net_done), .net_error(net_error),
        .error_step(error_step), .step_index(step_index), .step_done(step_done),
        .ext_req_valid({cam_req_valid, br_req_valid}), .ext_req_we({cam_req_we, br_req_we}),
        .ext_req_addr(ext_req_addr), .ext_req_wdata(ext_req_wdata),
        .ext_req_ready(ext_req_ready), .ext_rsp_valid(ext_rsp_valid), .ext_rsp_rdata(ext_rsp_rdata),
        .m_req_valid(m_req_valid), .m_req_we(m_req_we), .m_req_addr(m_req_addr),
        .m_req_wdata(m_req_wdata), .m_req_ready(m_req_ready),
        .m_rsp_valid(m_rsp_valid), .m_rsp_rdata(m_rsp_rdata), .mem_idle(adapter_idle)
    );

    MemPort64ToMig adapter (
        .clk(ui_clk), .rst(user_rst),
        .m_req_valid(m_req_valid), .m_req_we(m_req_we), .m_req_addr(m_req_addr),
        .m_req_wdata(m_req_wdata), .m_req_ready(m_req_ready),
        .m_rsp_valid(m_rsp_valid), .m_rsp_rdata(m_rsp_rdata), .idle(adapter_idle),
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy),
        .app_wdf_data(app_wdf_data), .app_wdf_end(app_wdf_end), .app_wdf_wren(app_wdf_wren),
        .app_wdf_mask(app_wdf_mask), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_valid(app_rd_data_valid),
        .app_rd_data_end(app_rd_data_end)
    );

    SevenSegHex display (
        .clk(ui_clk), .rst(user_rst), .value({12'b0, state_code, run_ms_bcd}),
        .seg(seg), .dp(dp), .an(an)
    );

endmodule
