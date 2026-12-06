`timescale 1ns / 1ps

module Layer_Controller (
    input logic clk, rst,

    // Top Level Input/Outputs to other Control
    // Layer configs, input and output sizes
    input logic [8:0] x_in,
    input logic [8:0] y_in,
    input logic [10:0] d_in,

    input logic [8:0] x_out,
    input logic [8:0] y_out,
    input logic [10:0] d_out,

    // Start and handshake signals
    input logic layer_start,
    input logic tile_done,
    input logic layer_ack,
    output logic tile_start,
    output logic tile_out_ack,
    output logic layer_done,
    output logic load_weight, load_input, write_tile,
    input logic weight_load_done, input_load_done, tile_write_done,

    // A allocates aligned, safe input/output subranges in the feature-map reservation.
    input logic first_layer,
    input logic [26:0] input_map_base, output_map_base,

    // Row-loader query: a plane and image row select one aligned DDR read.
    input logic [10:0] input_channel,
    input logic [8:0] input_row,
    output logic [26:0] input_row_byte,
    output logic [27:0] input_row_bytes,

    // MIG_Write_Engine descriptor for the current unpooled convolution tile.
    output logic [26:0] first_byte, channel_stride,
    output logic [3:0] positions,
    output logic [4:0] filters,

    // Engine-clock interface to Spatial_Window_Generator (prepare held until ready).
    output logic [8:0] tile_x, tile_y,
    output logic window_prepare, tile_rows_ready,
    input logic window_ready,

    // Layer_Memory_Interface row-loader descriptor, held through input_load_done.
    // Make the window centered on requested_y resident. Preserve tile_y's
    // window through writeback. Loader handles kernel radius, padding and slots.
    output logic [8:0] requested_y

    //-------------------------------------------//

    // Layer-Level Control Signals

);
    typedef enum logic [2:0] {
        IDLE, WAIT_TILE_ROWS, START_TILE, WAIT_TILE_DONE,
        WRITE_TILE, LOAD_WEIGHT, DONE
    } state_t;
    state_t state;
    logic [8:0] layer_width, layer_height;
    logic [10:0] filters_left;
    logic [3:0] rows;
    logic [4:0] cols;
    wire last_x = tile_x + 10'd13 >= layer_width;
    wire last_y = tile_y + 10'd1 >= layer_height;

    localparam logic [26:0] IMAGE_BASE = 27'h1000000;

    // One INT8 per x position. Widen before rounding (511 rounds to 512).
    function automatic logic [9:0] padded_width(input logic [8:0] width);
        return ({1'b0, width} + 10'd15) & 10'h3f0;
    endfunction

    logic [26:0] input_base, input_plane_bytes;
    logic [9:0] input_stride, output_stride;
    logic [26:0] group_base, output_row_base;

    // CHECK_ROW supplies the offset before READ_ROW captures its descriptor.
    logic [18:0] row_offset;
    always_ff @(posedge clk) row_offset <= input_row * input_stride;

    assign input_row_byte = input_base + input_channel * input_plane_bytes
                                       + row_offset;
    assign input_row_bytes = {18'd0, input_stride};
    assign rows = layer_width - tile_x >= 13 ? 4'd13 : layer_width - tile_x;
    assign positions = rows;
    assign filters = cols;

    // Completion levels return from the ui_clk domain.
    (* ASYNC_REG = "TRUE" *) logic [2:0] done_meta, done_sync;
    always_ff @(posedge clk) begin
        if (rst) begin
            done_meta <= 0;
            done_sync <= 0;
        end else begin
            done_meta <= {weight_load_done, input_load_done, tile_write_done};
            done_sync <= done_meta;
        end
    end

    // Output Function Logic Based on States
    assign tile_start = !rst && (state == START_TILE);
    assign tile_out_ack = !rst && (state == WRITE_TILE) && done_sync[0];
    assign layer_done = !rst && (state == DONE);

    // Row requests progress independently of tile computation and writeback.
    // Request the current window on a cold start, then look ahead one row.
    logic resident_valid;
    logic [8:0] resident_y;
    assign tile_rows_ready = resident_valid && resident_y >= tile_y;
    wire look_ahead = (state == START_TILE || state == WAIT_TILE_DONE) && !last_y;
    wire [8:0] target_y = look_ahead ? tile_y + 1'b1 : tile_y;
    wire request_needed = !resident_valid || resident_y < target_y;

    assign window_prepare = !rst && state == WAIT_TILE_ROWS && tile_rows_ready;

    always_ff @(posedge clk) begin
        if (rst) begin
            load_input <= 0;
            resident_valid <= 0;
            resident_y <= 0;
            requested_y <= 0;
        end else if (load_input && done_sync[1]) begin
            load_input <= 0;
            resident_valid <= 1;
            resident_y <= requested_y;
        end else if (state == LOAD_WEIGHT) begin
            // Each new filter group scans the feature map again from row zero.
            resident_valid <= 0;
        end else if (!load_input && !done_sync[1] && request_needed &&
                     (state == WAIT_TILE_ROWS || look_ahead)) begin
            requested_y <= target_y;
            load_input <= 1;
        end
    end

    task automatic start_new_layer();
        input_base <= first_layer ? IMAGE_BASE : input_map_base;
        input_stride <= padded_width(x_in);
        input_plane_bytes <= y_in * padded_width(x_in);
        output_stride <= padded_width(x_out);
        channel_stride <= y_out * padded_width(x_out);
        group_base <= output_map_base;
        output_row_base <= output_map_base;
        first_byte <= output_map_base;
        layer_width <= x_out;
        layer_height <= y_out;
        load_weight <= 1;
        cols <= d_out > 24 ? 5'd24 : d_out[4:0];
        filters_left <= d_out > 24 ? d_out - 11'd24 : 0;
        tile_x <= 0;
        tile_y <= 0;
    endtask

    always_ff @(posedge clk) begin
        if (rst) begin
            load_weight <= 0;
            write_tile <= 0;
            state <= IDLE;
        end else case (state)
            IDLE, DONE: begin
                if ((state == IDLE || layer_ack) && layer_start) begin
                    start_new_layer();
                    state <= LOAD_WEIGHT;
                end else if (layer_ack) state <= IDLE;
            end
            LOAD_WEIGHT: if (done_sync[2]) begin
                load_weight <= 0;
                state <= WAIT_TILE_ROWS;
            end
            WAIT_TILE_ROWS: begin
                // Both row commits and generator setup must precede PRIME.
                if (tile_rows_ready && window_ready) state <= START_TILE;
            end
            START_TILE: state <= WAIT_TILE_DONE;
            WAIT_TILE_DONE: if (tile_done) begin
                write_tile <= 1;
                state <= WRITE_TILE;
            end
            WRITE_TILE: if (done_sync[0]) begin
                // Keep coordinates and the DDR descriptor stable until accepted.
                write_tile <= 0;
                if (!last_x) begin
                    tile_x <= tile_x + 9'd13;
                    first_byte <= first_byte + 13;
                    state <= WAIT_TILE_ROWS;
                end else if (!last_y) begin
                    tile_x <= 0;
                    tile_y <= tile_y + 1'b1;
                    output_row_base <= output_row_base + output_stride;
                    first_byte <= output_row_base + output_stride;
                    state <= WAIT_TILE_ROWS;
                end else if (filters_left != 0) begin
                    tile_x <= 0;
                    tile_y <= 0;
                    group_base <= group_base + ((channel_stride << 4) + (channel_stride << 3));
                    output_row_base <= group_base + ((channel_stride << 4) + (channel_stride << 3));
                    first_byte <= group_base + ((channel_stride << 4) + (channel_stride << 3));
                    cols <= filters_left > 24 ? 5'd24 : filters_left[4:0];
                    filters_left <= filters_left > 24 ? filters_left - 11'd24 : 0;
                    load_weight <= 1;
                    state <= LOAD_WEIGHT;
                end else state <= DONE;
            end
        endcase
    end
endmodule
