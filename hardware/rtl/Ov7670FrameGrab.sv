`timescale 1ns / 1ps

// Ov7670FrameGrab: PCLK-domain half of Ov7670Capture. Captures one RGB565 frame from the OV7670
// 8-bit parallel bus and packs it into 8-byte words for AsyncFifo.
// Bus (datasheet, COM10 = 0): VSYNC high during vertical sync, then each line's bytes are valid
// on the PCLK rising edges while HREF is high. A pixel is two bytes: first {R[4:0], G[5:3]},
// second {G[2:0], B[4:0]}; the pixel value is {first, second}. Inputs are registered once.
// Inputs: arm (one PCLK pulse per capture request), cam_vsync, cam_href, cam_data, fifo_full.
// Outputs: fifo_push/fifo_data, word k = pixels 4k..4k+3 of the frame in raster order, pixel
// 4k+i in bits [16i+15:16i]; done_toggle flips when a capture ends; overflow (a push hit a full
// FIFO) and short_frame (VSYNC came before WIDTH*HEIGHT pixels) hold until the next arm.
// Timing: waits for the next VSYNC rising edge after arm, then one frame (WIDTH*HEIGHT pixels,
// one FIFO word per 8 PCLKs of HREF); done_toggle flips 4 PCLKs after the last push.

module Ov7670FrameGrab #(
    parameter int WIDTH = 640,
    parameter int HEIGHT = 480
) (
    input  logic pclk, rst,

    // Capture request from the ui_clk side (synchronized)
    input  logic arm,
    output logic done_toggle,
    output logic overflow,
    output logic short_frame,

    // Camera bus
    input  logic cam_vsync,
    input  logic cam_href,
    input  logic [7:0] cam_data,

    //-------------------------------------------//

    // AsyncFifo write side
    output logic fifo_push,
    output logic [63:0] fifo_data,
    input  logic fifo_full
);
    localparam logic [18:0] FRAME_PIXELS = 19'(WIDTH * HEIGHT);

    typedef enum logic [2:0] {IDLE, WAIT_VSYNC, CAPTURE, FLUSH, DONE} state_t;
    state_t state;

    // Input registers, one PCLK after the pins
    logic vsync_q, href_q, vsync_prev;
    logic [7:0] data_q;

    logic second_byte;              // next byte of the line completes a pixel
    logic [7:0] first_byte;
    logic [1:0] pixel_in_word;
    logic [47:0] word_low;          // pixels 0 to 2 of the word being assembled
    logic [18:0] pixels_left;
    logic [1:0] flush_count;

    wire vsync_rise = vsync_q && !vsync_prev;
    wire [15:0] pixel = {first_byte, data_q};
    wire pixel_now = href_q && second_byte;

    // Output Function Logic Based on States
    assign fifo_push = (state == CAPTURE) && pixel_now && pixel_in_word == 2'd3;
    assign fifo_data = {pixel, word_low};

    always_ff @(posedge pclk) begin
        vsync_q <= cam_vsync;
        href_q <= cam_href;
        data_q <= cam_data;
        vsync_prev <= vsync_q;
    end

    always_ff @(posedge pclk) begin
        if (rst) begin
            state <= IDLE;
            done_toggle <= 0;
            overflow <= 0;
            short_frame <= 0;
            second_byte <= 0;
            first_byte <= 0;
            pixel_in_word <= 0;
            word_low <= 0;
            pixels_left <= 0;
            flush_count <= 0;
        end else begin
            case (state)
                IDLE, DONE: begin
                    // data path
                    if (arm) begin
                        overflow <= 0;
                        short_frame <= 0;
                    end

                    // state transitions
                    if (arm) state <= WAIT_VSYNC;
                end
                WAIT_VSYNC: begin
                    // data path, the frame after this VSYNC starts at pixel 0
                    pixels_left <= FRAME_PIXELS;
                    pixel_in_word <= 0;
                    second_byte <= 0;

                    // state transitions
                    if (vsync_rise) state <= CAPTURE;
                end
                CAPTURE: begin
                    // data path, byte pairing restarts on every line
                    if (!href_q) second_byte <= 0;
                    else second_byte <= !second_byte;
                    if (href_q && !second_byte) first_byte <= data_q;
                    if (pixel_now) begin
                        pixel_in_word <= pixel_in_word + 1'b1;
                        pixels_left <= pixels_left - 1'b1;
                    end
                    // pixel 3 goes straight into fifo_data
                    if (pixel_now && pixel_in_word == 2'd0) word_low[15:0] <= pixel;
                    if (pixel_now && pixel_in_word == 2'd1) word_low[31:16] <= pixel;
                    if (pixel_now && pixel_in_word == 2'd2) word_low[47:32] <= pixel;
                    if (fifo_push && fifo_full) overflow <= 1;
                    if (vsync_rise) short_frame <= 1;
                    flush_count <= 0;

                    // state transitions, stop after the last pixel or at an early VSYNC
                    if ((pixel_now && pixels_left == 1) || vsync_rise) state <= FLUSH;
                end
                FLUSH: begin
                    // data path, the last push reaches the FIFO pointers before done crosses
                    flush_count <= flush_count + 1'b1;
                    if (flush_count == 2'd3) done_toggle <= !done_toggle;

                    // state transitions
                    if (flush_count == 2'd3) state <= DONE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
