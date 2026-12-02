`timescale 1ns / 1ps

// UartTestCore: everything of the UART-to-DDR test design that runs on the MIG ui_clk.
// UartDdrBridge on MemArbiter port 2 (ports 0, 1, 3 idle) -> MemPort64ToMig -> MIG app_*.
// User logic is held in reset while ui_clk_sync_rst is high or init_calib_complete is low.
// Outputs: led[0] init_calib_complete, led[1] rx activity, led[2] tx activity (each held
// 52 ms per byte), led[3] last response was a NAK; 7-segment shows frames dropped (left 4
// hex digits) and frames received (right 4). STATUS reports bit 0 = calibration done.
// Timing: see UartDdrBridge; everything on ui_clk.

module UartTestCore #(
    parameter int CLKS_PER_BIT = 27
) (
    input  logic ui_clk,
    input  logic ui_clk_sync_rst,
    input  logic init_calib_complete,

    // Board I/O
    input  logic uart_rx_pin,
    output logic uart_tx_pin,
    output logic [3:0] led,
    output logic [6:0] seg,
    output logic dp,
    output logic [7:0] an,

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
    logic rx_byte, tx_active, last_nak, frame_lost, start_pulse;
    logic [15:0] frames_received, frames_lost;
    logic [21:0] rx_led_count, tx_led_count;

    // Bridge side of the arbiter (requester 2)
    logic br_req_valid, br_req_we;
    logic [23:0] br_req_addr;
    logic [63:0] br_req_wdata;
    logic [3:0] req_ready, rsp_valid;
    logic [23:0] req_addr [0:3];
    logic [63:0] req_wdata [0:3];
    logic [63:0] rsp_rdata;
    logic m_req_valid, m_req_we, m_req_ready, m_rsp_valid;
    logic [23:0] m_req_addr;
    logic [63:0] m_req_wdata, m_rsp_rdata;

    // Registered reset: MIG reset or calibration not done
    always_ff @(posedge ui_clk) user_rst <= ui_clk_sync_rst || !init_calib_complete;

    // LED stretchers: 2^22 clocks (52 ms) after the last byte; dropped-frame counter
    always_ff @(posedge ui_clk) begin
        if (user_rst) begin
            rx_led_count <= 0;
            tx_led_count <= 0;
            frames_lost <= 0;
        end else begin
            if (rx_byte) rx_led_count <= 22'h3FFFFF;
            else if (rx_led_count != 0) rx_led_count <= rx_led_count - 1'b1;
            if (tx_active) tx_led_count <= 22'h3FFFFF;
            else if (tx_led_count != 0) tx_led_count <= tx_led_count - 1'b1;
            if (frame_lost) frames_lost <= frames_lost + 1'b1;
        end
    end

    always_comb begin
        for (int i = 0; i < 4; i++) begin
            req_addr[i] = '0;
            req_wdata[i] = '0;
        end
        req_addr[2] = br_req_addr;
        req_wdata[2] = br_req_wdata;
    end

    // Output Function Logic Based on States
    assign led[0] = init_calib_complete;
    assign led[1] = (rx_led_count != 0);
    assign led[2] = (tx_led_count != 0);
    assign led[3] = last_nak;

    UartDdrBridge #(.CLKS_PER_BIT(CLKS_PER_BIT)) bridge (
        .clk(ui_clk), .rst(user_rst),
        .uart_rx_pin(uart_rx_pin), .uart_tx_pin(uart_tx_pin),
        .status_in({7'b0, init_calib_complete}), .start_pulse(start_pulse),
        .rx_byte(rx_byte), .tx_active(tx_active), .frames_received(frames_received),
        .last_nak(last_nak), .frame_lost(frame_lost),
        .m_req_valid(br_req_valid), .m_req_we(br_req_we), .m_req_addr(br_req_addr),
        .m_req_wdata(br_req_wdata), .m_req_ready(req_ready[2]),
        .m_rsp_valid(rsp_valid[2]), .m_rsp_rdata(rsp_rdata)
    );

    MemArbiter arbiter (
        .clk(ui_clk), .rst(user_rst),
        .req_valid({1'b0, br_req_valid, 2'b00}), .req_we({1'b0, br_req_we, 2'b00}),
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
        .clk(ui_clk), .rst(user_rst), .value({frames_lost, frames_received}),
        .seg(seg), .dp(dp), .an(an)
    );

endmodule
