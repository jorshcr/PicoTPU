`timescale 1ns / 1ps

// MigTestCore: everything of the DDR2 bring-up design that runs on the MIG ui_clk.
// MigPatternTester on MemArbiter port 0 (ports 1 to 3 idle) -> MemPort64ToMig -> MIG app_*.
// User logic is held in reset while ui_clk_sync_rst is high or init_calib_complete is low;
// the debounced BTNC also resets the tester.
// Outputs: led[0] init_calib_complete, led[1] passes done and no error, led[2] any error,
// led[3] heartbeat; 7-segment shows pass count (left 4 digits) and error count (right 4).
// Timing: see MigPatternTester; everything on ui_clk.

module MigTestCore (
    input  logic ui_clk,
    input  logic ui_clk_sync_rst,
    input  logic init_calib_complete,

    // Board I/O
    input  logic btnc,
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
    logic user_rst, tester_rst, btn_pressed, adapter_idle;
    logic [15:0] pass_count, error_count;
    logic [25:0] heartbeat;

    // Tester side of the arbiter (requester 0)
    logic test_req_valid, test_req_we;
    logic [23:0] test_req_addr;
    logic [63:0] test_req_wdata;
    logic [3:0] req_ready, rsp_valid;
    logic [23:0] req_addr [0:3];
    logic [63:0] req_wdata [0:3];
    logic [63:0] rsp_rdata;
    logic m_req_valid, m_req_we, m_req_ready, m_rsp_valid;
    logic [23:0] m_req_addr;
    logic [63:0] m_req_wdata, m_rsp_rdata;

    // Registered reset: MIG reset or calibration not done
    always_ff @(posedge ui_clk) begin
        user_rst <= ui_clk_sync_rst || !init_calib_complete;
        tester_rst <= ui_clk_sync_rst || !init_calib_complete || btn_pressed;
    end

    always_ff @(posedge ui_clk) begin
        if (user_rst) heartbeat <= 0;
        else heartbeat <= heartbeat + 1'b1;
    end

    always_comb begin
        for (int i = 0; i < 4; i++) begin
            req_addr[i] = '0;
            req_wdata[i] = '0;
        end
        req_addr[0] = test_req_addr;
        req_wdata[0] = test_req_wdata;
    end

    // Output Function Logic Based on States
    assign led[0] = init_calib_complete;
    assign led[1] = (pass_count != 0) && (error_count == 0);
    assign led[2] = (error_count != 0);
    assign led[3] = heartbeat[25];

    ButtonDebounce debounce (
        .clk(ui_clk), .rst(user_rst), .button(btnc), .pressed(btn_pressed)
    );

    MigPatternTester tester (
        .clk(ui_clk), .rst(tester_rst), .mem_idle(adapter_idle),
        .pass_count(pass_count), .error_count(error_count),
        .m_req_valid(test_req_valid), .m_req_we(test_req_we), .m_req_addr(test_req_addr),
        .m_req_wdata(test_req_wdata), .m_req_ready(req_ready[0]),
        .m_rsp_valid(rsp_valid[0]), .m_rsp_rdata(rsp_rdata)
    );

    MemArbiter arbiter (
        .clk(ui_clk), .rst(user_rst),
        .req_valid({3'b000, test_req_valid}), .req_we({3'b000, test_req_we}),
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
        .clk(ui_clk), .rst(user_rst), .value({pass_count, error_count}),
        .seg(seg), .dp(dp), .an(an)
    );

endmodule
