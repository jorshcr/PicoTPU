`timescale 1ns / 1ps

module LayerController (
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

    // MIG_write descriptor for the current unpooled convolution tile.
    output logic [26:0] first_byte, channel_stride,
    output logic [3:0] positions, filters

    //-------------------------------------------//

    // Layer-Level Control Signals

);
    typedef enum logic [2:0] {
        IDLE, PREP_TILE, START_TILE, WAIT_TILE,
        WRITE_TILE, LOAD_WEIGHT, DONE 
    } state_t;
    state_t state;


    logic [8:0] x_in_latched, y_in_latched; 
    logic [8:0] layer_width, layer_height;
    logic [10:0] d_in_latched;

    logic [8:0] x_left, y_left;
    logic [10:0] filters_left;

    // d_in determines k = 3x3xd_in
    // d_out determines num of filters to apply

    logic [3:0] rows, cols;
    logic [13:0] k;

    localparam logic [26:0] IMAGE_BASE = 27'h1000000;

    // One INT8 per x position. Widen before rounding (511 rounds to 512).
    function automatic logic [9:0] padded_width(input logic [8:0] width);
        return ({1'b0, width} + 10'd15) & 10'h3f0;
    endfunction

    logic [26:0] input_base, input_plane_bytes;
    logic [9:0] input_stride, output_stride;
    logic [26:0] group_base, output_row_base;

    assign input_row_byte = input_base + input_channel * input_plane_bytes
                                       + input_row * input_stride;
    assign input_row_bytes = {18'd0, input_stride};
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

    // Repetetive task of latching inputs / resetting the x,y count of layer
    task automatic start_new_layer();
        input_base <= first_layer ? IMAGE_BASE : input_map_base;
        input_stride <= padded_width(x_in);
        input_plane_bytes <= y_in * padded_width(x_in);
        output_stride <= padded_width(x_out);
        channel_stride <= y_out * padded_width(x_out);
        group_base <= output_map_base;
        output_row_base <= output_map_base;
        first_byte <= output_map_base;
        x_in_latched <= x_in;
        y_in_latched <= y_in;
        d_in_latched <= d_in;
        layer_width <= x_out;
        layer_height <= y_out;
        load_weight <= 1;
        cols <= d_out > 8 ? 4'd8 : d_out[3:0];
        filters_left <= d_out > 8 ? d_out - 11'd8 : 0;
        x_left <= x_out;
        y_left <= y_out;
    endtask

    always_ff @(posedge clk) begin
        if (rst) begin
            load_weight <= 0;
            load_input <= 0;
            write_tile <= 0;
            state <= IDLE;
        end else begin

            case (state)
                IDLE: begin
                    // data path
                    if (layer_start) start_new_layer();

                    // state transitions
                    if (layer_start) state <= LOAD_WEIGHT;
                end
                LOAD_WEIGHT: begin
                    // data path
                    if (done_sync[2]) begin
                        load_weight <= 0;
                        load_input <= 1;
                        rows <= x_left > 8 ? 4'd8 : x_left[3:0];
                        if (x_left > 8) x_left <= x_left - 9'd8;
                        else begin
                            x_left <= layer_width;
                            y_left <= y_left - 1'b1;
                        end
                    end

                    // state transitions
                    if (done_sync[2]) state <= PREP_TILE;
                end
                PREP_TILE: begin
                    // state transitions, wait until inputs laoded
                    if (done_sync[1]) begin
                        load_input <= 0;
                        state <= START_TILE;
                    end
                end
                START_TILE: begin
                    // state transitions, single clock assertion for tile_controller
                    state <= WAIT_TILE;
                end
                WAIT_TILE: begin
                    if (tile_done) begin
                        write_tile <= 1;

                        state <= WRITE_TILE;
                    end
                end
                WRITE_TILE: begin
                    // data path
                    if (done_sync[0]) begin
                        write_tile <= 0;
                        if (y_left != 0) begin
                            // x_left has already advanced to the upcoming tile.
                            if (x_left == layer_width) begin
                                output_row_base <= output_row_base + output_stride;
                                first_byte <= output_row_base + output_stride;
                            end else first_byte <= first_byte + 8;
                            load_input <= 1;
                            rows <= x_left > 8 ? 4'd8 : x_left[3:0];
                            if (x_left > 8) x_left <= x_left - 9'd8;
                            else begin
                                x_left <= layer_width;
                                y_left <= y_left - 1'b1;
                            end
                        end else if (filters_left != 0) begin
                            group_base <= group_base + (channel_stride << 3);
                            output_row_base <= group_base + (channel_stride << 3);
                            first_byte <= group_base + (channel_stride << 3);
                            load_weight <= 1;
                            cols <= filters_left > 8 ? 4'd8 : filters_left[3:0];
                            filters_left <= filters_left > 8 ? filters_left - 11'd8 : 0;
                            x_left <= layer_width;
                            y_left <= layer_height;
                        end
                    end

                    // state transitions
                    if (done_sync[0]) begin
                        if (y_left != 0) state <= PREP_TILE;
                        else if (filters_left != 0) state <= LOAD_WEIGHT;
                        else state <= DONE;
                    end
                end
                DONE: begin
                    // data path
                    if (layer_ack && layer_start) start_new_layer();

                    // state transitions
                    if (layer_ack && layer_start) state <= LOAD_WEIGHT;
                    else if (layer_ack) state <= IDLE;
                end
            endcase
        end
    end
endmodule
