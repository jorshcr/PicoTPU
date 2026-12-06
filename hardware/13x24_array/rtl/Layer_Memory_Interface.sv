`timescale 1ns / 1ps

// Loads weights and window rows from DDR and schedules tile writeback.
// Row data crosses from the MIG clock to engine_clk before Line_Buffer writes.
module Layer_Memory_Interface (

    input  logic clk, rst, // MIG ui_clk domain
    input  logic engine_clk, engine_rst,

    // Top Level Inputs/Outputs to other Control
    // Layer_Controller read descriptor: hold stable through acknowledgment.
    input  logic [26:0] base_byte,  // 16-byte aligned DDR byte address
    input  logic [27:0] byte_count, // Positive, in range; weights in 24-byte words, up to 216 KiB
    // Input batch: byte_count per channel-row, distance between channel planes.
    // Zero extra rows is the original single-row transfer.
    input logic [10:0] extra_rows,
    input logic [26:0] plane_stride_bytes,

    // Separate aligned DDR address of twenty-four little-endian INT32 biases.
    // Keep it stable with the weight descriptor until weight_load_done.
    input logic [26:0] bias_base_byte,

    // Layer_Controller requests and completion
    input  logic load_weight, load_input, write_tile,
    output logic weight_load_done, input_load_done, tile_write_done,

    //-------------------------------------------//

    // Layer_Controller write descriptor and Convolution_Engine result tile
    input logic overwrite_safe,
    input logic [26:0] first_byte, channel_stride,
    input logic [3:0] positions,
    input logic [4:0] filters,
    input logic signed [7:0] results [0:12][0:23],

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
    output logic [191:0] weight_wr_data,

    // One signed INT32 bias per filter, written on engine_clk.
    output logic bias_wr_en,
    output logic [4:0] bias_addr,
    output logic signed [31:0] bias_data,

    // Layer_Controller window request and address query (engine_clk)
    input logic kernel_3x3,
    input logic [8:0] width, height, requested_y, tile_y,
    output logic [8:0] input_row,

    // Line_Buffer write port and Spatial_Window_Generator slot map (engine_clk)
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

    // Layer_Memory_Interface selects the MIG command source.
    assign app_en = writing_tile ? write_en : read_en;
    assign app_addr = writing_tile ? write_addr : read_addr;
    assign app_cmd = writing_tile ? write_cmd : read_cmd;

    Window_Row_Loader window_row_loader (
        .clk(engine_clk), .rst(engine_rst), .invalidate(load_weight),
        .window_done(input_load_done), .*
    );

    Layer_Transfer_Controller transfer_controller (
        .load_input(batch_request), .input_load_done(batch_done),
        .tile_inputs_ready(1'b1), .row_bytes(), .loading_weights(), .loading_inputs(),
        .app_en(read_en), .app_cmd(read_cmd), .app_addr(read_addr), .*
    );
    MIG_Write_Engine ddr_writer (
        .ui_clk(clk), .app_en(write_en), .app_cmd(write_cmd), .app_addr(write_addr), .*
    );
endmodule

// Sequencing for one DDR batch, filter group or tile write.
module Layer_Transfer_Controller (

    input  logic clk, rst, // MIG ui_clk domain
    input  logic engine_clk, engine_rst,

    // Top Level Inputs/Outputs to other Control
    // Layer_Controller read descriptor: hold stable through acknowledgment.
    input  logic [26:0] base_byte,  // 16-byte aligned DDR byte address
    input  logic [27:0] byte_count, // Positive, in range; weights in 24-byte words, up to 216 KiB
    // Input batch: byte_count per channel-row, distance between channel planes.
    // Zero extra rows is the original single-row transfer.
    input logic [10:0] extra_rows,
    input logic [26:0] plane_stride_bytes,

    // Separate aligned DDR address of twenty-four little-endian INT32 biases.
    // Keep it stable with the weight descriptor until weight_load_done.
    input logic [26:0] bias_base_byte,

    // Layer_Controller requests and completion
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
    output logic [191:0] weight_wr_data,

    // One signed INT32 bias per filter, written on engine_clk.
    output logic bias_wr_en,
    output logic [4:0] bias_addr,
    output logic signed [31:0] bias_data,

    // Input row writer (engine_clk)
    input  logic row_ready, tile_inputs_ready,
    output logic row_valid, row_last,
    output logic [4:0] row_bytes,
    output logic [127:0] row_data
);
    typedef enum logic [3:0] {
        IDLE, LOAD_WEIGHT, LOAD_INPUT, WRITE_TILE,
        ACK_WEIGHT, ACK_INPUT, ACK_WRITE, START_BIAS, LOAD_BIAS, START_WEIGHT, START_INPUT
    } state_t;
    state_t state;

    // Publish the complete descriptor with the registered request. Its payload stays
    // unchanged until the transfer (including the bias follow-up) is acknowledged.
    typedef struct packed {
        logic [26:0] base_byte, bias_base_byte;
        logic [27:0] byte_count;
        logic [10:0] extra_rows;
        logic [26:0] plane_stride_bytes;
    } read_descriptor_t;
    (* KEEP = "TRUE" *) read_descriptor_t read_desc_src, read_desc_ui;
    logic [1:0] read_request;
    always_ff @(posedge engine_clk) begin
        if (engine_rst) read_request <= 0;
        else begin
            read_request <= {load_weight, load_input};
            if ((load_weight && !read_request[1]) || (load_input && !read_request[0]))
                read_desc_src <= {base_byte, bias_base_byte, byte_count, extra_rows, plane_stride_bytes};
        end
    end

    // clk is MIG ui_clk. The source holds each request until completion.
    (* ASYNC_REG = "TRUE" *) logic [2:0] req_meta, req_sync;
    always_ff @(posedge clk) begin
        if (rst) begin
            req_meta <= 0;
            req_sync <= 0;
        end else begin
            req_meta <= {read_request, write_tile};
            req_sync <= req_meta;
        end
    end

    wire bias_start = state == START_BIAS;
    wire read_start = !rst && (bias_start || state == START_WEIGHT || state == START_INPUT);
    wire read_done;
    MIG_Read_Engine ddr_reader (
        .ui_clk(clk), .start(read_start), .is_weight(state == START_WEIGHT), .is_bias(bias_start),
        .base_byte(bias_start ? read_desc_ui.bias_base_byte : read_desc_ui.base_byte),
        .byte_count(bias_start ? 28'd96 : read_desc_ui.byte_count),
        .extra_rows(read_desc_ui.extra_rows), .plane_stride_bytes(read_desc_ui.plane_stride_bytes),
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
                    if (|req_sync[2:1]) begin
                        read_desc_ui <= read_desc_src;
                        state <= req_sync[2] ? START_WEIGHT : START_INPUT;
                    end
                    else if (req_sync[0]) state <= WRITE_TILE;
                end
                START_WEIGHT: state <= LOAD_WEIGHT;
                START_INPUT: state <= LOAD_INPUT;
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
