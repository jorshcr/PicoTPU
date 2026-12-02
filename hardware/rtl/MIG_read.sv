`timescale 1ns / 1ps

module MIG_read (

    input  logic ui_clk, rst,
    input  logic engine_clk, engine_rst,

    // Top Level Inputs/Outputs to other Control
    // Read descriptor from TransferEngine
    input  logic [26:0] base_byte,  // 16-byte aligned DDR byte address
    input  logic [27:0] byte_count, // Positive byte count
    input  logic is_weight,

    // TransferEngine request and completion (ui_clk)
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
    output logic [63:0] weight_wr_data,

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
    logic weight_latched, issue_enable;
    logic [27:0] issue_bytes, return_bytes;
    logic [3:0] outstanding;
    logic fifo_busy, fifo_near_full, fifo_empty, fifo_rd_busy, fifo_pop;
    logic [134:0] fifo_out;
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
                    issue_bytes <= byte_count;
                    return_bytes <= byte_count;
                    weight_latched <= is_weight;
                    committed_before <= commit_sync;
                    state <= READ_DATA;
                end
                READ_DATA: begin
                    // Hold a presented command stable until accepted. Leave
                    // 16 FIFO slots in reserve for <=8 in-flight responses.
                    if (!issue_enable || issued)
                        issue_enable <= init_calib_complete && !fifo_busy &&
                            !fifo_near_full && outstanding < 7 &&
                            issue_bytes > (issued ? 28'd16 : 28'd0);
                    if (issued) begin
                        app_addr <= app_addr + 27'd8;
                        issue_bytes <= issue_bytes > 16 ? issue_bytes - 16 : 0;
                    end
                    case ({issued, returned})
                        2'b10: outstanding <= outstanding + 1'b1;
                        2'b01: outstanding <= outstanding - 1'b1;
                        default: ;
                    endcase
                    if (returned) begin
                        return_bytes <= return_bytes > 16 ? return_bytes - 16 : 0;
                        if (return_bytes <= 16) state <= WAIT_COMMIT;
                    end
                end
                WAIT_COMMIT: if (commit_sync != committed_before) begin
                    done <= 1;
                    state <= IDLE;
                end
            endcase
        end
    end

    // Metadata travels with the data across clocks: destination, last, length.
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("distributed"), .FIFO_WRITE_DEPTH(32),
        .WRITE_DATA_WIDTH(135), .READ_DATA_WIDTH(135),
        .READ_MODE("fwft"), .FIFO_READ_LATENCY(0),
        .PROG_FULL_THRESH(16), .USE_ADV_FEATURES("0002"),
        .CDC_SYNC_STAGES(2)
    ) read_fifo (
        .rst(rst), .wr_clk(ui_clk), .rd_clk(engine_clk),
        .din({weight_latched, return_bytes <= 16, valid_bytes, app_rd_data}),
        .wr_en(returned), .prog_full(fifo_near_full), .wr_rst_busy(fifo_busy),
        .rd_en(fifo_pop), .dout(fifo_out), .empty(fifo_empty),
        .rd_rst_busy(fifo_rd_busy), .sleep(1'b0),
        .injectsbiterr(1'b0), .injectdbiterr(1'b0)
    );

    logic upper_half, waiting_for_rows;
    wire available = !engine_rst && !fifo_rd_busy && !fifo_empty && !waiting_for_rows;
    assign row_data = fifo_out[127:0];
    assign row_bytes = fifo_out[132:128];
    assign row_last = fifo_out[133];
    assign row_valid = available && !fifo_out[134];
    assign weight_wr_en = available && fifo_out[134];
    assign weight_wr_data = upper_half ? row_data[127:64] : row_data[63:0];
    assign fifo_pop = (row_valid && row_ready) ||
                      (weight_wr_en && (upper_half || row_bytes <= 8));

    // Weight transfers contain whole 64-bit words and start at BRAM word 0.
    // Row writer holds tile_inputs_ready high once this tile can feed PRIME.
    always_ff @(posedge engine_clk) begin
        if (engine_rst) begin
            upper_half <= 0;
            weight_wr_addr <= 0;
            waiting_for_rows <= 0;
            commit_toggle <= 0;
        end else begin
            if (weight_wr_en) begin
                upper_half <= !fifo_pop;
                weight_wr_addr <= weight_wr_addr + 1'b1;
                if (fifo_pop && row_last) begin
                    weight_wr_addr <= 0;
                    commit_toggle <= !commit_toggle;
                end
            end
            if (fifo_pop && row_valid && row_last) waiting_for_rows <= 1;
            if (waiting_for_rows && tile_inputs_ready) begin
                waiting_for_rows <= 0;
                commit_toggle <= !commit_toggle;
            end
        end
    end
endmodule
