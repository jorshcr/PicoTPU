`timescale 1ns / 1ps

// FramePrep: turns the stored 640 x 480 RGB565 camera frame into the network's 256 x 256 x 3
// int8 input map (int_ref.frame_prep is the reference).
// Frame layout (Ov7670Capture): word frame_base + 160*y + x/4, pixel x%4 in bits [16i+15:16i].
// Resize: nearest neighbour, source y = floor(dy * 480 / 256), source x = floor(dx * 640 / 256).
// An output block of 8 pixels (dx = 8xb..8xb+7) uses source x = 20xb + floor(5l/2) for lane l,
// all inside the 5 frame words 160*y + 5xb .. 5xb+4.
// Color: r8 = {r5, r5[4:2]}, g8 = {g6, g6[5:4]}, b8 = {b5, b5[4:2]}; each channel becomes
// q = (v + 2) >> 2, which equals round(v * 64 / 255) = floor((128v + 255) / 510) for every
// v in 0..255 (v * 64 / 255 is never a tie), so q is 0..64 (6 fractional bits).
// Output: int_ref layout, word map_base + (dy*32 + xb)*3 + c, channel c 0 R, 1 G, 2 B; the
// writes are in that order, so the write address only counts up.
// Inputs: start pulse, frame_base, map_base. Outputs: busy, done (held until the next start).
// Timing: per block, 5 reads, the read latency, then 3 writes: about 8192 * (8 + latency) clocks.

module FramePrep (
    input  logic clk, rst,

    // Control
    input  logic start,
    input  logic [23:0] frame_base,
    input  logic [23:0] map_base,
    output logic busy,
    output logic done,

    //-------------------------------------------//

    // Memory port (MemArbiter port 3, shared with Ov7670Capture through a mux)
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready,
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata
);
    localparam logic [2:0] READS_PER_BLOCK = 3'd5;

    typedef enum logic [2:0] {
        IDLE, ROW_SETUP, ISSUE_READS, WAIT_READS, WRITE_R, WRITE_G, WRITE_B, DONE
    } state_t;
    state_t state;

    logic [23:0] frame_base_latched;
    logic [7:0] dy;
    logic [4:0] xb;
    logic [23:0] block_addr, rd_addr, wr_addr;
    logic [2:0] reads_issued, words_back;
    logic [63:0] src_word [0:4];
    logic [7:0] r_lane [0:7], g_lane [0:7], b_lane [0:7];

    // Source row of output row dy, and its first frame word
    wire [16:0] dy_times_480 = {9'b0, dy} * 17'd480;
    wire [8:0] src_y = dy_times_480[16:8];
    wire [23:0] src_row_offset = {15'b0, src_y} * 24'd160;

    // round(v * 64 / 255) for one 8-bit channel value
    function automatic logic [7:0] to_q6(input logic [7:0] v);
        logic [8:0] sum;
        sum = {1'b0, v} + 9'd2;
        return {1'b0, sum[8:2]};
    endfunction

    // Lane l takes window pixel floor(5l/2) of the 20 pixels in src_word[0..4]
    always_comb begin
        for (int lane = 0; lane < 8; lane++) begin
            int p;
            logic [15:0] pix;
            p = (5 * lane) / 2;
            pix = src_word[p / 4][16 * (p % 4) +: 16];
            r_lane[lane] = to_q6({pix[15:11], pix[15:13]});
            g_lane[lane] = to_q6({pix[10:5], pix[10:9]});
            b_lane[lane] = to_q6({pix[4:0], pix[4:2]});
        end
    end

    // Output Function Logic Based on States
    assign busy = (state != IDLE) && (state != DONE);
    assign done = (state == DONE);
    assign m_req_valid = (state == ISSUE_READS) || (state == WRITE_R) ||
                         (state == WRITE_G) || (state == WRITE_B);
    assign m_req_we = (state != ISSUE_READS);
    assign m_req_addr = (state == ISSUE_READS) ? rd_addr : wr_addr;
    always_comb begin
        case (state)
            WRITE_R: m_req_wdata = {r_lane[7], r_lane[6], r_lane[5], r_lane[4],
                                    r_lane[3], r_lane[2], r_lane[1], r_lane[0]};
            WRITE_G: m_req_wdata = {g_lane[7], g_lane[6], g_lane[5], g_lane[4],
                                    g_lane[3], g_lane[2], g_lane[1], g_lane[0]};
            default: m_req_wdata = {b_lane[7], b_lane[6], b_lane[5], b_lane[4],
                                    b_lane[3], b_lane[2], b_lane[1], b_lane[0]};
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            frame_base_latched <= 0;
            dy <= 0;
            xb <= 0;
            block_addr <= 0;
            rd_addr <= 0;
            wr_addr <= 0;
            reads_issued <= 0;
            words_back <= 0;
            for (int i = 0; i < 5; i++) src_word[i] <= 0;
        end else begin
            // Responses return in order: the k-th response of a block is frame word k
            if (m_rsp_valid) begin
                src_word[words_back] <= m_rsp_rdata;
                words_back <= words_back + 1'b1;
            end

            case (state)
                IDLE, DONE: begin
                    // data path
                    if (start) begin
                        frame_base_latched <= frame_base;
                        wr_addr <= map_base;
                        dy <= 0;
                    end

                    // state transitions
                    if (start) state <= ROW_SETUP;
                end
                ROW_SETUP: begin
                    // data path, first block of output row dy
                    block_addr <= frame_base_latched + src_row_offset;
                    rd_addr <= frame_base_latched + src_row_offset;
                    xb <= 0;
                    reads_issued <= 0;
                    words_back <= 0;

                    // state transitions
                    state <= ISSUE_READS;
                end
                ISSUE_READS: begin
                    // data path, the 5 frame words under this block
                    if (m_req_ready) begin
                        rd_addr <= rd_addr + 1'b1;
                        reads_issued <= reads_issued + 1'b1;
                    end

                    // state transitions
                    if (m_req_ready && reads_issued == READS_PER_BLOCK - 1'b1) state <= WAIT_READS;
                end
                WAIT_READS: begin
                    // state transitions, every word of the window has returned
                    if (words_back == READS_PER_BLOCK) state <= WRITE_R;
                end
                WRITE_R, WRITE_G: begin
                    // data path
                    if (m_req_ready) wr_addr <= wr_addr + 1'b1;

                    // state transitions
                    if (m_req_ready && state == WRITE_R) state <= WRITE_G;
                    else if (m_req_ready) state <= WRITE_B;
                end
                WRITE_B: begin
                    // data path, next block 5 frame words to the right, or the next row
                    if (m_req_ready) begin
                        wr_addr <= wr_addr + 1'b1;
                        xb <= xb + 1'b1;
                        block_addr <= block_addr + 24'd5;
                        rd_addr <= block_addr + 24'd5;
                        reads_issued <= 0;
                        words_back <= 0;
                        if (xb == 5'd31) dy <= dy + 1'b1;
                    end

                    // state transitions
                    if (m_req_ready && xb != 5'd31) state <= ISSUE_READS;
                    else if (m_req_ready && dy != 8'd255) state <= ROW_SETUP;
                    else if (m_req_ready) state <= DONE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
