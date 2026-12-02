`timescale 1ns/1ps
// TileController diagonal schedule against a real SystolicArray. With all-ones
// operands every completed MAC equals K, so this checks that each active MAC is
// handed to post-processing exactly once, only after its final accumulate,
// with the correct row tag and diagonal order, and one last-diagonal flag.
// ConvEngineTop_tb only checks final results, which would not catch a lane
// sampled twice or a schedule that is right by coincidence.
// Ported from the former SystolicControllerPost_tb (output banks were removed).
module Tile_Controller_Diagonal_tb;
    logic clk=0,rst=1,tile_start=0,tile_ack=0,post_process_done=0;
    logic [13:0] k=1;
    logic [3:0] rows=1,cols=1;
    wire start_ready,tile_done,feed_valid,buffer_rd_en,array_rst,array_en;
    wire [13:0] buffer_addr;
    wire [7:0] post_lane_valid;
    wire [2:0] post_row_idx[0:7];
    wire post_last_diagonal;
    wire signed [7:0] a[0:7],b[0:7];
    wire signed [31:0] acc[0:7][0:7];
    int seen[0:7][0:7];
    int groups=0, count=0, finals=0, enabled=0;
    Tile_Controller dut(.*);
    SystolicArray array_dut(.clk(clk),.rst(array_rst),.en(array_en),.clear(1'b0),
                            .inputA(a),.inputB(b),.arrayAcc(acc));
    for(genvar c=0;c<8;c++) begin : operands
        assign a[c]=(feed_valid && c<rows) ? 8'sd1 : 8'sd0;
        assign b[c]=(feed_valid && c<cols) ? 8'sd1 : 8'sd0;
    end
    always #5 clk=~clk;
    // Sample at negedge: these are the values a postprocessor captures next edge.
    always @(negedge clk) if(!rst) begin
        if(|post_lane_valid) begin
            for(int c=0;c<8;c++) if(post_lane_valid[c]) begin
                if(c>=cols || post_row_idx[c]>=rows)
                    $fatal(1,"Invalid lane tag");
                if(post_row_idx[c]+c != groups) $fatal(1,"Wrong diagonal");
                if(enabled != k+groups) $fatal(1,"Early/late diagonal issue");
                if(acc[post_row_idx[c]][c] !== $signed({18'd0,k}))
                    $fatal(1,"Captured incomplete MAC sum");
                seen[post_row_idx[c]][c]++;
                count++;
            end
            groups++;
        end
        // PostProcessor only honours the flag alongside valid lanes, and it
        // must mark the final diagonal (row+col = rows+cols-2).
        if(post_last_diagonal) begin
            if(!(|post_lane_valid) || groups != rows+cols-1)
                $fatal(1,"Last-diagonal flag not on the final diagonal");
            finals++;
        end
        if(array_en) enabled++;
    end
    task automatic run_case(input int kk,r,c,delay_cycles);
        @(negedge clk);
        for(int y=0;y<8;y++) for(int x=0;x<8;x++) seen[y][x]=0;
        groups=0; count=0; finals=0; enabled=0;
        k=kk; rows=r; cols=c; tile_start=1;
        @(negedge clk); tile_start=0;
        while(finals==0) @(negedge clk);
        if(groups!=r+c-1 || count!=r*c || finals!=1)
            $fatal(1,"Missing/duplicate diagonals");
        for(int y=0;y<8;y++) for(int x=0;x<8;x++)
            if(seen[y][x] != ((y<r && x<c)?1:0)) $fatal(1,"Coverage failure");
        // Controller must wait for post-processing before reporting done.
        repeat(delay_cycles) begin
            @(negedge clk);
            if(tile_done || array_en || (|post_lane_valid)) $fatal(1,"Did not wait");
        end
        post_process_done=1;
        @(negedge clk);
        post_process_done=0;
        if(!tile_done) $fatal(1,"Completion not recognized");
        repeat(2) begin @(negedge clk); if(!tile_done) $fatal(1,"Did not hold output"); end
        tile_ack=1;
        @(negedge clk); tile_ack=0;
        if(!start_ready || tile_done) $fatal(1,"Did not return to IDLE");
        $display("PASS K=%0d R=%0d C=%0d delay=%0d: completed MACs, tags, completion",kk,r,c,delay_cycles);
    endtask
    initial begin
        repeat(2) @(negedge clk); rst=0;
        run_case(1,1,1,1);
        run_case(1,1,8,5);
        run_case(1,8,1,9);
        run_case(2,2,2,5);
        run_case(27,8,3,5);
        run_case(27,1,3,1);
        run_case(16,8,8,9);
        $display("PASS: diagonal controller tests");
        $finish;
    end
    initial begin #100000; $fatal(1,"Timeout"); end
endmodule
