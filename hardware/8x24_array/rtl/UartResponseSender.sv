`timescale 1ns / 1ps

// UartResponseSender: sends one response frame to UartTx for UartDdrBridge.
// Response: 0x5A, command, code (0x06 ACK, 0x15 NAK), up to 5 extra bytes, then for a READ
// ACK the data words (8 bytes each, little endian, taken from the read FIFO as they arrive),
// then a checksum = sum of every byte after 0x5A, mod 256.
// Inputs: send_start (one clock) with the fields, latched; read FIFO head and empty flag.
// Outputs: busy until the checksum byte has been accepted by UartTx; fifo_pop.
// Timing: one byte per UartTx byte time; data bytes wait for the FIFO.

module UartResponseSender (
    input  logic clk, rst,

    // Response fields from UartDdrBridge
    input  logic send_start,
    input  logic [7:0] rsp_cmd,
    input  logic [7:0] rsp_code,
    input  logic [39:0] rsp_extra,        // extra byte i in bits [8i+7:8i]
    input  logic [2:0] rsp_extra_count,   // 0..5
    input  logic [15:0] rsp_words,        // data words to send (READ ACK), else 0
    output logic busy,

    // Read data FIFO (show-ahead)
    input  logic [63:0] fifo_data,
    input  logic fifo_empty,
    output logic fifo_pop,

    //-------------------------------------------//

    // To UartTx
    output logic [7:0] tx_data,
    output logic tx_valid,
    input  logic tx_ready
);
    localparam logic [7:0] SYNC = 8'h5A;

    typedef enum logic [2:0] {
        IDLE, SEND_SYNC, SEND_CMD, SEND_CODE, SEND_EXTRA, LOAD_WORD, SEND_DATA, SEND_SUM
    } state_t;
    state_t state;

    logic [7:0] cmd_latched, code_latched;
    logic [39:0] extra_latched;
    logic [2:0] extra_count_latched, extra_index;
    logic [15:0] words_left;
    logic [63:0] word;
    logic [2:0] byte_index;
    logic [7:0] checksum;

    wire tx_accept = tx_valid && tx_ready;

    // Output Function Logic Based on States
    assign busy = (state != IDLE);
    assign fifo_pop = (state == LOAD_WORD) && !fifo_empty;
    assign tx_valid = (state == SEND_SYNC) || (state == SEND_CMD) || (state == SEND_CODE) ||
                      (state == SEND_EXTRA) || (state == SEND_DATA) || (state == SEND_SUM);
    always_comb begin
        case (state)
            SEND_SYNC: tx_data = SYNC;
            SEND_CMD: tx_data = cmd_latched;
            SEND_CODE: tx_data = code_latched;
            SEND_EXTRA: tx_data = extra_latched[8*extra_index +: 8];
            SEND_DATA: tx_data = word[8*byte_index +: 8];
            default: tx_data = checksum;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            cmd_latched <= 0;
            code_latched <= 0;
            extra_latched <= 0;
            extra_count_latched <= 0;
            extra_index <= 0;
            words_left <= 0;
            word <= 0;
            byte_index <= 0;
            checksum <= 0;
        end else begin
            // Every byte after the sync byte, except the checksum itself, is summed
            if (tx_accept && state != SEND_SYNC && state != SEND_SUM) checksum <= checksum + tx_data;
            case (state)
                IDLE: begin
                    // data path
                    if (send_start) begin
                        cmd_latched <= rsp_cmd;
                        code_latched <= rsp_code;
                        extra_latched <= rsp_extra;
                        extra_count_latched <= rsp_extra_count;
                        words_left <= rsp_words;
                    end
                    checksum <= 0;
                    extra_index <= 0;

                    // state transitions
                    if (send_start) state <= SEND_SYNC;
                end
                SEND_SYNC: begin
                    if (tx_accept) state <= SEND_CMD;
                end
                SEND_CMD: begin
                    if (tx_accept) state <= SEND_CODE;
                end
                SEND_CODE: begin
                    // state transitions
                    if (tx_accept) begin
                        if (extra_count_latched != 0) state <= SEND_EXTRA;
                        else if (words_left != 0) state <= LOAD_WORD;
                        else state <= SEND_SUM;
                    end
                end
                SEND_EXTRA: begin
                    // data path
                    if (tx_accept) extra_index <= extra_index + 1'b1;

                    // state transitions
                    if (tx_accept && extra_index == extra_count_latched - 1'b1) begin
                        if (words_left != 0) state <= LOAD_WORD;
                        else state <= SEND_SUM;
                    end
                end
                LOAD_WORD: begin
                    // data path, the next read response word
                    word <= fifo_data;
                    byte_index <= 0;

                    // state transitions
                    if (!fifo_empty) state <= SEND_DATA;
                end
                SEND_DATA: begin
                    // data path
                    if (tx_accept) byte_index <= byte_index + 1'b1;
                    if (tx_accept && byte_index == 3'd7) words_left <= words_left - 1'b1;

                    // state transitions
                    if (tx_accept && byte_index == 3'd7) begin
                        if (words_left == 16'd1) state <= SEND_SUM;
                        else state <= LOAD_WORD;
                    end
                end
                SEND_SUM: begin
                    if (tx_accept) state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
