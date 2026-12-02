`timescale 1ns / 1ps

// InferenceCore: the whole network from DDR to DDR.
// NetworkController walks the layer table and runs ConvLayerTop or PoolEngine for each row.
// MemArbiter shares one 8-byte-word memory port: conv on port 0, pool on port 1, and ports
// 2 (UART loader) and 3 (camera writer) brought out for the clients outside the core.
// Inputs: net_start, mem_idle from MemPort64ToMig, the port 2 and 3 requests.
// Outputs: net_done (also high on error), net_error, error_step, step status, the shared
// memory port toward MemPort64ToMig, and the port 2 and 3 responses.
// Timing: see NetworkController; each step runs to completion before the next starts.

module InferenceCore #(
    parameter string TABLE_FILE = "layer_table_256.mem",
    parameter int NUM_STEPS = 15
) (
    input  logic clk, rst,

    // Network start and status
    input  logic net_start,
    output logic net_done,
    output logic net_error,
    output logic [4:0] error_step,
    output logic [4:0] step_index,
    output logic step_done,

    // External requesters: index 0 = arbiter port 2 (UART loader), 1 = port 3 (camera writer)
    input  logic [1:0] ext_req_valid,
    input  logic [1:0] ext_req_we,
    input  logic [23:0] ext_req_addr [0:1],
    input  logic [63:0] ext_req_wdata [0:1],
    output logic [1:0] ext_req_ready,
    output logic [1:0] ext_rsp_valid,
    output logic [63:0] ext_rsp_rdata,

    //-------------------------------------------//

    // Shared memory port to MemPort64ToMig, and its idle flag
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready,
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata,
    input  logic mem_idle
);
    // Step config from NetworkController to both engines
    logic [8:0] x_in, y_in;
    logic [10:0] d_in, d_out;
    logic k3, act;
    logic [3:0] shift;
    logic [1:0] pool_stride;
    logic [23:0] in_base, out_base, w_base, b_base;
    logic conv_start, conv_ack, conv_done, conv_error;
    logic pool_start, pool_ack, pool_done, pool_error;

    // Arbiter requester ports
    logic conv_req_valid, conv_req_we, pool_req_valid, pool_req_we;
    logic [23:0] conv_req_addr, pool_req_addr;
    logic [63:0] conv_req_wdata, pool_req_wdata;
    logic [3:0] req_ready, rsp_valid;
    logic [23:0] req_addr [0:3];
    logic [63:0] req_wdata [0:3];
    logic [63:0] rsp_rdata;

    assign req_addr[0] = conv_req_addr;
    assign req_addr[1] = pool_req_addr;
    assign req_addr[2] = ext_req_addr[0];
    assign req_addr[3] = ext_req_addr[1];
    assign req_wdata[0] = conv_req_wdata;
    assign req_wdata[1] = pool_req_wdata;
    assign req_wdata[2] = ext_req_wdata[0];
    assign req_wdata[3] = ext_req_wdata[1];
    assign ext_req_ready = req_ready[3:2];
    assign ext_rsp_valid = rsp_valid[3:2];
    assign ext_rsp_rdata = rsp_rdata;

    NetworkController #(.TABLE_FILE(TABLE_FILE), .NUM_STEPS(NUM_STEPS)) controller (
        .clk(clk), .rst(rst),
        .net_start(net_start), .net_done(net_done), .net_error(net_error),
        .error_step(error_step), .step_index(step_index), .step_done(step_done),
        .mem_idle(mem_idle),
        .x_in(x_in), .y_in(y_in), .d_in(d_in), .d_out(d_out), .k3(k3), .shift(shift),
        .act(act), .pool_stride(pool_stride),
        .in_base(in_base), .out_base(out_base), .w_base(w_base), .b_base(b_base),
        .conv_start(conv_start), .conv_ack(conv_ack), .conv_done(conv_done),
        .conv_error(conv_error),
        .pool_start(pool_start), .pool_ack(pool_ack), .pool_done(pool_done),
        .pool_error(pool_error)
    );

    ConvLayerTop conv (
        .clk(clk), .rst(rst),
        .x_in(x_in), .y_in(y_in), .d_in(d_in), .d_out(d_out), .k3(k3), .shift(shift),
        .act(act), .in_base(in_base), .out_base(out_base), .w_base(w_base), .b_base(b_base),
        .layer_start(conv_start), .layer_ack(conv_ack),
        .layer_done(conv_done), .layer_error(conv_error),
        .m_req_valid(conv_req_valid), .m_req_we(conv_req_we), .m_req_addr(conv_req_addr),
        .m_req_wdata(conv_req_wdata), .m_req_ready(req_ready[0]),
        .m_rsp_valid(rsp_valid[0]), .m_rsp_rdata(rsp_rdata)
    );

    PoolEngine pool (
        .clk(clk), .rst(rst),
        .x_in(x_in), .y_in(y_in), .d_in(d_in), .pool_stride(pool_stride),
        .in_base(in_base), .out_base(out_base),
        .layer_start(pool_start), .layer_ack(pool_ack),
        .layer_done(pool_done), .layer_error(pool_error),
        .m_req_valid(pool_req_valid), .m_req_we(pool_req_we), .m_req_addr(pool_req_addr),
        .m_req_wdata(pool_req_wdata), .m_req_ready(req_ready[1]),
        .m_rsp_valid(rsp_valid[1]), .m_rsp_rdata(rsp_rdata)
    );

    MemArbiter arbiter (
        .clk(clk), .rst(rst),
        .req_valid({ext_req_valid, pool_req_valid, conv_req_valid}),
        .req_we({ext_req_we, pool_req_we, conv_req_we}),
        .req_addr(req_addr), .req_wdata(req_wdata),
        .req_ready(req_ready), .rsp_valid(rsp_valid), .rsp_rdata(rsp_rdata),
        .m_req_valid(m_req_valid), .m_req_we(m_req_we), .m_req_addr(m_req_addr),
        .m_req_wdata(m_req_wdata), .m_req_ready(m_req_ready),
        .m_rsp_valid(m_rsp_valid), .m_rsp_rdata(m_rsp_rdata)
    );

endmodule
