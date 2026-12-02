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
    input logic weight_load_done, input_load_done, tile_write_done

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

    // Output Function Logic Based on States
    assign tile_start = !rst && (state == START_TILE);
    assign tile_out_ack = !rst && (state == WRITE_TILE) && tile_write_done;
    assign layer_done = !rst && (state == DONE);

    // Repetetive task of latching inputs / resetting the x,y count of layer
    task automatic start_new_layer();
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
            load_weight <= 0;
            load_input <= 0;
            write_tile <= 0;

            case (state)
                IDLE: begin
                    // data path
                    if (layer_start) start_new_layer();

                    // state transitions
                    if (layer_start) state <= LOAD_WEIGHT;
                end
                LOAD_WEIGHT: begin
                    // data path
                    if (weight_load_done) begin
                        load_input <= 1;
                        rows <= x_left > 8 ? 4'd8 : x_left[3:0];
                        if (x_left > 8) x_left <= x_left - 9'd8;
                        else begin
                            x_left <= layer_width;
                            y_left <= y_left - 1'b1;
                        end
                    end

                    // state transitions
                    if (weight_load_done) state <= PREP_TILE;
                end
                PREP_TILE: begin
                    // state transitions, wait until inputs laoded
                    if (input_load_done) state <= START_TILE;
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
                    if (tile_write_done) begin
                        if (y_left != 0) begin
                            load_input <= 1;
                            rows <= x_left > 8 ? 4'd8 : x_left[3:0];
                            if (x_left > 8) x_left <= x_left - 9'd8;
                            else begin
                                x_left <= layer_width;
                                y_left <= y_left - 1'b1;
                            end
                        end else if (filters_left != 0) begin
                            load_weight <= 1;
                            cols <= filters_left > 8 ? 4'd8 : filters_left[3:0];
                            filters_left <= filters_left > 8 ? filters_left - 11'd8 : 0;
                            x_left <= layer_width;
                            y_left <= layer_height;
                        end
                    end

                    // state transitions
                    if (tile_write_done) begin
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
