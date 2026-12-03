`timescale 1ns/1ps
// Owns the DDR2 application port from model upload through result readback.
// Assert both resets together. Host/capture streams use ui_clk; inference uses clk.
module SystemCore #(
    parameter int FRAME_SIZE = 416,
    parameter string TABLE_FILE = FRAME_SIZE == 416 ? "planar_network_416.mem" :
                                  FRAME_SIZE == 256 ? "planar_network_256.mem" : "",
    parameter int NUM_STEPS = 15,
    parameter int BUTTON_CYCLES = 810000
)(
    // Clocks and board controls
    input logic clk, rst, ui_clk, ui_rst, init_calib_complete, button,
    output logic model_ready, frame_armed, capture_active, infer_armed, export_active,

    // Host model request: size remains stable throughout model upload.
    output logic model_request,
    output logic [8:0] model_frame_size,

    // Camera capture and raw RGB565 word stream to the frame store (ui_clk).
    input logic pclk, cam_vsync, cam_href,
    input logic [7:0] cam_data,
    output logic frame_word_valid, camera_done, camera_error,
    output logic [23:0] frame_word_addr,
    output logic [63:0] frame_word_data,
    input logic frame_word_ready,

    input logic model_commit, frame_commit, frame_abort, export_commit,
    output logic [3:0] state_code,

    // Model and prepared-frame upload (ui_clk)
    input logic upload_valid, upload_last,
    input logic [26:0] upload_byte_addr,
    input logic [127:0] upload_data,
    input logic [15:0] upload_mask,
    output logic upload_ready,

    // Saved frame and raw prediction readback (ui_clk)
    input logic read_valid, read_last, result_ready,
    input logic [26:0] read_byte_addr,
    output logic read_ready, result_valid,
    output logic [127:0] result_data,

    // Network diagnostics (clk)
    output logic net_done, net_error, step_done,
    output logic [4:0] error_step, step_index,

    // Native MIG interface (ui_clk)
    input logic app_rdy, app_wdf_rdy, app_rd_data_valid,
    input logic [127:0] app_rd_data,
    output logic app_en, app_wdf_wren, app_wdf_end,
    output logic [2:0] app_cmd,
    output logic [26:0] app_addr,
    output logic [127:0] app_wdf_data,
    output logic [15:0] app_wdf_mask
);
    logic inference_owner, run_toggle, finished_toggle, run_seen, active;
    (* ASYNC_REG="TRUE" *) logic [1:0] run_sync;
    wire net_start = run_sync[1] != run_seen;
    typedef struct packed {
        logic en;
        logic [2:0] cmd;
        logic [26:0] addr;
        logic wren, last;
        logic [127:0] data;
        logic [15:0] mask;
    } mig_request_t;
    mig_request_t host, network;

    logic capture_active_q;
    if (FRAME_SIZE < 1 || FRAME_SIZE > 480 || TABLE_FILE == "")
        initial $fatal(1, "Select a camera crop and matching network table");

    assign model_frame_size = FRAME_SIZE;
    assign model_request = !ui_rst && init_calib_complete && !model_ready;

    always_ff @(posedge ui_clk) begin
        if (ui_rst) capture_active_q <= 0;
        else capture_active_q <= capture_active;
    end

    Ov7670Capture #(.FRAME_SIZE(FRAME_SIZE)) camera (
        .clk(ui_clk), .rst(ui_rst), .capture_start(capture_active && !capture_active_q),
        .frame_base(24'd0), .busy(), .frame_done(camera_done), .capture_error(camera_error),
        .words_written(), .m_req_valid(frame_word_valid), .m_req_we(),
        .m_req_addr(frame_word_addr), .m_req_wdata(frame_word_data),
        .m_req_ready(frame_word_ready), .*
    );

    assign {app_en,app_cmd,app_addr,app_wdf_wren,app_wdf_end,app_wdf_data,app_wdf_mask}
        = inference_owner ? network : host;

    // A fresh start clears the network's previous sticky done indication.
    always_ff @(posedge clk) begin
        if (rst) begin
            run_sync <= 0;
            run_seen <= 0;
            finished_toggle <= 0;
            active <= 0;
        end else begin
            run_sync <= {run_sync[0],run_toggle};
            if (net_start) begin
                run_seen <= run_sync[1];
                active <= 1;
            end else if (active && net_done) begin
                finished_toggle <= run_seen;
                active <= 0;
            end
        end
    end

    system_controller #(.BUTTON_CYCLES(BUTTON_CYCLES)) controller (
        .failed(net_error), .app_en(host.en), .app_cmd(host.cmd), .app_addr(host.addr),
        .app_wdf_wren(host.wren), .app_wdf_end(host.last), .app_wdf_data(host.data),
        .app_wdf_mask(host.mask), .*
    );
    inference_top #(.TABLE_FILE(TABLE_FILE), .NUM_STEPS(NUM_STEPS)) inference (
        .app_rdy(app_rdy && inference_owner), .app_wdf_rdy(app_wdf_rdy && inference_owner),
        .app_rd_data_valid(app_rd_data_valid && inference_owner),
        .app_en(network.en), .app_cmd(network.cmd), .app_addr(network.addr),
        .app_wdf_wren(network.wren), .app_wdf_end(network.last),
        .app_wdf_data(network.data), .app_wdf_mask(network.mask), .*
    );
endmodule
