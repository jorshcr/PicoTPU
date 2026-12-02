`timescale 1ns / 1ps

// MemArbiter: four DDR clients share one 8-byte-word memory port (into MemPort64ToMig).
// Requesters: 0 conv layer, 1 pool engine, 2 UART loader, 3 camera writer.
// Round-robin grant starting after the last accepted requester; a presented request keeps
// the grant until the downstream port accepts it. Each requester sees only its own ready.
// Reads return in order, so a 32-deep FIFO of requester IDs, pushed on read accept and popped
// on each response, routes every response to the requester that issued it. Responses have no
// backpressure and never wait on a requester.
// Timing: no added latency; requests and responses pass through combinationally.

module MemArbiter (
    input  logic clk, rst,

    // Requester ports, index = requester ID
    input  logic [3:0] req_valid,
    input  logic [3:0] req_we,
    input  logic [23:0] req_addr [0:3],
    input  logic [63:0] req_wdata [0:3],
    output logic [3:0] req_ready,
    output logic [3:0] rsp_valid,
    output logic [63:0] rsp_rdata, // shared, qualified by each requester's rsp_valid

    //-------------------------------------------//

    // Shared memory port to MemPort64ToMig
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready,
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata
);
    logic [1:0] last_grant, held_id, sel;
    logic held;

    // Requester ID FIFO: who issued each read still in flight, in issue order
    logic [1:0] id_mem [0:31];
    logic [4:0] id_wr_ptr, id_rd_ptr;
    logic [5:0] id_count;

    // Round-robin pick, unless a presented request is still waiting for acceptance
    always_comb begin
        logic found;
        logic [1:0] cand;
        sel = last_grant;
        found = 0;
        cand = last_grant;
        if (held) begin
            sel = held_id;
        end else begin
            for (int i = 1; i <= 4; i++) begin
                cand = last_grant + i[1:0];
                if (!found && req_valid[cand]) begin
                    sel = cand;
                    found = 1;
                end
            end
        end
    end

    // A read may go downstream only while its ID has a FIFO slot
    wire sel_can_go = req_valid[sel] && (req_we[sel] || id_count != 6'd32);
    wire accept = m_req_valid && m_req_ready;

    assign m_req_valid = sel_can_go;
    assign m_req_we = req_we[sel];
    assign m_req_addr = req_addr[sel];
    assign m_req_wdata = req_wdata[sel];
    always_comb begin
        req_ready = '0;
        req_ready[sel] = sel_can_go && m_req_ready;
    end

    // Responses go to the oldest read's requester
    always_comb begin
        rsp_valid = '0;
        rsp_valid[id_mem[id_rd_ptr]] = m_rsp_valid;
    end
    assign rsp_rdata = m_rsp_rdata;

    always_ff @(posedge clk) begin
        if (rst) begin
            last_grant <= 2'd3;
            held <= 0;
            held_id <= 0;
            id_wr_ptr <= 0;
            id_rd_ptr <= 0;
            id_count <= 0;
        end else begin
            // Grant: rotate after an accept, hold a presented request until it is accepted
            if (accept) begin
                last_grant <= sel;
                held <= 0;
            end else if (req_valid[sel]) begin
                held <= 1;
                held_id <= sel;
            end
            if (accept && !m_req_we) begin
                id_mem[id_wr_ptr] <= sel;
                id_wr_ptr <= id_wr_ptr + 1'b1;
            end
            if (m_rsp_valid) id_rd_ptr <= id_rd_ptr + 1'b1;
            id_count <= id_count + {5'b0, accept && !m_req_we} - {5'b0, m_rsp_valid};
        end
    end

endmodule
