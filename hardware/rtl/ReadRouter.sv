`timescale 1ns / 1ps

// ReadRouter: in-order FIFO that remembers, for each memory read in flight, where its data goes
// (weight buffer, bias register or input stage RAM), which stage block, and which index.
// Inputs: a push when a read request is accepted, and the memory port's read responses.
// Outputs: one registered write (dest, block, index, data) per response, the clock after it.
// Requesters may issue only while can_issue is high, which keeps at most 15 reads in flight.
// Timing: response to write output is 1 clock.

module ReadRouter (
    input  logic clk, rst,

    // Tag push from the requester, when its read request is accepted
    input  logic push,
    input  logic [1:0] push_dest,
    input  logic [1:0] push_block,
    input  logic [13:0] push_index,
    output logic can_issue,
    output logic idle, // no read in flight and no write pending

    //-------------------------------------------//

    // Read responses from the memory port, in request order
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata,

    // Registered writes to the destinations
    output logic wr_valid,
    output logic [1:0] wr_dest,
    output logic [1:0] wr_block,
    output logic [13:0] wr_index,
    output logic [63:0] wr_data
);
    logic [1:0] dest_mem [0:15];
    logic [1:0] block_mem [0:15];
    logic [13:0] index_mem [0:15];
    logic [3:0] wr_ptr, rd_ptr;
    logic [4:0] count;

    assign can_issue = (count < 5'd15);
    assign idle = (count == 0) && !wr_valid;

    always_ff @(posedge clk) begin
        if (rst) begin
            wr_ptr <= 0;
            rd_ptr <= 0;
            count <= 0;
            wr_valid <= 0;
            wr_dest <= 0;
            wr_block <= 0;
            wr_index <= 0;
            wr_data <= 0;
        end else begin
            if (push) begin
                dest_mem[wr_ptr] <= push_dest;
                block_mem[wr_ptr] <= push_block;
                index_mem[wr_ptr] <= push_index;
                wr_ptr <= wr_ptr + 1'b1;
            end
            // Responses arrive in order, so the oldest tag names each one's destination
            wr_valid <= m_rsp_valid;
            if (m_rsp_valid) begin
                wr_dest <= dest_mem[rd_ptr];
                wr_block <= block_mem[rd_ptr];
                wr_index <= index_mem[rd_ptr];
                wr_data <= m_rsp_rdata;
                rd_ptr <= rd_ptr + 1'b1;
            end
            count <= count + {4'b0, push} - {4'b0, m_rsp_valid};
        end
    end

endmodule
