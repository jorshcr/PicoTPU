`timescale 1ns/1ps
module MIG_Write_Engine_tb;
    bit ui_clk, rst=1, writing_tile, overwrite_safe, init_calib_complete;
    always #5 ui_clk=!ui_clk;
    logic transfer_complete, app_wdf_wren, app_wdf_end, app_en;
    logic app_wdf_rdy,app_rdy;
    logic [127:0] app_wdf_data, pending_data;
    logic [15:0] app_wdf_mask,pending_mask;
    logic [26:0] first_byte,channel_stride,app_addr;
    logic [3:0] positions,filters;
    logic [2:0] app_cmd;
    logic signed [7:0] results[0:7][0:7];
    MIG_Write_Engine dut(.*);
    byte mem[4096],expected[4096];
    bit pending;
    int cycles, writes;
    always @(negedge ui_clk) begin
        cycles++;
        app_rdy=cycles%7<3;
        app_wdf_rdy=cycles%5==1;
    end
    always @(posedge ui_clk) begin
        if ((app_en || app_wdf_wren) && (!overwrite_safe || !init_calib_complete)) $fatal;
        if (app_wdf_wren && app_wdf_rdy) begin
            if(pending || !app_wdf_end) $fatal;
            pending=1; pending_data=app_wdf_data; pending_mask=app_wdf_mask;
        end
        if(app_en && app_rdy) begin
            if(!pending || app_cmd!=0 || app_addr[2:0]!=0 || app_addr*2+15>=4096) $fatal;
            for(int b=0;b<16;b++) if(!pending_mask[b]) begin
                mem[app_addr*2+b]=pending_data[8*b+:8];
                writes++;
            end
            pending=0;
        end
    end
    task automatic tile(int base,n,c,stride);
        @(negedge ui_clk);
        first_byte=base; positions=n; filters=c; channel_stride=stride;
        overwrite_safe=0; writing_tile=1; writes=0;
        for(int p=0;p<8;p++) for(int j=0;j<8;j++) begin
            results[p][j]=p*23-j*19+base;
            if(p<n && j<c) expected[base+j*stride+p]=results[p][j];
        end
        repeat(6) @(negedge ui_clk);
        overwrite_safe=1;
        wait(transfer_complete);
        if(pending || writes!=n*c) $fatal;
        foreach(mem[i]) if(mem[i]!==expected[i]) $fatal(1,"Address %0d",i);
        repeat(3) @(negedge ui_clk);
        writing_tile=0;
        wait(!transfer_complete);
    endtask
    initial begin
        foreach(mem[i]) begin mem[i]='h5a; expected[i]='h5a; end
        repeat(4) @(negedge ui_clk); rst=0; init_calib_complete=1;
        tile(256,8,8,160); tile(264,5,1,160); tile(510,8,3,67); tile(1202,2,8,32);
        $display("PASS: tile writes, masks, split beats, stalls, safe overwrite and neighbors");
        $finish;
    end
    initial #50000 $fatal(1,"Timeout");
endmodule
