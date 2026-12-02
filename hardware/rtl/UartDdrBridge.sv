`timescale 1ns / 1ps

// UartDdrBridge: PC to DDR link over the USB-UART, one 8-byte-word memory port (MemArbiter
// port 2), everything on ui_clk.
// Frame from the PC (UartFrameParser): 0xA5, cmd, addr[23:0], count[15:0], payload, checksum.
// Commands: 0x01 PING, 0x02 WRITE (1..512 words), 0x03 READ (1..65535 words), 0x04 START,
// 0x05 STATUS. Response (UartResponseSender): 0x5A, cmd, 0x06 ACK or 0x15 NAK, extra bytes,
// data, checksum. PING ACK extra: "YOLO" then version 0x01. STATUS ACK extra: status_in.
// NAK extra: reason (1 checksum, 2 bad count, 3 unknown command).
// WRITE payload is held in a 512-word buffer and copied to DDR only after a good checksum:
// a NAK means nothing was written. The ACK follows the last accepted write request.
// READ data is streamed: reads are issued while earlier words are sent, with reads in flight
// limited to the free space of a 32-word FIFO (and to 15), so responses are never blocked.
// START pulses start_pulse for one clock, with start_mode = the low byte of the frame's address
// field (SystemController's command mode; designs without modes ignore it). The host sends the next frame only after the
// response to the previous one.
// Timing: UART-bound, 10 * CLKS_PER_BIT clocks per byte in each direction.

module UartDdrBridge #(
    parameter int CLKS_PER_BIT = 27,
    parameter int TIMEOUT_CLKS = 16777216
) (
    input  logic clk, rst,

    // USB-UART pins (FPGA side)
    input  logic uart_rx_pin,
    output logic uart_tx_pin,

    // System interface
    input  logic [7:0] status_in,
    output logic start_pulse,
    output logic [7:0] start_mode,     // START frame's address bits 7:0, valid with start_pulse

    // Activity for LEDs and the display
    output logic rx_byte,              // one clock per received byte
    output logic tx_active,            // a response byte is on the wire
    output logic [15:0] frames_received,
    output logic last_nak,             // the most recent response was a NAK
    output logic frame_lost,           // one clock when a partial frame is abandoned

    //-------------------------------------------//

    // Memory port, 8-byte words
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready,
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata
);
    localparam logic [7:0] CMD_PING = 8'h01, CMD_WRITE = 8'h02, CMD_READ = 8'h03;
    localparam logic [7:0] CMD_START = 8'h04, CMD_STATUS = 8'h05;
    localparam logic [7:0] ACK = 8'h06, NAK = 8'h15;
    localparam logic [39:0] PING_REPLY = {8'h01, 8'h4F, 8'h4C, 8'h4F, 8'h59};   // "YOLO", version 1

    typedef enum logic [2:0] {
        IDLE, WRITE_FETCH, WRITE_WORD, START_READ, READ_WORDS, RESPOND, WAIT_SENDER
    } state_t;
    state_t state;

    // UART bytes and parsed frames
    logic [7:0] rx_data, tx_data;
    logic rx_valid, rx_framing_error, tx_valid, tx_ready;
    logic frame_valid, frame_ok, frame_dropped;
    logic [7:0] frame_cmd, nak_reason;
    logic [23:0] frame_addr;
    logic [15:0] frame_count;

    // WRITE payload buffer, one BRAM: written by the parser, read here with one clock latency
    logic [63:0] write_buffer [0:511];
    logic buf_we;
    logic [8:0] buf_addr, buf_rd_addr;
    logic [63:0] buf_data, buf_rd_data;

    // Executor registers
    logic [7:0] cmd_latched, reason_latched, status_latched;
    logic [23:0] addr_latched;
    logic [15:0] count_latched, word_index;
    logic ok_latched;
    logic [3:0] reads_in_flight;

    // Read response FIFO and response sender
    logic [63:0] fifo_data;
    logic fifo_empty, fifo_pop, sender_busy;
    logic [5:0] fifo_count;
    logic [7:0] rsp_code;
    logic [39:0] rsp_extra;
    logic [2:0] rsp_extra_count;

    wire read_accepted = m_req_valid && m_req_ready && !m_req_we;
    // A read may issue only if its response has a FIFO slot waiting for it
    wire can_read = (reads_in_flight != 4'd15) &&
                    ({2'b00, reads_in_flight} + fifo_count < 6'd32);

    always_ff @(posedge clk) begin
        if (buf_we) write_buffer[buf_addr] <= buf_data;
        buf_rd_data <= write_buffer[buf_rd_addr];
    end
    assign buf_rd_addr = word_index[8:0];

    // Output Function Logic Based on States
    assign m_req_valid = (state == WRITE_WORD) ||
                         ((state == READ_WORDS) && word_index != count_latched && can_read);
    assign m_req_we = (state == WRITE_WORD);
    assign m_req_addr = addr_latched + {8'b0, word_index};
    assign m_req_wdata = buf_rd_data;
    assign start_pulse = (state == RESPOND) && ok_latched && (cmd_latched == CMD_START);
    assign start_mode = addr_latched[7:0];
    assign rx_byte = rx_valid;
    assign frame_lost = frame_dropped;
    assign tx_active = !tx_ready;
    assign rsp_code = ok_latched ? ACK : NAK;
    always_comb begin
        rsp_extra = 40'b0;
        rsp_extra_count = 3'd0;
        if (!ok_latched) begin
            rsp_extra = {32'b0, reason_latched};
            rsp_extra_count = 3'd1;
        end else if (cmd_latched == CMD_PING) begin
            rsp_extra = PING_REPLY;
            rsp_extra_count = 3'd5;
        end else if (cmd_latched == CMD_STATUS) begin
            rsp_extra = {32'b0, status_latched};
            rsp_extra_count = 3'd1;
        end
    end

    UartRx #(.CLKS_PER_BIT(CLKS_PER_BIT)) rx (
        .clk(clk), .rst(rst), .rx_pin(uart_rx_pin),
        .rx_data(rx_data), .rx_valid(rx_valid), .framing_error(rx_framing_error)
    );

    UartFrameParser #(.TIMEOUT_CLKS(TIMEOUT_CLKS)) parser (
        .clk(clk), .rst(rst),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_framing_error(rx_framing_error),
        .frame_valid(frame_valid), .frame_cmd(frame_cmd), .frame_addr(frame_addr),
        .frame_count(frame_count), .frame_ok(frame_ok), .nak_reason(nak_reason),
        .frame_dropped(frame_dropped),
        .buf_we(buf_we), .buf_addr(buf_addr), .buf_data(buf_data)
    );

    WordFifo32 read_fifo (
        .clk(clk), .rst(rst), .push(m_rsp_valid), .wr_data(m_rsp_rdata),
        .pop(fifo_pop), .rd_data(fifo_data), .empty(fifo_empty), .count(fifo_count)
    );

    UartResponseSender sender (
        .clk(clk), .rst(rst),
        .send_start((state == RESPOND) || (state == START_READ)),
        .rsp_cmd(cmd_latched), .rsp_code(rsp_code), .rsp_extra(rsp_extra),
        .rsp_extra_count(rsp_extra_count),
        .rsp_words((state == START_READ) ? count_latched : 16'd0),
        .busy(sender_busy),
        .fifo_data(fifo_data), .fifo_empty(fifo_empty), .fifo_pop(fifo_pop),
        .tx_data(tx_data), .tx_valid(tx_valid), .tx_ready(tx_ready)
    );

    UartTx #(.CLKS_PER_BIT(CLKS_PER_BIT)) tx (
        .clk(clk), .rst(rst), .tx_data(tx_data), .tx_valid(tx_valid),
        .tx_ready(tx_ready), .tx_pin(uart_tx_pin)
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            cmd_latched <= 0;
            reason_latched <= 0;
            status_latched <= 0;
            addr_latched <= 0;
            count_latched <= 0;
            word_index <= 0;
            ok_latched <= 0;
            reads_in_flight <= 0;
            frames_received <= 0;
            last_nak <= 0;
        end else begin
            // Reads in flight: +1 on an accepted read, -1 on each response
            if (read_accepted && !m_rsp_valid) reads_in_flight <= reads_in_flight + 1'b1;
            else if (!read_accepted && m_rsp_valid) reads_in_flight <= reads_in_flight - 1'b1;
            if (frame_valid) frames_received <= frames_received + 1'b1;
            case (state)
                IDLE: begin
                    // data path
                    if (frame_valid) begin
                        cmd_latched <= frame_cmd;
                        addr_latched <= frame_addr;
                        count_latched <= frame_count;
                        ok_latched <= frame_ok;
                        reason_latched <= nak_reason;
                        status_latched <= status_in;
                    end
                    word_index <= 0;

                    // state transitions
                    if (frame_valid) begin
                        if (frame_ok && frame_cmd == CMD_WRITE) state <= WRITE_FETCH;
                        else if (frame_ok && frame_cmd == CMD_READ) state <= START_READ;
                        else state <= RESPOND;
                    end
                end
                WRITE_FETCH: begin
                    // state transitions, buffer word word_index is valid next clock
                    state <= WRITE_WORD;
                end
                WRITE_WORD: begin
                    // data path
                    if (m_req_ready) word_index <= word_index + 1'b1;

                    // state transitions, ACK once every word has been accepted
                    if (m_req_ready && word_index == count_latched - 1'b1) state <= RESPOND;
                    else if (m_req_ready) state <= WRITE_FETCH;
                end
                START_READ: begin
                    // data path
                    last_nak <= 0;

                    // state transitions, the sender takes the header and waits for data
                    state <= READ_WORDS;
                end
                READ_WORDS: begin
                    // data path
                    if (read_accepted) word_index <= word_index + 1'b1;

                    // state transitions
                    if (word_index == count_latched) state <= WAIT_SENDER;
                end
                RESPOND: begin
                    // data path
                    last_nak <= !ok_latched;

                    // state transitions
                    state <= WAIT_SENDER;
                end
                WAIT_SENDER: begin
                    // state transitions, the response has left
                    if (!sender_busy) state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
