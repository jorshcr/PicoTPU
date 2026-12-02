`timescale 1ns / 1ps

module MIG_Read_Engine (

    input  logic ui_clk, rst,
    input  logic engine_clk, engine_rst,

    // Top Level Inputs/Outputs to other Control
    // Read descriptor from Layer_Memory_Interface
    input  logic [26:0] base_byte,  // 16-byte aligned DDR byte address
    input  logic [27:0] byte_count, // Positive byte count
    // Input batch: byte_count per channel-row, distance between channel planes.
    // Zero extra rows is the original single-row transfer.
    input logic [10:0] extra_rows,
    input logic [26:0] plane_stride_bytes,
    input  logic is_weight, is_bias,

    // Layer_Memory_Interface request and completion (ui_clk)
    input  logic start,
    output logic done,

    //-------------------------------------------//

    // Read Datapath Control Signals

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
    // Both clocks run continuously. Assert both domain resets together and
    // reset MIG too when aborting reads. Pulse start for one ui_clk.
    typedef enum logic [1:0] {IDLE, READ_DATA, WAIT_COMMIT} state_t;
    state_t state;
    logic bias_latched, weight_latched, issue_enable;
    logic [27:0] issue_bytes, return_bytes;
    logic [10:0] issue_extra, return_extra;
    logic [27:0] row_size;
    logic [26:0] issue_row_base, plane_step;
    wire final_response = return_bytes <= 16 && return_extra == 0;
    logic [3:0] outstanding;
    logic fifo_busy, fifo_near_full, fifo_empty, fifo_rd_busy, fifo_pop;
    logic [136:0] fifo_out;
    logic commit_toggle, committed_before;
    (* ASYNC_REG = "TRUE" *) logic commit_meta, commit_sync;
    wire issued = app_en && app_rdy;
    wire returned = state == READ_DATA && app_rd_data_valid;
    wire [4:0] valid_bytes = return_bytes >= 16 ? 5'd16 : return_bytes[4:0];

    assign app_cmd = 3'b001;
    assign app_en = issue_enable;

    always_ff @(posedge ui_clk) begin
        if (rst) begin
            state <= IDLE;
            issue_enable <= 0;
            outstanding <= 0;
            commit_meta <= 0;
            commit_sync <= 0;
            done <= 0;
        end else begin
            commit_meta <= commit_toggle;
            commit_sync <= commit_meta;
            done <= 0;
            case (state)
                IDLE: if (start) begin
                    app_addr <= {1'b0, base_byte[26:1]}; // x16 MIG word address
                    if (!is_weight && !is_bias && extra_rows != 0) begin
                        issue_extra <= extra_rows;
                        return_extra <= extra_rows;
                    end else begin
                        issue_extra <= 0;
                        return_extra <= 0;
                    end
                    row_size <= byte_count;
                    issue_row_base <= base_byte >> 1;
                    plane_step <= plane_stride_bytes >> 1;
                    issue_bytes <= byte_count;
                    return_bytes <= byte_count;
                    weight_latched <= is_weight;
                    bias_latched <= is_bias;
                    committed_before <= commit_sync;
                    state <= READ_DATA;
                end
                READ_DATA: begin
                    // Hold a presented command stable until accepted. Leave
                    // 16 FIFO slots in reserve for <=8 in-flight responses.
                    if (!issue_enable || issued)
                        issue_enable <= init_calib_complete && !fifo_busy &&
                            !fifo_near_full && outstanding < 7 &&
                            (issue_extra != 0 || issue_bytes > (issued ? 28'd16 : 28'd0));
                    if (issued) begin
                        if (issue_bytes <= 16 && issue_extra != 0) begin
                            // Begin the next channel without waiting for returned data.
                            issue_extra <= issue_extra - 1'b1;
                            issue_row_base <= issue_row_base + plane_step;
                            app_addr <= issue_row_base + plane_step;
                            issue_bytes <= row_size;
                        end else begin
                            app_addr <= app_addr + 27'd8;
                            issue_bytes <= issue_bytes > 16 ? issue_bytes - 16 : 0;
                        end
                    end
                    case ({issued, returned})
                        2'b10: outstanding <= outstanding + 1'b1;
                        2'b01: outstanding <= outstanding - 1'b1;
                        default: ;
                    endcase
                    if (returned) begin
                        return_bytes <= return_bytes > 16 ? return_bytes - 16 : 0;
                        if (final_response) state <= WAIT_COMMIT;
                        else if (return_bytes <= 16) begin
                            return_extra <= return_extra - 1'b1;
                            return_bytes <= row_size;
                        end
                    end
                end
                WAIT_COMMIT: if (commit_sync != committed_before) begin
                    done <= 1;
                    state <= IDLE;
                end
            endcase
        end
    end

    // FIFO metadata preserves destination, byte count, row end and batch end.
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("distributed"), .FIFO_WRITE_DEPTH(32),
        .WRITE_DATA_WIDTH(137), .READ_DATA_WIDTH(137),
        .READ_MODE("fwft"), .FIFO_READ_LATENCY(0),
        .PROG_FULL_THRESH(16), .USE_ADV_FEATURES("0002"),
        .CDC_SYNC_STAGES(2)
    ) read_fifo (
        .rst(rst), .wr_clk(ui_clk), .rd_clk(engine_clk),
        .din({final_response, bias_latched, weight_latched, return_bytes <= 16, valid_bytes, app_rd_data}),
        .wr_en(returned), .prog_full(fifo_near_full), .wr_rst_busy(fifo_busy),
        .rd_en(fifo_pop), .dout(fifo_out), .empty(fifo_empty),
        .rd_rst_busy(fifo_rd_busy), .sleep(1'b0),
        .injectsbiterr(1'b0), .injectdbiterr(1'b0)
    );

    logic waiting_for_rows;
    wire batch_last = fifo_out[136];
    wire available = !engine_rst && !fifo_rd_busy && !fifo_empty && !waiting_for_rows;
    assign row_data = fifo_out[127:0];
    assign row_bytes = fifo_out[132:128];
    assign row_last = fifo_out[133];
    assign row_valid = available && !fifo_out[135] && !fifo_out[134];
    // Three MIG beats carry two 24-byte vectors. For odd K the last
    // vector finishes on JOIN_LOW; its eight padding bytes are discarded.
    typedef enum logic [1:0] {SAVE_BEAT, JOIN_LOW, JOIN_HIGH} weight_phase_t;
    weight_phase_t weight_phase;
    logic [127:0] weight_carry;
    wire weight_beat = available && fifo_out[134];
    assign weight_wr_en = weight_beat && weight_phase != SAVE_BEAT;
    assign weight_wr_data = weight_phase == JOIN_LOW
                          ? {row_data[63:0], weight_carry}
                          : {row_data, weight_carry[63:0]};
    always_ff @(posedge engine_clk) begin
        if (engine_rst) weight_phase <= SAVE_BEAT;
        else if (weight_beat) begin
            case (weight_phase)
                SAVE_BEAT: begin
                    weight_carry <= row_data;
                    weight_phase <= JOIN_LOW;
                end
                JOIN_LOW: begin
                    weight_carry[63:0] <= row_data[127:64];
                    weight_phase <= row_last ? SAVE_BEAT : JOIN_HIGH;
                end
                JOIN_HIGH: weight_phase <= SAVE_BEAT;
            endcase
        end
    end
    assign bias_wr_en = available && fifo_out[135];
    assign bias_data = row_data[32*bias_addr[1:0] +: 32];
    assign fifo_pop = (bias_wr_en && bias_addr[1:0] == 3) || (row_valid && row_ready) ||
                      weight_beat;

    // Weight transfers contain whole 192-bit words and start at BRAM word 0.
    // Row writer holds tile_inputs_ready high once this tile can feed PRIME.
    always_ff @(posedge engine_clk) begin
        if (engine_rst) begin
            bias_addr <= 0;

            weight_wr_addr <= 0;
            waiting_for_rows <= 0;
            commit_toggle <= 0;
        end else begin
            if (bias_wr_en) begin
                bias_addr <= row_last && fifo_pop ? 0 : bias_addr + 1'b1;
                if (fifo_pop && row_last) commit_toggle <= !commit_toggle;
            end
            if (weight_wr_en) begin

                weight_wr_addr <= weight_wr_addr + 1'b1;
                if (fifo_pop && row_last) begin
                    weight_wr_addr <= 0;
                    commit_toggle <= !commit_toggle;
                end
            end
            if (fifo_pop && row_valid && batch_last) waiting_for_rows <= 1;
            if (waiting_for_rows && tile_inputs_ready) begin
                waiting_for_rows <= 0;
                commit_toggle <= !commit_toggle;
            end
        end
    end
endmodule
