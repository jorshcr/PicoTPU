`timescale 1ns / 1ps

// Spatial window generator: one 64-bit input word per Tile_Controller read.
// Same-padding, stride 1. tile_x is eight-position aligned. Request order:
// channel, kernel row, kernel column (column varies fastest). Weights must match.
// Loader sets rows_ready when all in-bounds rows are committed, and reserves
// their slots until last_read. Slots are listed in kernel-row order; for 1x1
// supply the center row in row_slot[0]. Padded rows may use any legal slot.
module Spatial_Window_Generator #(parameter int AW=11)(
    input logic clk, rst,

    // Tile configuration and row-loader handshake
    input logic prepare, rows_ready, kernel_3x3,
    input logic [8:0] tile_x, tile_y, width, height,
    input logic [10:0] channels,
    input logic [3:0] active_lanes,
    input logic [1:0] row_slot [0:2],
    output logic prepare_ready, tile_ready, last_read,

    //-------------------------------------------//

    // From Tile_Controller: PRIME reads address zero; FEED reads 1 through K-1.
    input logic buffer_rd_en,
    input logic [13:0] buffer_addr,
    output logic [63:0] input_word,

    // Line_Buffer read port: one word address per byte bank
    output logic line_rd_en,
    output logic [1:0] line_slot,
    output logic [AW-1:0] line_word [0:7],
    input logic [63:0] line_data
);
    typedef enum logic [1:0] {IDLE, WAIT_ROWS, READY, STREAM} state_t;
    state_t state;

    // Tile configuration and window counters
    logic use_3x3, top_edge, bottom_edge;
    logic [1:0] slots [0:2], kernel_row, kernel_col;
    logic [AW-1:0] center_word;
    logic [6:0] words_per_channel_row;
    logic [10:0] channel, depth;
    logic [8:0] tile_origin_x, image_width;
    logic [3:0] lane_count;

    // Current tap and registered lane selection
    logic shift_left, shift_right, padded_row;
    logic read_left, read_right;
    logic [7:0] valid_lane;
    wire final_tap = !use_3x3 || (kernel_col == 2 && kernel_row == 2);

    // Output Function Logic Based on States
    assign prepare_ready = state == IDLE && !rst;
    assign tile_ready = state == READY && !rst;
    assign line_rd_en = !rst && buffer_rd_en &&
                        (state == STREAM || (state == READY && buffer_addr == 0));
    assign last_read = line_rd_en && final_tap && channel == depth - 1'b1;

    always_ff @(posedge clk) begin
        if (rst) state <= IDLE;
        else case (state)
            IDLE: if (prepare) begin
                // data path: latch the tile and start at channel zero, top-left tap
                use_3x3 <= kernel_3x3;
                tile_origin_x <= tile_x;
                image_width <= width;
                lane_count <= active_lanes;
                top_edge <= tile_y==0;
                bottom_edge <= tile_y+10'd1==height;
                depth <= channels;
                channel <= 0;
                kernel_row <= 0;
                kernel_col <= 0;
                center_word <= tile_x >> 3;
                words_per_channel_row <= ({1'b0,width}+10'd7) >> 3;
                for (int r=0;r<3;r++) slots[r] <= row_slot[r];

                // state transitions
                state <= WAIT_ROWS;
            end
            WAIT_ROWS: begin
                // state transitions: the loader has committed all required rows
                if (rows_ready) state <= READY;
            end
            READY, STREAM: if (line_rd_en) begin
                // data path: advance kernel column, then row, then channel
                if (final_tap) begin
                    kernel_col <= 0;
                    kernel_row <= 0;
                    channel <= channel+1'b1;
                    center_word <= center_word + words_per_channel_row;
                end else if (kernel_col==2) begin
                    kernel_col <= 0;
                    kernel_row <= kernel_row+1'b1;
                end else kernel_col <= kernel_col+1'b1;

                // state transitions: PRIME starts the stream; the final read releases the slots
                state <= last_read ? IDLE : STREAM;
            end
        endcase
    end

    //-------------------------------------------//

    // Line_Buffer address generation
    assign shift_left = use_3x3 && kernel_col == 0;
    assign shift_right = use_3x3 && kernel_col == 2;
    assign padded_row = use_3x3 && ((top_edge && kernel_row == 0) ||
                                    (bottom_edge && kernel_row == 2));
    assign line_slot = slots[kernel_row];

    // Most banks read the center word. Only the byte crossing a word
    // boundary needs the preceding word (bank 7) or following word (bank 0).
    always_comb begin
        for (int bank = 0; bank < 8; bank++)
            line_word[bank] = center_word;
        if (shift_left && tile_origin_x != 0)
            line_word[7] = center_word - 1'b1;
        if (shift_right && tile_origin_x + 10'd8 < image_width)
            line_word[0] = center_word + 1'b1;
    end

    // Delay the tap and padding mask to match the synchronous line-buffer read.
    always_ff @(posedge clk) begin
        if (line_rd_en) begin
            read_left  <= shift_left;
            read_right <= shift_right;
        end
    end

    for (genvar lane = 0; lane < 8; lane++) begin : output_lane
        localparam int LEFT_BANK  = (lane + 7) % 8;
        localparam int RIGHT_BANK = (lane + 1) % 8;
        wire signed [10:0] lane_x = tile_origin_x + lane;
        wire signed [10:0] pixel_x = shift_left  ? lane_x - 11'sd1 :
                                     shift_right ? lane_x + 11'sd1 : lane_x;

        always_ff @(posedge clk) begin
            if (line_rd_en)
                valid_lane[lane] <= lane < lane_count && !padded_row &&
                                    pixel_x >= 0 && pixel_x < $signed({1'b0, image_width});
        end

        always_comb begin
            if (!valid_lane[lane]) input_word[8*lane +: 8] = 0;
            else if (read_left)    input_word[8*lane +: 8] = line_data[8*LEFT_BANK +: 8];
            else if (read_right)   input_word[8*lane +: 8] = line_data[8*RIGHT_BANK +: 8];
            else                   input_word[8*lane +: 8] = line_data[8*lane +: 8];
        end
    end
endmodule
