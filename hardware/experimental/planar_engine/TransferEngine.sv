`timescale 1ns / 1ps

// Loads weights and window rows from DDR and schedules tile writeback.
// Row data crosses from the MIG clock to engine_clk before LineBuffer writes.
module TransferEngine (

    input  logic clk, rst, // MIG ui_clk domain
    input  logic engine_clk, engine_rst,

    // Top Level Inputs/Outputs to other Control
    // LayerController read descriptor: hold stable through acknowledgment.
    input  logic [26:0] base_byte,  // 16-byte aligned DDR byte address
    input  logic [27:0] byte_count, // Positive, in range; weights in 8-byte words, up to 72 KiB
    // Input batch: byte_count per channel-row, distance between channel planes.
    // Zero extra rows is the original single-row transfer.
    input logic [10:0] extra_rows,
    input logic [26:0] plane_stride_bytes,

    // Separate aligned DDR address of eight little-endian INT32 biases.
    // Keep it stable with the weight descriptor until weight_load_done.
    input logic [26:0] bias_base_byte,

    // LayerController requests and completion
    input  logic load_weight, load_input, write_tile,
    output logic weight_load_done, input_load_done, tile_write_done,

    //-------------------------------------------//

    // LayerController write descriptor and ConvEngineTop result tile
    input logic overwrite_safe,
    input logic [26:0] first_byte, channel_stride,
    input logic [3:0] positions, filters,
    input logic signed [7:0] results [0:7][0:7],

    // MIG write data (ui_clk)
    input logic app_wdf_rdy,
    output logic app_wdf_wren, app_wdf_end,
    output logic [127:0] app_wdf_data,
    output logic [15:0] app_wdf_mask,

    // Shared MIG command port (ui_clk)
    input  logic init_calib_complete, app_rdy,
    output logic app_en,
    output logic [2:0] app_cmd,
    output logic [26:0] app_addr,

    // MIG read response (ui_clk)
    input  logic app_rd_data_valid,
    input  logic [127:0] app_rd_data,

    // Weight BRAM write port (engine_clk)
    output logic weight_wr_en,
    output logic [13:0] weight_wr_addr,
    output logic [63:0] weight_wr_data,

    // One signed INT32 bias per filter, written on engine_clk.
    output logic bias_wr_en,
    output logic [2:0] bias_addr,
    output logic signed [31:0] bias_data,

    // LayerController window request and address query (engine_clk)
    input logic kernel_3x3,
    input logic [8:0] width, height, requested_y, tile_y,
    output logic [8:0] input_row,

    // LineBuffer write port and SpatialWindowGen slot map (engine_clk)
    output logic wr_en,
    output logic [1:0] wr_slot, row_slot [0:2],
    output logic [10:0] wr_word,
    output logic [63:0] wr_data
);
    logic batch_request, batch_done, row_valid, row_ready, row_last;
    logic [127:0] row_data;

    logic writing_tile, transfer_complete, read_en, write_en;
    logic [2:0] read_cmd, write_cmd;
    logic [26:0] read_addr, write_addr;

    // TransferEngine selects the MIG command source.
    assign app_en = writing_tile ? write_en : read_en;
    assign app_addr = writing_tile ? write_addr : read_addr;
    assign app_cmd = writing_tile ? write_cmd : read_cmd;

    WindowRowLoader loader (
        .clk(engine_clk), .rst(engine_rst), .invalidate(load_weight),
        .window_done(input_load_done), .*
    );

    TransferController controller (
        .load_input(batch_request), .input_load_done(batch_done),
        .tile_inputs_ready(1'b1), .row_bytes(), .loading_weights(), .loading_inputs(),
        .app_en(read_en), .app_cmd(read_cmd), .app_addr(read_addr), .*
    );
    MIG_write writer (
        .ui_clk(clk), .app_en(write_en), .app_cmd(write_cmd), .app_addr(write_addr), .*
    );
endmodule

// Sequencing for one DDR batch, filter group or tile write.
module TransferController (

    input  logic clk, rst, // MIG ui_clk domain
    input  logic engine_clk, engine_rst,

    // Top Level Inputs/Outputs to other Control
    // LayerController read descriptor: hold stable through acknowledgment.
    input  logic [26:0] base_byte,  // 16-byte aligned DDR byte address
    input  logic [27:0] byte_count, // Positive, in range; weights in 8-byte words, up to 72 KiB
    // Input batch: byte_count per channel-row, distance between channel planes.
    // Zero extra rows is the original single-row transfer.
    input logic [10:0] extra_rows,
    input logic [26:0] plane_stride_bytes,

    // Separate aligned DDR address of eight little-endian INT32 biases.
    // Keep it stable with the weight descriptor until weight_load_done.
    input logic [26:0] bias_base_byte,

    // LayerController requests and completion
    input  logic load_weight, load_input, write_tile,
    output logic weight_load_done, input_load_done, tile_write_done,

    //-------------------------------------------//

    // Transfer Engine Control Signals
    output logic loading_weights, loading_inputs, writing_tile,
    input  logic transfer_complete, // Tile write completion

    // MIG read command (ui_clk)
    input  logic init_calib_complete, app_rdy,
    output logic app_en,
    output logic [2:0] app_cmd,
    output logic [26:0] app_addr,

    // MIG read response (ui_clk)
    input  logic app_rd_data_valid,
    input  logic [127:0] app_rd_data,

    // Weight BRAM write port (engine_clk)
    output logic weight_wr_en,
    output logic [13:0] weight_wr_addr,
    output logic [63:0] weight_wr_data,

    // One signed INT32 bias per filter, written on engine_clk.
    output logic bias_wr_en,
    output logic [2:0] bias_addr,
    output logic signed [31:0] bias_data,

    // Input row writer (engine_clk)
    input  logic row_ready, tile_inputs_ready,
    output logic row_valid, row_last,
    output logic [4:0] row_bytes,
    output logic [127:0] row_data
);
    typedef enum logic [3:0] {
        IDLE, LOAD_WEIGHT, LOAD_INPUT, WRITE_TILE,
        ACK_WEIGHT, ACK_INPUT, ACK_WRITE, START_BIAS, LOAD_BIAS
    } state_t;
    state_t state;

    // clk is MIG ui_clk. The source holds each request until completion.
    (* ASYNC_REG = "TRUE" *) logic [2:0] req_meta, req_sync;
    always_ff @(posedge clk) begin
        if (rst) begin
            req_meta <= 0;
            req_sync <= 0;
        end else begin
            req_meta <= {load_weight, load_input, write_tile};
            req_sync <= req_meta;
        end
    end

    wire bias_start = state == START_BIAS;
    wire read_start = !rst && (bias_start || (state == IDLE && (|req_sync[2:1])));
    wire read_done;
    MIG_read reader (
        .ui_clk(clk), .start(read_start), .is_weight(req_sync[2] && !bias_start), .is_bias(bias_start),
        .base_byte(bias_start ? bias_base_byte : base_byte),
        .byte_count(bias_start ? 28'd32 : byte_count),
        .done(read_done), .*
    );

    // Output Function Logic Based on States
    assign loading_weights = !rst && (state == LOAD_WEIGHT);
    assign loading_inputs = !rst && (state == LOAD_INPUT);
    assign writing_tile = !rst && (state == WRITE_TILE);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            weight_load_done <= 0;
            input_load_done <= 0;
            tile_write_done <= 0;
        end else begin
            case (state) // each case is a distinct command rather than a unified state machine
                IDLE: begin
                    // state transitions
                    if (req_sync[2]) state <= LOAD_WEIGHT;
                    else if (req_sync[1]) state <= LOAD_INPUT;
                    else if (req_sync[0]) state <= WRITE_TILE;
                end
                LOAD_WEIGHT: if (read_done) state <= START_BIAS;
                START_BIAS: state <= LOAD_BIAS;
                LOAD_BIAS: begin
                    // data path
                    if (read_done) weight_load_done <= 1;

                    // state transitions
                    if (read_done) state <= ACK_WEIGHT;
                end
                LOAD_INPUT: begin
                    // data path
                    if (read_done) input_load_done <= 1;

                    // state transitions
                    if (read_done) state <= ACK_INPUT;
                end
                WRITE_TILE: begin
                    // data path
                    if (transfer_complete) tile_write_done <= 1;

                    // state transitions
                    if (transfer_complete) state <= ACK_WRITE;
                end
                ACK_WEIGHT: begin
                    // data path
                    if (!req_sync[2]) weight_load_done <= 0;

                    // state transitions
                    if (!req_sync[2]) state <= IDLE;
                end
                ACK_INPUT: begin
                    // data path
                    if (!req_sync[1]) input_load_done <= 0;

                    // state transitions
                    if (!req_sync[1]) state <= IDLE;
                end
                ACK_WRITE: begin
                    // data path
                    if (!req_sync[0]) tile_write_done <= 0;

                    // state transitions
                    if (!req_sync[0]) state <= IDLE;
                end
            endcase
        end
    end
endmodule
