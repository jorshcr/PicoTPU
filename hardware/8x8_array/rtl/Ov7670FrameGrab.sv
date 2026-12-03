`timescale 1ns / 1ps

// Ov7670FrameGrab: PCLK-domain half of Ov7670Capture. Captures one RGB565 frame from the OV7670
// 8-bit parallel bus and packs it into 8-byte words for AsyncFifo.
// Bus (datasheet, COM10 = 0): VSYNC high during vertical sync, then each line's bytes are valid
// on the PCLK rising edges while HREF is high. A pixel is two bytes: first {R[4:0], G[5:3]},
// second {G[2:0], B[4:0]}; the pixel value is {first, second}. Inputs are registered once.
// Inputs: arm (one PCLK pulse per capture request), cam_vsync, cam_href, cam_data, fifo_full.
// Outputs: fifo_push/fifo_data, word k = pixels 4k..4k+3 of the frame in raster order, pixel
// 4k+i in bits [16i+15:16i]; done_toggle flips when a capture ends; overflow (a push hit a full
// FIFO) and short_frame (VSYNC came before the selected pixels) hold until the next arm.
// Timing: waits for the next VSYNC rising edge after arm, then one frame (the selected pixels,
// one FIFO word per 8 PCLKs of HREF); done_toggle flips 4 PCLKs after the last push.

module Ov7670FrameGrab #(
    parameter int WIDTH = 640,
    parameter int HEIGHT = 480,
    parameter int FRAME_SIZE = 0 // 0: full frame; N: upper-left N x N crop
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
    localparam int CAPTURE_WIDTH = FRAME_SIZE == 0 ? WIDTH : FRAME_SIZE;
    localparam int CAPTURE_HEIGHT = FRAME_SIZE == 0 ? HEIGHT : FRAME_SIZE;
    localparam int FRAME_PIXELS = CAPTURE_WIDTH * CAPTURE_HEIGHT;
    localparam int X_BITS = $clog2(CAPTURE_WIDTH + 1);
    localparam int COUNT_BITS = $clog2(FRAME_PIXELS + 1);
    if (FRAME_SIZE < 0 || FRAME_SIZE > WIDTH || FRAME_SIZE > HEIGHT)
        initial $fatal(1, "FRAME_SIZE must fit the incoming raster");


    typedef enum logic [2:0] {IDLE, WAIT_VSYNC, CAPTURE, FLUSH, DONE} state_t;
    state_t state;

    // Input registers, one PCLK after the pins
    logic vsync_q, href_q, vsync_prev;
    logic [7:0] data_q;

    logic second_byte;              // next byte of the line completes a pixel
    logic [7:0] first_byte;
    logic [1:0] pixel_in_word;
    logic [47:0] word_low;          // pixels 0 to 2 of the word being assembled
    logic [COUNT_BITS-1:0] pixels_left;
    logic [X_BITS-1:0] line_pixels;
    logic [1:0] flush_count;

    wire vsync_rise = vsync_q && !vsync_prev;
    wire [15:0] pixel = {first_byte, data_q};
    wire pixel_now = href_q && second_byte;

    wire keep_pixel = pixel_now && (FRAME_SIZE == 0 || line_pixels < CAPTURE_WIDTH);
    wire last_pixel = pixels_left == 1;

    // Output Function Logic Based on States
    assign fifo_push = (state == CAPTURE) && keep_pixel && (pixel_in_word == 2'd3 || last_pixel);
    // A partial final word has zero-filled upper lanes.
    always_comb begin
        case (pixel_in_word)
            0: fifo_data = {48'd0, pixel};
            1: fifo_data = {32'd0, pixel, word_low[15:0]};
            2: fifo_data = {16'd0, pixel, word_low[31:0]};
            3: fifo_data = {pixel, word_low};
        endcase
    end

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
                    line_pixels <= 0;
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
                    if (!href_q) line_pixels <= 0;
                    else if (keep_pixel) line_pixels <= line_pixels + 1'b1;
                    if (keep_pixel) begin
                        pixel_in_word <= pixel_in_word + 1'b1;
                        pixels_left <= pixels_left - 1'b1;
                    end
                    // pixel 3 goes straight into fifo_data
                    if (keep_pixel && pixel_in_word == 2'd0) word_low[15:0] <= pixel;
                    if (keep_pixel && pixel_in_word == 2'd1) word_low[31:16] <= pixel;
                    if (keep_pixel && pixel_in_word == 2'd2) word_low[47:32] <= pixel;
                    if (fifo_push && fifo_full) overflow <= 1;
                    if (vsync_rise) short_frame <= 1;
                    flush_count <= 0;

                    // state transitions, stop after the last pixel or at an early VSYNC
                    if ((keep_pixel && last_pixel) || vsync_rise) state <= FLUSH;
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
