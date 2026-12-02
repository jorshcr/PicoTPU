`timescale 1ns/1ps
// Same-padding, stride 1. tile_x is eight-position aligned. Request order:
// channel, kernel row, kernel column (column varies fastest). Weights must match.
// Loader sets rows_ready when all in-bounds rows are committed, and reserves
// their slots until last_read. Slots are listed in kernel-row order; for 1x1
// supply the center row in row_slot[0]. Padded rows may use any legal slot.
module SpatialWindowGen #(parameter int AW=11)(
    input logic clk, rst,
    input logic prepare, rows_ready, kernel_3x3,
    input logic [8:0] tile_x, tile_y, width, height,
    input logic [10:0] channels,
    input logic [3:0] active_lanes,
    input logic [1:0] row_slot [0:2],
    output logic prepare_ready, tile_ready, last_read,
    // From TileController: PRIME reads address zero; FEED reads 1 through K-1.
    input logic buffer_rd_en,
    input logic [13:0] buffer_addr,
    output logic [63:0] input_word,
    output logic line_rd_en,
    output logic [1:0] line_slot,
    output logic [AW-1:0] line_word [0:7],
    input logic [63:0] line_data
);
    typedef enum logic [1:0] {IDLE, WAIT_ROWS, READY, STREAM} state_t;
    state_t state;
    logic wide_kernel, top_edge, bottom_edge;
    logic [1:0] slots [0:2], ky, kx;
    logic [AW-1:0] center_word;
    logic [6:0] row_words;
    logic [10:0] channel, depth;
    logic [8:0] x, image_width;
    logic [3:0] lanes;
    logic shift_left, shift_right, padded_row;
    logic [2:0] rotation;
    logic [7:0] valid_lane;
    assign prepare_ready = state == IDLE && !rst;
    assign tile_ready = state == READY && !rst;
    assign line_rd_en = !rst && buffer_rd_en &&
                        (state == STREAM || (state == READY && buffer_addr == 0));
    assign shift_left = wide_kernel && kx == 0;
    assign shift_right = wide_kernel && kx == 2;
    assign padded_row = wide_kernel && ((top_edge && ky==0) || (bottom_edge && ky==2));
    assign line_slot = slots[ky];
    wire final_tap = !wide_kernel || (kx==2 && ky==2);
    assign last_read = line_rd_en && final_tap && channel == depth-1'b1;

    for (genvar b=0; b<8; b++) begin : lane
        // Only the wrapping byte is read from the previous/next word.
        always_comb begin
            line_word[b] = center_word;
            if (b==7 && shift_left && x!=0) line_word[b] = center_word-1'b1;
            if (b==0 && shift_right && x+10'd8<image_width) line_word[b] = center_word+1'b1;
        end
        wire [9:0] pixel_plus_one = {1'b0,x} + b + 1 + shift_right - shift_left;
        always_ff @(posedge clk) if (line_rd_en)
            valid_lane[b] <= b<lanes && !padded_row && pixel_plus_one!=0 && pixel_plus_one<=image_width;
        wire [2:0] source_lane = b + rotation;
        assign input_word[8*b +: 8] = valid_lane[b] ? line_data[8*source_lane +: 8] : 0;
    end
    always_ff @(posedge clk) begin
        if (rst) state <= IDLE;
        else case (state)
            IDLE: if (prepare) begin
                wide_kernel <= kernel_3x3;
                x <= tile_x; image_width <= width; lanes <= active_lanes;
                top_edge <= tile_y==0; bottom_edge <= tile_y+10'd1==height;
                depth <= channels; channel <= 0; ky <= 0; kx <= 0;
                center_word <= tile_x >> 3;
                row_words <= ({1'b0,width}+10'd7) >> 3;
                for (int r=0;r<3;r++) slots[r] <= row_slot[r];
                state <= WAIT_ROWS;
            end
            WAIT_ROWS: if (rows_ready) state <= READY;
            READY, STREAM: if (line_rd_en) begin
                rotation <= shift_left ? 3'd7 : shift_right ? 3'd1 : 3'd0;
                state <= last_read ? IDLE : STREAM;
                if (final_tap) begin
                    kx <= 0; ky <= 0; channel <= channel+1'b1;
                    center_word <= center_word + row_words;
                end else if (kx==2) begin
                    kx <= 0; ky <= ky+1'b1;
                end else kx <= kx+1'b1;
            end
        endcase
    end
endmodule
