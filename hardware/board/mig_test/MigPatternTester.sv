`timescale 1ns / 1ps

// MigPatternTester: DDR2 bring-up traffic on one 8-byte-word memory port (MemArbiter port 0).
// Each pass: write the first 16 MB (2^21 words) with an address- and pass-dependent pattern,
// read it all back and compare, then 1024 read-after-write checks (a write immediately
// followed by a read of the same word, spread over the range, both 64-bit halves).
// Consecutive word addresses alternate between the low and high half of a 128-bit MIG word.
// Inputs: mem_idle (start only when no older traffic is in flight), memory port.
// Outputs: pass_count (passes finished), error_count (mismatched words, saturating).
// Timing: one request per clock when ready, at most 15 reads in flight; a pass is about
// 4.2M requests plus the read-after-write checks.

module MigPatternTester (
    input  logic clk, rst,
    input  logic mem_idle,

    // Results
    output logic [15:0] pass_count,
    output logic [15:0] error_count,

    //-------------------------------------------//

    // Memory port, 8-byte words
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready,
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata
);
    localparam logic [21:0] TEST_WORDS = 22'd2097152;   // 16 MB of 8-byte words
    localparam logic [10:0] RAW_CHECKS = 11'd1024;

    typedef enum logic [2:0] {
        IDLE, WRITE_ALL, READ_ALL, RAW_WRITE, RAW_READ, RAW_WAIT, PASS_DONE
    } state_t;
    state_t state;

    logic [21:0] req_addr, rsp_addr;   // next word to request, next word to be returned
    logic [3:0] reads_in_flight;
    logic [10:0] raw_index;
    logic [7:0] pass_tag;

    // Address-dependent patterns; the pass tag makes data left from an earlier pass fail
    function automatic logic [63:0] fill_pattern(input logic [23:0] a, input logic [7:0] tag);
        return {tag, 8'h5A, a, ~a};
    endfunction
    function automatic logic [63:0] raw_pattern(input logic [23:0] a, input logic [7:0] tag);
        return {~tag, 8'hC3, ~a, a};
    endfunction

    // Read-after-write samples spread over the range, odd and even words
    wire [23:0] raw_addr = {2'b00, raw_index[9:0], 11'b0} + {13'b0, raw_index};
    wire [23:0] fill_rsp_addr = {2'b00, rsp_addr};
    wire [63:0] expected = (state == RAW_WAIT) ? raw_pattern(raw_addr, pass_tag)
                                               : fill_pattern(fill_rsp_addr, pass_tag);
    wire can_read = (reads_in_flight != 4'd15);
    // Responses belong to this pass only while reading; older ones drain in IDLE
    wire checking = (state == READ_ALL) || (state == RAW_WAIT);
    wire rsp_checked = m_rsp_valid && checking;
    wire read_accepted = m_req_valid && m_req_ready && !m_req_we;

    // Output Function Logic Based on States
    assign m_req_valid = (state == WRITE_ALL) || (state == RAW_WRITE) || (state == RAW_READ) ||
                         ((state == READ_ALL) && req_addr != TEST_WORDS && can_read);
    assign m_req_we = (state == WRITE_ALL) || (state == RAW_WRITE);
    assign m_req_wdata = (state == RAW_WRITE) ? raw_pattern(raw_addr, pass_tag)
                                              : fill_pattern({2'b00, req_addr}, pass_tag);
    always_comb begin
        if (state == RAW_WRITE || state == RAW_READ) m_req_addr = raw_addr;
        else m_req_addr = {2'b00, req_addr};
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            req_addr <= 0;
            rsp_addr <= 0;
            reads_in_flight <= 0;
            raw_index <= 0;
            pass_tag <= 0;
            pass_count <= 0;
            error_count <= 0;
        end else begin
            // Reads in flight: +1 on an accepted read, -1 on each response
            if (read_accepted && !rsp_checked) reads_in_flight <= reads_in_flight + 1'b1;
            else if (!read_accepted && rsp_checked) reads_in_flight <= reads_in_flight - 1'b1;
            // Every response is compared with the pattern of the word it belongs to
            if (rsp_checked && m_rsp_rdata != expected && error_count != 16'hFFFF)
                error_count <= error_count + 1'b1;

            case (state)
                IDLE: begin
                    // state transitions, wait for traffic from before a reset to drain
                    if (mem_idle) state <= WRITE_ALL;
                end
                WRITE_ALL: begin
                    // data path
                    if (m_req_ready) req_addr <= req_addr + 1'b1;

                    // state transitions
                    if (m_req_ready && req_addr == TEST_WORDS - 1'b1) begin
                        req_addr <= 0;
                        rsp_addr <= 0;
                        state <= READ_ALL;
                    end
                end
                READ_ALL: begin
                    // data path, reads issue ahead of the responses
                    if (m_req_valid && m_req_ready) req_addr <= req_addr + 1'b1;
                    if (m_rsp_valid) rsp_addr <= rsp_addr + 1'b1;

                    // state transitions
                    if (m_rsp_valid && rsp_addr == TEST_WORDS - 1'b1) begin
                        raw_index <= 0;
                        state <= RAW_WRITE;
                    end
                end
                RAW_WRITE: begin
                    // state transitions, the read follows the write with no wait
                    if (m_req_ready) state <= RAW_READ;
                end
                RAW_READ: begin
                    // state transitions
                    if (m_req_ready) state <= RAW_WAIT;
                end
                RAW_WAIT: begin
                    // data path
                    if (m_rsp_valid) raw_index <= raw_index + 1'b1;

                    // state transitions
                    if (m_rsp_valid && raw_index == RAW_CHECKS - 1'b1) state <= PASS_DONE;
                    else if (m_rsp_valid) state <= RAW_WRITE;
                end
                PASS_DONE: begin
                    // data path
                    pass_count <= pass_count + 1'b1;
                    pass_tag <= pass_tag + 1'b1;
                    req_addr <= 0;

                    // state transitions
                    state <= WRITE_ALL;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
