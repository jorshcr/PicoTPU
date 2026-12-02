`timescale 1ns/1ps
// Loads the rows of one convolution window into three rotating Line_Buffer slots.
// Each 128-bit DDR beat takes two engine clocks. Row padding is discarded.
module Window_Row_Loader (
    input logic clk, rst,

    // Layer_Controller and layer configuration
    input logic invalidate, load_input, kernel_3x3,
    input logic [8:0] width, height, requested_y, tile_y,
    output logic [8:0] input_row,
    output logic window_done,

    // Layer_Memory_Interface batch request and row stream
    output logic batch_request,
    input logic batch_done, row_valid, row_last,
    input logic [127:0] row_data,
    output logic row_ready,

    // Line_Buffer write port
    output logic wr_en,
    output logic [1:0] wr_slot,
    output logic [1:0] row_slot [0:2], // Slot map to Spatial_Window_Generator
    output logic [10:0] wr_word,
    output logic [63:0] wr_data
);
    typedef enum logic [2:0] {IDLE, CHECK_ROW, READ_ROW, RELEASE_BATCH, DONE} state_t;
    state_t state;
    logic [8:0] last_row, tag [0:2];
    logic [2:0] valid;
    logic upper;
    logic [6:0] offset;
    logic [10:0] channel_base;
    (* ASYNC_REG="TRUE" *) logic done_meta, done_sync;
    wire [6:0] words_per_row = ({1'b0,width} + 10'd7) >> 3;

    function automatic logic [1:0] slot(input logic [8:0] y);
        return y % 3;
    endfunction

    // Output function logic based on state and tile coordinates
    assign row_slot[0] = kernel_3x3 && tile_y != 0 ? slot(tile_y-1'b1) : slot(tile_y);
    assign row_slot[1] = slot(tile_y);
    assign row_slot[2] = slot(tile_y+1'b1);
    assign batch_request = state == READ_ROW;
    assign window_done = state == DONE;
    assign wr_en = batch_request && row_valid && offset < words_per_row;
    assign wr_word = channel_base + offset;
    assign wr_slot = slot(input_row);
    assign wr_data = upper ? row_data[127:64] : row_data[63:0];
    assign row_ready = batch_request && upper;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            valid <= 0;
            done_meta <= 0;
            done_sync <= 0;
        end else begin
            done_meta <= batch_done;
            done_sync <= done_meta;
            if (invalidate) valid <= 0;
            case (state)
                // Wait for tile_y before reusing a live slot.
                IDLE: if (load_input && requested_y == tile_y) begin
                    // data path
                    input_row <= kernel_3x3 && tile_y != 0 ? tile_y-1'b1 : tile_y;
                    last_row <= kernel_3x3 && tile_y+10'd1 < height ? tile_y+1'b1 : tile_y;
                    // state transitions
                    state <= CHECK_ROW;
                end
                CHECK_ROW: if (valid[wr_slot] && tag[wr_slot] == input_row) begin
                    // state transitions
                    if (input_row == last_row) state <= DONE;
                    else input_row <= input_row + 1'b1;
                end else begin
                    // data path
                    offset <= 0;
                    channel_base <= 0;
                    upper <= 0;
                    // state transitions
                    state <= READ_ROW;
                end
                READ_ROW: begin
                    // data path
                    if (row_valid) begin
                        upper <= !upper;
                        offset <= offset + 1'b1;
                        if (upper && row_last) begin
                            channel_base <= channel_base + words_per_row;
                            offset <= 0;
                        end
                    end
                    if (done_sync) begin
                        tag[wr_slot] <= input_row;
                        valid[wr_slot] <= 1;
                        // state transitions
                        state <= RELEASE_BATCH;
                    end
                end
                RELEASE_BATCH: if (!done_sync) begin
                    // state transitions
                    if (input_row == last_row) state <= DONE;
                    else begin
                        // data path
                        input_row <= input_row + 1'b1;
                        // state transitions
                        state <= CHECK_ROW;
                    end
                end
                DONE: begin
                    // state transitions
                    if (!load_input) state <= IDLE;
                end
            endcase
        end
    end
endmodule
