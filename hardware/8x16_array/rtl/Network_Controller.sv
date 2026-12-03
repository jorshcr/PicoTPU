`timescale 1ns / 1ps

// Network_Controller (controller A): runs the network one layer table row at a time.
// The table is a $readmemh ROM (TABLE_FILE, NUM_STEPS rows of 160 bits, written by
// software/golden/export_ddr.py). For each row it latches the row, starts ConvLayerTop
// (type 0) or PoolEngine (type 1) with the row's config, waits for layer_done, waits for the
// DDR adapter to go idle so the step's output is in memory, pulses step_done, acks the
// engine and moves to the next row.
// Inputs: net_start, engine done/error, mem_idle from MemPort64ToMig.
// Outputs: per-engine config and start/ack, net_done (also high on error), net_error with
// error_step holding the failing row index, step_index and step_done for status.
// Timing: 4 clocks per step plus the engine run time and the DDR drain.

module Network_Controller #(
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
    output logic step_done,       // one clock per finished step, its output is in DDR

    // DDR adapter has no command pending and no read outstanding
    input  logic mem_idle,

    //-------------------------------------------//

    // Config shared by both engines, from the latched row
    output logic [8:0] x_in, y_in,
    output logic [10:0] d_in, d_out,
    output logic k3,
    output logic [3:0] shift,
    output logic act,
    output logic [1:0] pool_stride,
    output logic [23:0] in_base, out_base, w_base, b_base,

    // Conv layer handshake (ConvLayerTop)
    output logic conv_start, conv_ack,
    input  logic conv_done, conv_error,

    // Pool handshake (PoolEngine)
    output logic pool_start, pool_ack,
    input  logic pool_done, pool_error
);
    typedef enum logic [3:0] {
        IDLE, LOAD_ROW, START_STEP, WAIT_STEP, DRAIN_MEM, ACK_STEP, DONE, ERROR
    } state_t;
    state_t state;

    logic [159:0] table_rom [0:NUM_STEPS-1];
    initial $readmemh(TABLE_FILE, table_rom);

    logic [159:0] row_latched;
    logic [4:0] step;
    logic step_error_latched;
    wire [4:0] last_step = 5'(NUM_STEPS - 1);

    // Row fields, MSB first as documented in export_ddr.py (bits 159:145 unused)
    wire row_is_pool = row_latched[144];
    wire [8:0] row_h = row_latched[143:135];
    wire [8:0] row_w = row_latched[134:126];
    wire [10:0] row_cin = row_latched[125:115];
    wire [10:0] row_cout = row_latched[114:104];
    wire row_k3 = row_latched[103];
    wire [3:0] row_shift = row_latched[102:99];
    wire row_act = row_latched[98];
    wire [1:0] row_pool_stride = row_latched[97:96];
    wire [23:0] row_in_base = row_latched[95:72];
    wire [23:0] row_out_base = row_latched[71:48];
    wire [23:0] row_w_base = row_latched[47:24];
    wire [23:0] row_b_base = row_latched[23:0];

    wire engine_done = row_is_pool ? pool_done : conv_done;
    wire engine_error = row_is_pool ? pool_error : conv_error;

    // Output Function Logic Based on States
    assign y_in = row_h;
    assign x_in = row_w;
    assign d_in = row_cin;
    assign d_out = row_cout;
    assign k3 = row_k3;
    assign shift = row_shift;
    assign act = row_act;
    assign pool_stride = row_pool_stride;
    assign in_base = row_in_base;
    assign out_base = row_out_base;
    assign w_base = row_w_base;
    assign b_base = row_b_base;
    assign conv_start = (state == START_STEP) && !row_is_pool;
    assign pool_start = (state == START_STEP) && row_is_pool;
    assign conv_ack = (state == ACK_STEP) && !row_is_pool;
    assign pool_ack = (state == ACK_STEP) && row_is_pool;
    assign step_done = (state == ACK_STEP);
    assign step_index = step;
    assign net_done = (state == DONE) || (state == ERROR);
    assign net_error = (state == ERROR);
    assign error_step = step;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            row_latched <= 0;
            step <= 0;
            step_error_latched <= 0;
        end else begin
            case (state)
                IDLE, DONE, ERROR: begin
                    // data path, a finished network holds its status until the next start
                    if (net_start) begin
                        step <= 0;
                        step_error_latched <= 0;
                    end

                    // state transitions
                    if (net_start) state <= LOAD_ROW;
                end
                LOAD_ROW: begin
                    // data path, one-clock ROM read, config valid from START_STEP on
                    row_latched <= table_rom[step];

                    // state transitions
                    state <= START_STEP;
                end
                START_STEP: begin
                    // state transitions, the engine latches the config with its start pulse
                    state <= WAIT_STEP;
                end
                WAIT_STEP: begin
                    // data path
                    if (engine_done) step_error_latched <= engine_error;

                    // state transitions
                    if (engine_done) state <= DRAIN_MEM;
                end
                DRAIN_MEM: begin
                    // state transitions, the step's last writes have reached DDR
                    if (mem_idle) state <= ACK_STEP;
                end
                ACK_STEP: begin
                    // data path, the engine sees its ack this clock and returns to IDLE
                    if (!step_error_latched && step != last_step) step <= step + 1'b1;

                    // state transitions
                    if (step_error_latched) state <= ERROR;
                    else if (step == last_step) state <= DONE;
                    else state <= LOAD_ROW;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
