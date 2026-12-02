`timescale 1ns / 1ps

// CameraTestCore: the camera test design's logic on the MIG ui_clk (camera bus on PCLK inside
// Ov7670Capture). Ov7670Sccb configures the camera after reset. BTNC (or a UART START) captures
// one frame to the FRAME region; BTNU runs FramePrep into the network input map.
// MemArbiter port 2: UartDdrBridge (PC access). Port 3: Ov7670Capture and FramePrep through a
// mux that selects FramePrep while it is busy; a button only starts its block while the other
// is idle, so the two never share the port at the same time and only FramePrep reads.
// Outputs: led[0] calibration done, led[1] SCCB table done, led[2] frame captured, led[3]
// frame prepared, led[4] capture error (FIFO overflow or short frame); 7-segment: captures
// finished (left 4 hex digits) and UART frames received (right 4). UART STATUS byte: bit 0
// calibration, 1 SCCB done, 2 frame captured, 3 frame prepared, 4 capture error.
// Timing: see Ov7670Sccb (about 70 ms), Ov7670Capture (up to 2 frame times), FramePrep (3.5 ms).

module CameraTestCore #(
    parameter logic [23:0] FRAME_BASE = 24'h000000,   // export_ddr.py FRAME
    parameter logic [23:0] MAP_BASE = 24'h013000      // export_ddr.py FMAP_A, network input
) (
    input  logic ui_clk,
    input  logic ui_clk_sync_rst,
    input  logic init_calib_complete,

    // Board I/O
    input  logic btnc, btnu,
    input  logic uart_rx_pin,
    output logic uart_tx_pin,
    output logic [4:0] led,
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
    logic btnc_level, btnu_level, btnc_prev, btnu_prev;
    logic sccb_done, capture_busy, frame_done, capture_error, prep_busy, prep_done;
    logic [16:0] words_written;
    logic [7:0] entries_sent;
    logic [15:0] frames_received, captures;
    logic start_pulse, frame_done_prev;
    logic rx_byte, tx_active, last_nak, frame_lost;

    // Arbiter ports: 2 UART bridge, 3 camera mux
    logic br_req_valid, br_req_we;
    logic [23:0] br_req_addr;
    logic [63:0] br_req_wdata;
    logic cap_req_valid, cap_req_we, fp_req_valid, fp_req_we;
    logic [23:0] cap_req_addr, fp_req_addr;
    logic [63:0] cap_req_wdata, fp_req_wdata;
    logic [3:0] req_ready, rsp_valid;
    logic [23:0] req_addr [0:3];
    logic [63:0] req_wdata [0:3];
    logic [63:0] rsp_rdata;
    logic m_req_valid, m_req_we, m_req_ready, m_rsp_valid;
    logic [23:0] m_req_addr;
    logic [63:0] m_req_wdata, m_rsp_rdata;

    wire capture_start = ((btnc_level && !btnc_prev) || start_pulse) && !capture_busy && !prep_busy;
    wire prep_start = btnu_level && !btnu_prev && !capture_busy && !prep_busy;
    wire cam_req_valid = prep_busy ? fp_req_valid : cap_req_valid;
    wire cam_req_we = prep_busy ? fp_req_we : cap_req_we;

    // Registered reset: MIG reset or calibration not done (the camera itself is reset by SCCB)
    always_ff @(posedge ui_clk) user_rst <= ui_clk_sync_rst || !init_calib_complete;

    // Button edges and the finished-capture counter
    always_ff @(posedge ui_clk) begin
        if (user_rst) begin
            btnc_prev <= 0;
            btnu_prev <= 0;
            frame_done_prev <= 0;
            captures <= 0;
        end else begin
            btnc_prev <= btnc_level;
            btnu_prev <= btnu_level;
            frame_done_prev <= frame_done;
            if (frame_done && !frame_done_prev) captures <= captures + 1'b1;
        end
    end

    always_comb begin
        for (int i = 0; i < 4; i++) begin
            req_addr[i] = '0;
            req_wdata[i] = '0;
        end
        req_addr[2] = br_req_addr;
        req_wdata[2] = br_req_wdata;
        req_addr[3] = prep_busy ? fp_req_addr : cap_req_addr;
        req_wdata[3] = prep_busy ? fp_req_wdata : cap_req_wdata;
    end

    // Output Function Logic Based on States
    assign led = {capture_error, prep_done, frame_done, sccb_done, init_calib_complete};

    ButtonDebounce debounce_c (.clk(ui_clk), .rst(user_rst), .button(btnc), .pressed(btnc_level));
    ButtonDebounce debounce_u (.clk(ui_clk), .rst(user_rst), .button(btnu), .pressed(btnu_level));

    Ov7670Sccb sccb (
        .clk(ui_clk), .rst(user_rst), .done(sccb_done), .entries_sent(entries_sent),
        .sioc(cam_sioc), .siod_out(cam_siod_out), .siod_oe(cam_siod_oe)
    );

    Ov7670Capture capture (
        .clk(ui_clk), .rst(user_rst), .capture_start(capture_start), .frame_base(FRAME_BASE),
        .busy(capture_busy), .frame_done(frame_done), .capture_error(capture_error),
        .words_written(words_written),
        .pclk(cam_pclk), .cam_vsync(cam_vsync), .cam_href(cam_href), .cam_data(cam_data),
        .m_req_valid(cap_req_valid), .m_req_we(cap_req_we), .m_req_addr(cap_req_addr),
        .m_req_wdata(cap_req_wdata), .m_req_ready(req_ready[3] && !prep_busy)
    );

    FramePrep prep (
        .clk(ui_clk), .rst(user_rst), .start(prep_start), .frame_base(FRAME_BASE),
        .map_base(MAP_BASE), .busy(prep_busy), .done(prep_done),
        .m_req_valid(fp_req_valid), .m_req_we(fp_req_we), .m_req_addr(fp_req_addr),
        .m_req_wdata(fp_req_wdata), .m_req_ready(req_ready[3] && prep_busy),
        .m_rsp_valid(rsp_valid[3]), .m_rsp_rdata(rsp_rdata)
    );

    UartDdrBridge bridge (
        .clk(ui_clk), .rst(user_rst),
        .uart_rx_pin(uart_rx_pin), .uart_tx_pin(uart_tx_pin),
        .status_in({3'b0, capture_error, prep_done, frame_done, sccb_done, init_calib_complete}),
        .start_pulse(start_pulse),
        .rx_byte(rx_byte), .tx_active(tx_active), .frames_received(frames_received),
        .last_nak(last_nak), .frame_lost(frame_lost),
        .m_req_valid(br_req_valid), .m_req_we(br_req_we), .m_req_addr(br_req_addr),
        .m_req_wdata(br_req_wdata), .m_req_ready(req_ready[2]),
        .m_rsp_valid(rsp_valid[2]), .m_rsp_rdata(rsp_rdata)
    );

    MemArbiter arbiter (
        .clk(ui_clk), .rst(user_rst),
        .req_valid({cam_req_valid, br_req_valid, 2'b00}), .req_we({cam_req_we, br_req_we, 2'b00}),
        .req_addr(req_addr), .req_wdata(req_wdata),
        .req_ready(req_ready), .rsp_valid(rsp_valid), .rsp_rdata(rsp_rdata),
        .m_req_valid(m_req_valid), .m_req_we(m_req_we), .m_req_addr(m_req_addr),
        .m_req_wdata(m_req_wdata), .m_req_ready(m_req_ready),
        .m_rsp_valid(m_rsp_valid), .m_rsp_rdata(m_rsp_rdata)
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
        .clk(ui_clk), .rst(user_rst), .value({captures, frames_received}),
        .seg(seg), .dp(dp), .an(an)
    );

endmodule
