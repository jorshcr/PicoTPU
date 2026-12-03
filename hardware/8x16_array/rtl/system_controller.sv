`timescale 1ns/1ps
// Sequences model upload, two-button frame capture/inference, and PC readback.
// Runs on MIG ui_clk. Each transfer finishes before the next owner uses DDR.
module system_controller #(
    parameter int BUTTON_CYCLES = 810000
)(
    input logic ui_clk, ui_rst, init_calib_complete,

    // Board button and PC/camera status
    input logic button,
    output logic model_ready, frame_armed, capture_active, infer_armed, export_active,

    // Host model stream or camera/frame-prep stream, on ui_clk.
    // Supply aligned byte addresses. last marks the final beat of the operation.
    input logic upload_valid, upload_last,
    input logic [26:0] upload_byte_addr,
    input logic [127:0] upload_data,
    input logic [15:0] upload_mask,
    output logic upload_ready,

    // PC readback: request saved-frame and prediction beats, then consume data.
    input logic read_valid, read_last, result_ready,
    input logic [26:0] read_byte_addr,
    output logic read_ready, result_valid,
    output logic [127:0] result_data,

    // inference_top engine-clock handshake (toggles held across domains)
    output logic run_toggle,
    input logic finished_toggle, failed,

    // Board-side completion after the external DDR adapter drains.
    input logic model_commit, frame_commit, frame_abort, export_commit,
    output logic [3:0] state_code,

    // Native MIG port
    input logic app_rdy, app_wdf_rdy, app_rd_data_valid,
    input logic [127:0] app_rd_data,
    output logic app_en, app_wdf_wren, app_wdf_end,
    output logic [2:0] app_cmd,
    output logic [26:0] app_addr,
    output logic [127:0] app_wdf_data,
    output logic [15:0] app_wdf_mask,
    output logic inference_owner
);
    typedef enum logic [3:0] {
        CALIBRATE, LOAD_MODEL, WAIT_CAPTURE, LOAD_FRAME, WRITE_DATA, WRITE_CMD,
        WAIT_INFER, RUN, READ_CMD, READ_RESPONSE, SEND_RESULT
    } state_t;
    state_t state;
    logic last_beat, model_loaded;
    logic [26:0] write_addr;
    (* ASYNC_REG="TRUE" *) logic [1:0] button_sync, finish_sync, fail_sync;
    localparam int COUNT_WIDTH = BUTTON_CYCLES > 1 ? $clog2(BUTTON_CYCLES) : 1;
    logic [COUNT_WIDTH-1:0] button_count;
    logic button_level;
    wire button_changed = button_sync[1] != button_level;
    wire stable_change = button_changed && button_count == BUTTON_CYCLES-1;
    wire press = stable_change && button_sync[1];

    // State-driven outputs
    assign state_code = state;
    assign model_ready = model_loaded;
    assign frame_armed = state == WAIT_CAPTURE;
    assign infer_armed = state == WAIT_INFER;
    assign capture_active = model_loaded && (state == LOAD_FRAME ||
                             state == WRITE_DATA || state == WRITE_CMD);
    assign export_active = state == READ_CMD || state == READ_RESPONSE || state == SEND_RESULT;
    assign inference_owner = state == RUN;
    assign upload_ready = state == LOAD_MODEL || state == LOAD_FRAME;
    assign read_ready = state == READ_CMD && app_rdy;
    assign result_valid = state == SEND_RESULT;
    assign app_en = state == WRITE_CMD || (state == READ_CMD && read_valid);
    assign app_cmd = state == READ_CMD ? 3'b001 : 3'b000;
    assign app_wdf_wren = state == WRITE_DATA;
    assign app_wdf_end = app_wdf_wren;

    assign app_addr = state == READ_CMD ? {1'b0,read_byte_addr[26:1]} : write_addr;

    always_ff @(posedge ui_clk) begin
        if (ui_rst) begin
            button_sync <= 0;
            finish_sync <= 0;
            fail_sync <= 0;
            button_level <= 0;
            button_count <= 0;
        end else begin
            button_sync <= {button_sync[0],button};
            finish_sync <= {finish_sync[0],finished_toggle};
            fail_sync <= {fail_sync[0],failed};
            if (!button_changed || stable_change) button_count <= 0;
            else button_count <= button_count + 1'b1;
            if (stable_change) button_level <= button_sync[1];
        end
    end

    always_ff @(posedge ui_clk) begin
        if (ui_rst) begin
            state <= CALIBRATE;
            model_loaded <= 0;
            run_toggle <= 0;
        end else case (state)
            CALIBRATE: begin
                // state transitions
                if (init_calib_complete) state <= LOAD_MODEL;
            end
            LOAD_MODEL, LOAD_FRAME: if (state == LOAD_MODEL && model_commit) begin
                // data path
                model_loaded <= 1;
                // state transitions
                state <= WAIT_CAPTURE;
            end else if (state == LOAD_FRAME && (frame_commit || frame_abort)) begin
                // state transitions
                state <= frame_abort ? WAIT_CAPTURE : WAIT_INFER;
            end else if (upload_valid) begin
                // data path
                write_addr <= {1'b0,upload_byte_addr[26:1]};
                app_wdf_data <= upload_data;
                app_wdf_mask <= upload_mask;
                last_beat <= upload_last;
                // state transitions
                state <= WRITE_DATA;
            end
            WRITE_DATA: begin
                // state transitions
                if (app_wdf_rdy) state <= WRITE_CMD;
            end
            WRITE_CMD: if (app_rdy) begin
                // data path
                if (last_beat) model_loaded <= 1;
                // state transitions
                if (model_loaded) state <= last_beat ? WAIT_INFER : LOAD_FRAME;
                else state <= last_beat ? WAIT_CAPTURE : LOAD_MODEL;
            end
            WAIT_CAPTURE: begin
                // state transitions
                if (press) state <= LOAD_FRAME;
            end
            WAIT_INFER: if (press) begin
                // data path
                run_toggle <= !run_toggle;
                // state transitions
                state <= RUN;
            end
            RUN: begin
                // state transitions
                if (finish_sync[1] == run_toggle)
                    state <= fail_sync[1] ? WAIT_CAPTURE : READ_CMD;
            end
            READ_CMD: if (export_commit) state <= WAIT_CAPTURE;
            else if (read_valid && app_rdy) begin
                // data path
                last_beat <= read_last;
                // state transitions
                state <= READ_RESPONSE;
            end
            READ_RESPONSE: if (app_rd_data_valid) begin
                // data path
                result_data <= app_rd_data;
                // state transitions
                state <= SEND_RESULT;
            end
            SEND_RESULT: begin
                // state transitions
                if (result_ready) state <= last_beat ? WAIT_CAPTURE : READ_CMD;
            end
        endcase
    end
endmodule
