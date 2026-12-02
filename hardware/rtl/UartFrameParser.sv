`timescale 1ns / 1ps

// UartFrameParser: turns received bytes into command frames for UartDdrBridge.
// Frame: 0xA5, command, address (3 bytes), word count (2 bytes), payload (WRITE only,
// count x 8 bytes), checksum = sum of every byte after 0xA5, mod 256. Multi-byte fields and
// payload words are little endian.
// WRITE payload words go to the bridge's write buffer (buf_we, buf_addr, buf_data) as they
// arrive; the bridge copies them to DDR only for a frame with frame_ok.
// Inputs: rx bytes and framing errors from UartRx.
// Outputs: frame_valid (one clock) with the frame's command, address, count, frame_ok and
// nak_reason (1 checksum, 2 bad count, 3 unknown command); frame_dropped (one clock) when a
// framing error or a gap of TIMEOUT_CLKS clocks inside a frame abandons it.
// Count rules: WRITE 1..512 (payload of other counts is consumed but not stored), READ 1..65535.
// Timing: frame_valid the clock after the checksum byte.

module UartFrameParser #(
    parameter int TIMEOUT_CLKS = 16777216
) (
    input  logic clk, rst,

    // Bytes from UartRx
    input  logic [7:0] rx_data,
    input  logic rx_valid,
    input  logic rx_framing_error,

    // Parsed frame, to UartDdrBridge
    output logic frame_valid,
    output logic [7:0] frame_cmd,
    output logic [23:0] frame_addr,
    output logic [15:0] frame_count,
    output logic frame_ok,
    output logic [7:0] nak_reason,
    output logic frame_dropped,

    //-------------------------------------------//

    // Write buffer port
    output logic buf_we,
    output logic [8:0] buf_addr,
    output logic [63:0] buf_data
);
    localparam logic [7:0] SYNC = 8'hA5;
    // Commands 0x01 PING, 0x02 WRITE, 0x03 READ, 0x04 START, 0x05 STATUS
    localparam logic [7:0] CMD_PING = 8'h01, CMD_WRITE = 8'h02, CMD_READ = 8'h03;
    localparam logic [7:0] CMD_STATUS = 8'h05;
    localparam logic [7:0] NAK_CHECKSUM = 8'd1, NAK_COUNT = 8'd2, NAK_COMMAND = 8'd3;

    typedef enum logic [1:0] {WAIT_SYNC, HEADER, PAYLOAD, CHECKSUM} state_t;
    state_t state;

    logic [2:0] header_index;      // 0 command, 1..3 address, 4..5 count
    logic [7:0] checksum;
    logic [18:0] payload_left;     // payload bytes still to come
    logic [2:0] byte_in_word;
    logic [55:0] word_low;         // first 7 bytes of the payload word being assembled
    logic [9:0] word_index;
    logic [24:0] idle_count;

    wire cmd_known = (frame_cmd >= CMD_PING) && (frame_cmd <= CMD_STATUS);
    wire write_count_ok = (frame_count != 0) && (frame_count <= 16'd512);
    wire count_ok = (frame_cmd == CMD_WRITE) ? write_count_ok :
                    (frame_cmd != CMD_READ) || (frame_count != 0);
    wire timed_out = (state != WAIT_SYNC) && (idle_count == 25'(TIMEOUT_CLKS));

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= WAIT_SYNC;
            header_index <= 0;
            checksum <= 0;
            payload_left <= 0;
            byte_in_word <= 0;
            word_low <= 0;
            word_index <= 0;
            idle_count <= 0;
            frame_valid <= 0;
            frame_cmd <= 0;
            frame_addr <= 0;
            frame_count <= 0;
            frame_ok <= 0;
            nak_reason <= 0;
            frame_dropped <= 0;
            buf_we <= 0;
            buf_addr <= 0;
            buf_data <= 0;
        end else begin
            frame_valid <= 0;
            frame_dropped <= 0;
            buf_we <= 0;
            // Gap counter inside a frame, restarted by every byte
            if (rx_valid || state == WAIT_SYNC) idle_count <= 0;
            else if (!timed_out) idle_count <= idle_count + 1'b1;

            if (rx_framing_error || timed_out) begin
                // Abandon the frame; the host sees no response and retries
                frame_dropped <= (state != WAIT_SYNC);
                state <= WAIT_SYNC;
            end else if (rx_valid) begin
                case (state)
                    WAIT_SYNC: begin
                        // data path
                        checksum <= 0;
                        header_index <= 0;

                        // state transitions, anything but the sync byte is ignored
                        if (rx_data == SYNC) state <= HEADER;
                    end
                    HEADER: begin
                        // data path
                        checksum <= checksum + rx_data;
                        header_index <= header_index + 1'b1;
                        case (header_index)
                            3'd0: frame_cmd <= rx_data;
                            3'd1: frame_addr[7:0] <= rx_data;
                            3'd2: frame_addr[15:8] <= rx_data;
                            3'd3: frame_addr[23:16] <= rx_data;
                            3'd4: frame_count[7:0] <= rx_data;
                            default: frame_count[15:8] <= rx_data;
                        endcase
                        // count x 8 payload bytes, valid once the last count byte arrives
                        payload_left <= {rx_data, frame_count[7:0], 3'b000};
                        byte_in_word <= 0;
                        word_index <= 0;

                        // state transitions, only WRITE has a payload
                        if (header_index == 3'd5) begin
                            if (frame_cmd == CMD_WRITE && {rx_data, frame_count[7:0]} != 0) state <= PAYLOAD;
                            else state <= CHECKSUM;
                        end
                    end
                    PAYLOAD: begin
                        // data path, every 8th byte completes a little-endian word
                        checksum <= checksum + rx_data;
                        payload_left <= payload_left - 1'b1;
                        byte_in_word <= byte_in_word + 1'b1;
                        word_low <= {rx_data, word_low[55:8]};
                        if (byte_in_word == 3'd7) begin
                            buf_we <= write_count_ok;
                            buf_addr <= word_index[8:0];
                            buf_data <= {rx_data, word_low};
                            word_index <= word_index + 1'b1;
                        end

                        // state transitions
                        if (payload_left == 19'd1) state <= CHECKSUM;
                    end
                    CHECKSUM: begin
                        // data path
                        frame_valid <= 1;
                        frame_ok <= (checksum == rx_data) && count_ok && cmd_known;
                        if (checksum != rx_data) nak_reason <= NAK_CHECKSUM;
                        else if (!cmd_known) nak_reason <= NAK_COMMAND;
                        else if (!count_ok) nak_reason <= NAK_COUNT;
                        else nak_reason <= 0;

                        // state transitions
                        state <= WAIT_SYNC;
                    end
                    default: state <= WAIT_SYNC;
                endcase
            end
        end
    end

endmodule
