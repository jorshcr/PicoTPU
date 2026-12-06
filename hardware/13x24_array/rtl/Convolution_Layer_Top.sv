`timescale 1ns/1ps
// Runs one unpooled convolution layer from DDR read through masked writeback.
// During FEED, the engine consumes eight activations and twenty-four weights per clk.
// Hold layer configuration stable from start through done. Map destinations
// must be disjoint from live inputs. Filter and bias groups begin on 16B boundaries.
module Convolution_Layer_Top (
    // Clock and reset domains
    input logic clk, rst, ui_clk, ui_rst,
    input logic init_calib_complete, // MIG calibration status

    // Layer scheduler
    input logic layer_start, layer_ack, first_layer, kernel_3x3, activation_en,
    input logic [8:0] width, height,
    input logic [10:0] d_in, d_out,
    input logic [26:0] input_map_base, output_map_base, weight_base, bias_base,
    input logic [3:0] shift_data,
    input logic overwrite_safe,
    output logic layer_done, config_error,

    // DDR2 MIG application port (ui_clk)
    input logic app_rdy, app_wdf_rdy, app_rd_data_valid,
    input logic [127:0] app_rd_data,
    output logic app_en, app_wdf_wren, app_wdf_end,
    output logic [2:0] app_cmd,
    output logic [26:0] app_addr,
    output logic [127:0] app_wdf_data,
    output logic [15:0] app_wdf_mask
);

    // Layer_Controller
    logic tile_start, tile_done, tile_out_ack, write_tile, tile_write_done;
    logic load_weight, weight_load_done, load_input, input_load_done;
    logic window_prepare, window_ready, tile_rows_ready;
    logic [8:0] tile_x, tile_y, requested_y, input_row;
    logic [26:0] first_byte, channel_stride, input_row_byte;
    logic [27:0] input_row_bytes;
    logic [3:0] positions;
    logic [4:0] filters;

    // Filter group addresses
    wire [13:0] k_words = kernel_3x3 ? d_in * 9 : d_in;
    wire [27:0] weight_bytes = {10'd0,k_words,4'b0} + {11'd0,k_words,3'b0};
    logic [26:0] group_weight, group_bias;
    logic prev_weight;

    // Row loader and streaming window
    logic wr_en;
    logic [1:0] wr_slot, row_slot [0:2], line_slot;
    logic [10:0] wr_word, line_word [0:15];
    logic [63:0] wr_data;
    logic [127:0] line_data;
    logic [103:0] input_word;
    logic line_rd_en, buffer_rd_en;
    logic [13:0] buffer_addr;

    // DDR transfers and engine lanes
    logic weight_wr_en, bias_wr_en;
    logic [13:0] weight_wr_addr;
    logic [191:0] weight_wr_data;
    logic [4:0] bias_addr;
    logic signed [31:0] bias_data;
    wire signed [7:0] input_data [0:12], weight_data [0:23], results [0:12][0:23];

    for (genvar i=0; i<13; i++)
        assign input_data[i] = input_word[8*i +: 8];

    // Advance to the next aligned filter and bias groups after a load.
    always_ff @(posedge clk) begin
        if (rst) prev_weight <= 0;
        else begin
            prev_weight <= load_weight;
            if (layer_start) begin
                group_weight <= weight_base;
                group_bias <= bias_base;
            end else if (prev_weight && !load_weight) begin
                group_weight <= group_weight + ((weight_bytes + 15) & ~28'd15);
                group_bias <= group_bias + 96;
            end
        end
    end

    // Layer scheduling and activation stream

    Layer_Controller layer_controller (.x_in(width), .x_out(width), .y_in(height), .y_out(height),
        .input_channel(11'd0), .*);

    Line_Buffer input_line_buffer (.rd_en(line_rd_en), .rd_slot(line_slot), .rd_word(line_word),
        .rd_data(line_data), .*);
    Spatial_Window_Generator input_window_generator (.prepare(window_prepare), .rows_ready(tile_rows_ready),
        .active_lanes(positions), .channels(d_in), .tile_ready(window_ready),
        .prepare_ready(), .last_read(), .*);

    // DDR reads, convolution and writeback

    // Launch the held tile width and request together, one engine clock after B.
    logic write_request;
    logic [3:0] write_positions;
    always_ff @(posedge clk) begin
        if (rst) write_request <= 1'b0;
        else write_request <= write_tile;
        if (write_tile && !write_request) write_positions <= positions;
    end

    Layer_Memory_Interface layer_memory_interface (.clk(ui_clk), .rst(ui_rst), .engine_clk(clk), .engine_rst(rst),
        .write_tile(write_request), .positions(write_positions),
        .base_byte(load_weight ? group_weight : input_row_byte),
        .byte_count(load_weight ? weight_bytes : input_row_bytes),
        .extra_rows(d_in-11'd1), .plane_stride_bytes(channel_stride),
        .bias_base_byte(group_bias), .*);

    InputBuffer weights (.clk(clk), .wr_en(weight_wr_en), .rd_en(buffer_rd_en),
        .addr(weight_wr_en ? weight_wr_addr : buffer_addr),
        .data_in(weight_wr_data), .data_out(weight_data));
    Convolution_Engine convolution_engine (.active_rows(positions), .active_cols(filters),
        .shift_wr_en(layer_start), .tile_ack(tile_out_ack), .start_ready(), .busy(), .*);
endmodule
