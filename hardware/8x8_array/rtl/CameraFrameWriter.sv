`timescale 1ns/1ps
// Save each four-pixel camera word, then write its R, G and B bytes to planar DDR.
// Each output beat is held until accepted; the next camera word waits for all four.
module CameraFrameWriter #(parameter int FRAME_SIZE=416)(
    input logic clk, rst, capture_active, frame_word_valid,
    input logic [23:0] frame_word_addr,
    input logic [63:0] frame_word_data,
    output logic frame_word_ready, idle,
    output logic upload_valid,
    output logic [26:0] upload_byte_addr,
    output logic [127:0] upload_data,
    output logic [15:0] upload_mask,
    input logic upload_ready
);
    typedef enum logic [2:0] {WAIT_WORD, RAW, RED, GREEN, BLUE} state_t;
    state_t state;
    logic [63:0] pixels;
    logic [23:0] index_q;
    logic [31:0] colors;
    logic [26:0] byte_addr;
    localparam int PLANE = FRAME_SIZE*FRAME_SIZE;
    // Both supported network profiles have 16-byte-aligned rows.
    if (FRAME_SIZE % 16 != 0) initial $fatal(1,"Camera map requires aligned rows");
    function automatic logic [7:0] quant(input logic [7:0] channel);
        return ({1'b0,channel}+9'd2)>>2;
    endfunction
    assign idle = state == WAIT_WORD;
    assign frame_word_ready = capture_active && idle;
    assign upload_valid = !idle;
    always_comb begin
        for (int i=0;i<4;i++) begin
            logic [15:0] p;
            p = pixels[16*i+:16];
            case(state)
                RED: colors[8*i+:8] = quant({p[15:11],p[15:13]});
                GREEN: colors[8*i+:8] = quant({p[10:5],p[10:9]});
                default: colors[8*i+:8] = quant({p[4:0],p[4:2]});
            endcase
        end
        byte_addr = 27'h1000000 + (index_q << 2);
        if (state == GREEN) byte_addr = byte_addr + PLANE;
        if (state == BLUE) byte_addr = byte_addr + 2*PLANE;
        if (state == RAW) byte_addr = index_q << 3;
        upload_byte_addr = {byte_addr[26:4],4'b0};
        upload_data = (state == RAW ? {64'd0,pixels} : {96'd0,colors}) << (8*byte_addr[3:0]);
        upload_mask = ~((state == RAW ? 16'hff : 16'hf) << byte_addr[3:0]);
    end
    always_ff @(posedge clk) begin
        if (rst) state <= WAIT_WORD;
        else case (state)
            WAIT_WORD: if (frame_word_ready && frame_word_valid) begin
                // data path
                pixels <= frame_word_data;
                index_q <= frame_word_addr;
                // state transitions
                state <= RAW;
            end
            RAW:   if (upload_ready) state <= RED;
            RED:   if (upload_ready) state <= GREEN;
            GREEN: if (upload_ready) state <= BLUE;
            BLUE:  if (upload_ready) state <= WAIT_WORD;
        endcase
    end
endmodule
