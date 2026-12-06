`timescale 1ns / 1ps

module Convolution_Engine (
    input logic clk, rst,

    // One-cycle synchronous reads from B's activation and weight buffers.
    output logic buffer_rd_en,
    output logic [13:0] buffer_addr,
    input logic signed [7:0] input_data [0:12], weight_data [0:23],

    // Tile configuration
    input logic tile_start,
    input logic [13:0] k_words,
    input logic [3:0] active_rows,
    input logic [4:0] active_cols,

    input logic bias_wr_en,
    input logic [4:0] bias_addr,
    input logic signed [31:0] bias_data,
    input logic shift_wr_en,
    input logic [3:0] shift_data,
    input logic activation_en,

    // Output handshake
    input logic tile_ack,
    output logic start_ready, busy, config_error, tile_done,
    output logic signed [7:0] results [0:12][0:23]
);

    wire signed [31:0] array_acc [0:12][0:23];
    wire signed [7:0] array_a [0:12], array_b [0:23];
    wire array_rst, array_en, feed_valid;
    wire config_enable;
    wire [23:0] post_lane_valid, post_out_valid;
    wire [3:0] post_row_idx [0:23], post_out_row [0:23];
    wire post_last_diagonal, post_out_bank, post_process_done;
    wire signed [31:0] post_acc [0:23];
    wire signed [7:0] post_data [0:23];
    logic activation_latched;
    wire accept_tile = tile_start && start_ready &&
                       k_words >= 1 && k_words <= 9216 &&
                       active_rows >= 1 && active_rows <= 13 &&
                       active_cols >= 1 && active_cols <= 24;
    assign config_enable = start_ready && !tile_start;


    assign busy = !start_ready;
    always_ff @(posedge clk or posedge rst) begin
        if (rst) config_error <= 0;
        else config_error <= tile_start && start_ready && !accept_tile;
    end

    Tile_Controller tile_controller (
        .clk(clk), .rst(rst), .tile_start(accept_tile), .tile_ack(tile_ack),
        .k(k_words), .rows(active_rows), .cols(active_cols),
        .tile_done(tile_done), .start_ready(start_ready),
        .array_rst(array_rst), .array_en(array_en), .feed_valid(feed_valid),
        .buffer_rd_en(buffer_rd_en), .buffer_addr(buffer_addr),
        .post_lane_valid(post_lane_valid), .post_row_idx(post_row_idx),
        .post_last_diagonal(post_last_diagonal), .post_process_done(post_process_done)
    );

    // Load unused lanes as zero; inject zeros into the lane delays during drain.
    // Feed_Valid = 1 if we are in FEED
    for (genvar lane = 0; lane < 13; lane++) begin
        assign array_a[lane] = feed_valid ? input_data[lane] : 8'sd0;
    end
    for (genvar lane = 0; lane < 24; lane++) begin
        assign array_b[lane] = feed_valid ? weight_data[lane] : 8'sd0;
    end

    SystolicArray systolic_array (
        .clk(clk),
        .rst(array_rst),
        .en(array_en),
        .clear(1'b0),
        .inputA(array_a),
        .inputB(array_b),
        .arrayAcc(array_acc)
    );

    for (genvar c = 0; c < 24; c++) begin
        assign post_acc[c] = post_lane_valid[c] ? array_acc[post_row_idx[c]][c] : 32'sd0;
    end

    PostProcessor post_processor (
        .clk(clk), .rst(rst),
        .bias_wr_en(bias_wr_en && config_enable), .bias_addr(bias_addr), .bias_data(bias_data),
        .shift_wr_en(shift_wr_en && config_enable), .shift_data(shift_data),
        .post_lane_valid(post_lane_valid), .activation_en(activation_latched), .lane_acc(post_acc),
        .post_row_idx(post_row_idx), .tile_bank(1'b0), .post_last_diagonal(post_last_diagonal),
        .result_lane_valid(post_out_valid), .lane_biased_sum(), .lane_result(post_data),
        .result_row_idx(post_out_row), .result_bank(post_out_bank), .post_process_done(post_process_done)
    );

    always_ff @(posedge clk or posedge rst) begin
        if (rst) activation_latched <= 0;
        else if (accept_tile) activation_latched <= activation_en;
    end

    // Assemble streamed lanes into one tile; hold until receiver acknowledgment.
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            for (int r = 0; r < 13; r++)
                for (int c = 0; c < 24; c++)
                    results[r][c] <= 0;
        end else if (accept_tile) begin
            for (int r = 0; r < 13; r++)
                for (int c = 0; c < 24; c++) results[r][c] <= 0;
        end else begin
            for (int c = 0; c < 24; c++)
                if (post_out_valid[c] && !post_out_bank)
                    results[post_out_row[c]][c] <= post_data[c];
        end
    end

endmodule
