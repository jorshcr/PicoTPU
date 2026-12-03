`timescale 1ns / 1ps

// Updated Module for Tile Controller (C): state machine to handle individual tiles from start to output. 
// Inputs: rows and columns of tile, k words (3x3xdepth), Outputs: tile_done once post processing is complete
// Timing: (K + R + C + 7) Clocks per tile

// Note about post-processing, as diagonals of the systolic array complete they feed into post processing module with up to eight valid positions across twenty-four filter lanes.

module Tile_Controller (

    input  logic clk, rst,
    // Top Level Inputs/Outputs to other Control
    // Tile Configs, Inputs from Layer_Controller
    input  logic [13:0] k, // # of words in a single image patch 3x3xdepth
    input  logic [3:0] rows, // # of rows to use for this tile
    input  logic [4:0] cols, // # of cols to use for this tile

    // Other Input Signals
    input logic tile_start, // signal to start systolic array
    input logic tile_ack, // signal that outputs were accepted
    
    // Outputs to Layer_Controller
    output logic tile_done, 

    //-------------------------------------------//

    // Convolution Engine Control Signals
    input logic post_process_done,
    output logic start_ready, array_rst, array_en, feed_valid,
    output logic buffer_rd_en,
    output logic [13:0] buffer_addr,
    output logic [23:0] post_lane_valid,
    output logic [2:0] post_row_idx [0:23],
    output logic post_last_diagonal


);
    typedef enum logic [2:0] {
        IDLE, INIT, PRIME, FEED, DRAIN, CAPTURE, POST_WAIT, DONE
    } state_t;
    state_t state;
    logic [13:0] k_latched, rd_addr;
    logic [3:0] rows_latched;
    logic [4:0] cols_latched;
    logic [4:0] drain_cycles, drain_count;


    // Output Function Logic Based on States
    assign start_ready = !rst && (state == IDLE || (state == DONE && tile_ack));
    assign array_rst = rst || state == INIT;
    assign feed_valid = state == FEED;
    assign array_en = feed_valid || state == DRAIN;
    assign tile_done = (state == DONE);
    assign buffer_rd_en = !rst && ((state == PRIME) ||
                          ((state == FEED) && 
                          (rd_addr != k_latched)));
    assign buffer_addr = rd_addr;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            post_lane_valid <= '0;
            post_last_diagonal <= 0;
            for (int c = 0; c < 24; c++) post_row_idx[c] <= 0;
            k_latched <= 0;
            rows_latched <= 0;
            cols_latched <= 0;
            rd_addr <= 0;
            drain_count <= 0;
            drain_cycles <= 0;
        end else begin
            case (state)
                IDLE: begin
                    // data path
                    if (tile_start) begin
                        k_latched <= k;
                        rows_latched <= rows;
                        cols_latched <= cols;
                    end

                    // state transitions
                    if (tile_start) state <= INIT;
                end
                INIT: begin
                    // data path
                    rd_addr <= 0;
                    drain_count <= {1'b0, rows_latched} + cols_latched - 5'd2;
                    drain_cycles <= {1'b0, rows_latched} + cols_latched - 5'd2;

                    // state transitions
                    state <= PRIME;
                end
                PRIME: begin
                    // data path
                    rd_addr <= rd_addr + 1'b1;

                    // state transitions
                    state <= FEED;
                end
                FEED: begin
                    // data path
                    if (buffer_rd_en) rd_addr <= rd_addr + 1'b1;

                    // state transitions
                    if (rd_addr == k_latched) begin
                        post_lane_valid <= 24'b1;
                        for (int c = 0; c < 24; c++) post_row_idx[c] <= 0;
                        post_last_diagonal <= (drain_cycles == 0);
                        if (drain_cycles == 0) state <= CAPTURE;
                        else state <= DRAIN;
                    end
                end
                DRAIN: begin
                    // data path
                    // Advance each active column to its next row.
                    for (int c = 0; c < 24; c++) begin
                        if (post_lane_valid[c]) begin
                            post_lane_valid[c] <= ({1'b0, post_row_idx[c]} + 4'd1 < rows_latched);
                            post_row_idx[c] <= post_row_idx[c] + 1'b1;
                        end
                    end
                    // Row zero enters the next column each clock.
                    for (int c = 1; c < 24; c++) begin
                        if (c < cols_latched && post_lane_valid[c-1] && post_row_idx[c-1] == 0) begin
                            post_lane_valid[c] <= 1;
                            post_row_idx[c] <= 0;
                        end
                    end
                    post_last_diagonal <= (drain_count == 1);
                    drain_count <= drain_count - 1;

                    // state transitions
                    if (drain_count == 1) begin
                        state <= CAPTURE;
                    end
                end
                CAPTURE: begin
                    post_lane_valid <= '0;
                    post_last_diagonal <= 0;

                    // state transition
                    state <= POST_WAIT;
                end
                POST_WAIT: begin
                    // data path
                    // state transition
                    if (post_process_done)
                        state <= DONE;
                end
                DONE: begin
                    // state transition
                    if (tile_ack && ~tile_start) begin
                        state <= IDLE;
                    end
                    if (tile_ack && tile_start) begin 
                        k_latched <= k;
                        rows_latched <= rows;
                        cols_latched <= cols;

                        state <= INIT;  
                    end
                end
            endcase
        end
    
    end
    
    

endmodule
