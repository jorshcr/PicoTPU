`timescale 1ns / 1ps

// Ov7670Capture: captures one 640 x 480 RGB565 frame from the OV7670 into DDR.
// ui_clk side (this module): on capture_start, flips a request toggle that crosses into PCLK;
// Ov7670FrameGrab then waits for the next VSYNC and pushes the frame into an AsyncFifo, and
// this side writes each FIFO word to frame_base + n (8-byte word n = pixels 4n..4n+3, pixel 4n+i
// in bits [16i+15:16i], raster order; the export_ddr.py FRAME region). Write-only memory port.
// Clock crossings: request toggle into PCLK and done toggle back, each through 2 flops; the
// overflow and short-frame flags are stable before done flips, so 2 flops suffice for them.
// PCLK must be running while rst is high so the PCLK side resets (rst is synchronized into it).
// Outputs: busy; frame_done holds from the end of a capture until the next capture_start,
// with capture_error = FIFO overflow or a short frame, and words_written (76800 for a full frame).
// Timing: up to one frame time waiting for VSYNC, then one frame time (33 ms at 30 fps); the
// last word is written a few ui_clk cycles after the frame's last pixel.

module Ov7670Capture #(
    parameter int WIDTH = 640,
    parameter int HEIGHT = 480,
    parameter int FRAME_SIZE = 0 // 0: full frame; N: upper-left N x N crop
) (
    input  logic clk, rst,

    // Control
    input  logic capture_start,
    input  logic [23:0] frame_base,
    output logic busy,
    output logic frame_done,
    output logic capture_error,
    output logic [16:0] words_written,

    // Camera bus (pclk domain)
    input  logic pclk,
    input  logic cam_vsync,
    input  logic cam_href,
    input  logic [7:0] cam_data,

    //-------------------------------------------//

    // Memory port, writes only (MemArbiter port 3)
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready
);
    typedef enum logic [1:0] {IDLE, WRITE_FRAME, DONE} state_t;
    state_t state;

    logic request_toggle;
    logic [23:0] wr_addr;
    logic grab_finished;

    // PCLK domain reset and request synchronizers
    (* ASYNC_REG = "TRUE" *) logic pclk_rst_meta, pclk_rst;
    (* ASYNC_REG = "TRUE" *) logic request_meta, request_sync;
    logic request_seen, grab_done_toggle, grab_overflow, grab_short;

    // ui_clk domain synchronizers for the PCLK side's results
    (* ASYNC_REG = "TRUE" *) logic done_meta, done_sync;
    (* ASYNC_REG = "TRUE" *) logic [1:0] flags_meta, flags_sync;
    logic done_prev;

    logic fifo_push, fifo_full, fifo_empty;
    logic [63:0] fifo_wr_data;

    wire done_edge = done_sync != done_prev;

    // Output Function Logic Based on States
    assign busy = (state == WRITE_FRAME);
    assign frame_done = (state == DONE);
    assign capture_error = (state == DONE) && (flags_sync != 2'b00);
    assign m_req_valid = (state == WRITE_FRAME) && !fifo_empty;
    assign m_req_we = 1'b1;
    assign m_req_addr = wr_addr;

    always_ff @(posedge pclk) begin
        pclk_rst_meta <= rst;
        pclk_rst <= pclk_rst_meta;
        if (pclk_rst) begin
            request_meta <= 0;
            request_sync <= 0;
            request_seen <= 0;
        end else begin
            request_meta <= request_toggle;
            request_sync <= request_meta;
            request_seen <= request_sync;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            done_meta <= 0;
            done_sync <= 0;
            done_prev <= 0;
            flags_meta <= 0;
            flags_sync <= 0;
        end else begin
            done_meta <= grab_done_toggle;
            done_sync <= done_meta;
            done_prev <= done_sync;
            flags_meta <= {grab_overflow, grab_short};
            flags_sync <= flags_meta;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            request_toggle <= 0;
            wr_addr <= 0;
            words_written <= 0;
            grab_finished <= 0;
        end else begin
            case (state)
                IDLE, DONE: begin
                    // data path
                    if (capture_start) begin
                        request_toggle <= !request_toggle;
                        wr_addr <= frame_base;
                        words_written <= 0;
                        grab_finished <= 0;
                    end

                    // state transitions
                    if (capture_start) state <= WRITE_FRAME;
                end
                WRITE_FRAME: begin
                    // data path, one FIFO word per accepted write
                    if (m_req_valid && m_req_ready) begin
                        wr_addr <= wr_addr + 1'b1;
                        words_written <= words_written + 1'b1;
                    end
                    if (done_edge) grab_finished <= 1;

                    // state transitions, the PCLK side is done and every word is written
                    if (grab_finished && fifo_empty) state <= DONE;
                end
                default: state <= IDLE;
            endcase
        end
    end

    Ov7670FrameGrab #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .FRAME_SIZE(FRAME_SIZE)) grab (
        .pclk(pclk), .rst(pclk_rst), .arm(request_sync != request_seen),
        .done_toggle(grab_done_toggle), .overflow(grab_overflow), .short_frame(grab_short),
        .cam_vsync(cam_vsync), .cam_href(cam_href), .cam_data(cam_data),
        .fifo_push(fifo_push), .fifo_data(fifo_wr_data), .fifo_full(fifo_full)
    );

    AsyncFifo #(.WIDTH(64), .ADDR_BITS(5)) fifo (
        .wr_clk(pclk), .wr_rst(pclk_rst), .wr_en(fifo_push), .wr_data(fifo_wr_data),
        .full(fifo_full),
        .rd_clk(clk), .rd_rst(rst), .rd_en(m_req_valid && m_req_ready), .rd_data(m_req_wdata),
        .empty(fifo_empty)
    );

endmodule
