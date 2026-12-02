`timescale 1ns / 1ps

// ConvLayerTop: one convolution layer from DDR to DDR.
// LayerController sequences TransferEngine (DDR traffic, im2col, bias load, output write) and
// ConvEngineTop (8x8 systolic array and post-processing) through the input and weight buffers.
// Inputs: layer config and layer_start/layer_ack. Outputs: layer_done, layer_error, and the
// 8-byte-word memory port (connect to MemPort64ToMig for DDR2).
// Buffer addresses come from TransferEngine while it is busy, otherwise from the engine.
// Timing: see LayerController.

module ConvLayerTop (
    input  logic clk, rst,

    // Layer configs
    input  logic [8:0] x_in, y_in,
    input  logic [10:0] d_in, d_out,
    input  logic k3,
    input  logic [3:0] shift,
    input  logic act,
    input  logic [23:0] in_base, out_base, w_base, b_base,

    // Start and handshake signals
    input  logic layer_start, layer_ack,
    output logic layer_done, layer_error,

    //-------------------------------------------//

    // Memory port, 8-byte words
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready,
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata
);
    // LayerController to engine and TransferEngine
    logic tile_start, tile_out_ack, start_ready, tile_done, config_error, activation_en;
    logic [13:0] k_words;
    logic [3:0] rows, cols;
    logic op_start, op_done, te_busy;
    logic [1:0] op_type;
    logic [6:0] op_group;
    logic [8:0] op_y;
    logic [5:0] op_xb;
    logic [8:0] cfg_height;
    logic [6:0] cfg_x_blocks;
    logic [10:0] cfg_cin, cfg_cout;
    logic cfg_k3;
    logic [3:0] cfg_shift;
    logic [23:0] cfg_in_base, cfg_out_base, cfg_w_base, cfg_b_base;

    // Buffers, PostProcessor config and results
    logic buffer_rd_en, engine_busy;
    logic [13:0] buffer_addr;
    logic signed [7:0] input_data [0:7], weight_data [0:7];
    logic wbuf_we, ibuf_we;
    logic [13:0] wbuf_addr, ibuf_addr;
    logic [63:0] wbuf_data, ibuf_data;
    logic bias_wr_en, shift_wr_en;
    logic [2:0] bias_addr;
    logic signed [31:0] bias_data;
    logic [3:0] shift_data;
    logic signed [7:0] results [0:7][0:7];

    LayerController layer_controller (
        .clk(clk), .rst(rst),
        .x_in(x_in), .y_in(y_in), .d_in(d_in), .d_out(d_out), .k3(k3), .shift(shift),
        .act(act), .in_base(in_base), .out_base(out_base), .w_base(w_base), .b_base(b_base),
        .layer_start(layer_start), .layer_ack(layer_ack),
        .layer_done(layer_done), .layer_error(layer_error),
        .start_ready(start_ready), .tile_done(tile_done), .config_error(config_error),
        .tile_start(tile_start), .tile_out_ack(tile_out_ack),
        .k_words(k_words), .rows(rows), .cols(cols), .activation_en(activation_en),
        .op_done(op_done), .op_start(op_start), .op_type(op_type),
        .op_group(op_group), .op_y(op_y), .op_xb(op_xb),
        .cfg_height(cfg_height), .cfg_x_blocks(cfg_x_blocks), .cfg_cin(cfg_cin),
        .cfg_cout(cfg_cout), .cfg_k3(cfg_k3), .cfg_shift(cfg_shift),
        .cfg_in_base(cfg_in_base), .cfg_out_base(cfg_out_base),
        .cfg_w_base(cfg_w_base), .cfg_b_base(cfg_b_base)
    );

    TransferEngine transfer_engine (
        .clk(clk), .rst(rst),
        .op_start(op_start), .op_type(op_type), .op_group(op_group), .op_y(op_y),
        .op_xb(op_xb), .op_cols(cols), .op_done(op_done), .busy(te_busy),
        .height(cfg_height), .x_blocks(cfg_x_blocks), .cin(cfg_cin), .cout(cfg_cout),
        .k_words(k_words), .k3(cfg_k3), .shift(cfg_shift),
        .in_base(cfg_in_base), .out_base(cfg_out_base), .w_base(cfg_w_base), .b_base(cfg_b_base),
        .m_req_valid(m_req_valid), .m_req_we(m_req_we), .m_req_addr(m_req_addr),
        .m_req_wdata(m_req_wdata), .m_req_ready(m_req_ready),
        .m_rsp_valid(m_rsp_valid), .m_rsp_rdata(m_rsp_rdata),
        .wbuf_we(wbuf_we), .ibuf_we(ibuf_we), .wbuf_addr(wbuf_addr), .ibuf_addr(ibuf_addr),
        .wbuf_data(wbuf_data), .ibuf_data(ibuf_data),
        .bias_wr_en(bias_wr_en), .bias_addr(bias_addr), .bias_data(bias_data),
        .shift_wr_en(shift_wr_en), .shift_data(shift_data), .results(results)
    );

    // TransferEngine owns the buffer address while busy; the engine reads only when it is idle
    InputBuffer input_buffer (
        .clk(clk), .wr_en(ibuf_we), .rd_en(buffer_rd_en),
        .addr(te_busy ? ibuf_addr : buffer_addr), .data_in(ibuf_data), .data_out(input_data)
    );

    InputBuffer weight_buffer (
        .clk(clk), .wr_en(wbuf_we), .rd_en(buffer_rd_en),
        .addr(te_busy ? wbuf_addr : buffer_addr), .data_in(wbuf_data), .data_out(weight_data)
    );

    ConvEngineTop conv_engine (
        .clk(clk), .rst(rst),
        .buffer_rd_en(buffer_rd_en), .buffer_addr(buffer_addr),
        .input_data(input_data), .weight_data(weight_data),
        .tile_start(tile_start), .k_words(k_words), .active_rows(rows), .active_cols(cols),
        .bias_wr_en(bias_wr_en), .bias_addr(bias_addr), .bias_data(bias_data),
        .shift_wr_en(shift_wr_en), .shift_data(shift_data), .activation_en(activation_en),
        .tile_ack(tile_out_ack), .start_ready(start_ready), .busy(engine_busy),
        .config_error(config_error), .tile_done(tile_done), .results(results)
    );

    wire unused_engine_busy = engine_busy;

endmodule
