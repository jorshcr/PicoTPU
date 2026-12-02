`timescale 1ns/1ps
module TransferEngineRead_tb;
    bit clk, engine_clk, rst=1, engine_rst=1;
    always #6 clk=!clk;
    always #5 engine_clk=!engine_clk;
    logic load_weight=0,load_input=0,write_tile=0,transfer_complete=0;
    logic weight_load_done,input_load_done,tile_write_done;
    logic loading_weights,loading_inputs,writing_tile;
    logic [26:0] base_byte=128,app_addr;
    logic [27:0] byte_count=24;
    logic init_calib_complete=0,app_en,app_rdy=0,app_rd_data_valid=0;
    logic [2:0] app_cmd;
    logic [127:0] app_rd_data,row_data;
    logic weight_wr_en,row_valid,row_last,row_ready=0,tile_inputs_ready=0;
    logic [13:0] weight_wr_addr;
    logic [63:0] weight_wr_data;
    logic [4:0] row_bytes;
    logic [26:0] bias_base_byte=384;
    wire bias_wr_en;
    wire [2:0] bias_addr;
    wire signed [31:0] bias_data;
    int biases=0;
    logic [10:0] extra_rows=0;
    logic [26:0] plane_stride_bytes=0;
    // Exercise the raw batch interface with a backpressured row sink.
    Layer_Transfer_Controller dut(.*);
    int accepted=0,returned=0,writes=0,rows=0,ticks=0;
    function automatic logic [127:0] beat(input int n);
        if(n==2) return {32'sd3,-32'sd2,32'sd1,-32'sd8};
        if(n==3) return {32'h80000000,32'h7fffffff,-32'sd6,32'sd5};
        return {64'(2*n+1),64'(2*n)};
    endfunction
    always @(posedge clk) if (!rst && app_en && app_rdy) begin
        if (app_cmd !== 1 || app_addr !== (accepted<2 ? 64+accepted*8 : accepted<4 ? 192+(accepted-2)*8 : 512+((accepted-4)/70)*1024+((accepted-4)%70)*8))
            $fatal(1,"Unexpected MIG command");
        accepted++;
    end
    always @(negedge clk) begin
        ticks++;
        app_rdy=ticks%5!=1;
        app_rd_data_valid=returned<accepted && ticks%4!=0;
        if(app_rd_data_valid) begin
            app_rd_data=beat(returned);
            returned++;
        end
    end
    always @(posedge engine_clk) begin
        if(bias_wr_en) begin
            logic [127:0] expected;
            expected=beat(2+biases/4);
            if(writes!=3 || bias_addr!==biases || bias_data!==expected[32*(biases%4)+:32])
                $fatal(1,"Bias mismatch");
            biases++;
        end
        if(weight_wr_en) begin
            if(weight_wr_addr !== writes || weight_wr_data !== writes) $fatal(1,"Weight mismatch");
            writes++;
        end
        if(row_valid && row_ready) begin
            if(row_data !== beat(rows+4) || row_bytes !== (rows%70==69 ? 3 : 16)
               || row_last !== (rows%70==69)) $fatal(1,"Row mismatch");
            rows++;
        end
        if(input_load_done && !tile_inputs_ready) $fatal(1,"Early input completion");
    end
    initial begin
        repeat(25) @(negedge clk);
        rst=0; engine_rst=0; load_weight=1;
        repeat(20) @(negedge clk);
        if(accepted) $fatal(1,"Command before calibration");
        init_calib_complete=1;
        wait(weight_load_done); if(writes!=3 || biases!=8) $fatal;
        @(negedge engine_clk); load_weight=0;
        wait(!weight_load_done);
        @(negedge engine_clk); base_byte=1024; byte_count=69*16+3; extra_rows=2; plane_stride_bytes=2048; load_input=1;
        repeat(160) @(negedge clk);
        if(accepted>36 || accepted<=4) $fatal(1,"FIFO reservations");
        row_ready=1;
        wait(rows==210);
        repeat(12) @(negedge engine_clk);
        tile_inputs_ready=1;
        wait(input_load_done);
        @(negedge engine_clk); load_input=0;
        wait(!input_load_done);
        @(negedge engine_clk); write_tile=1;
        wait(writing_tile); @(negedge clk); transfer_complete=1;
        wait(tile_write_done);
        $display("PASS: weight tail, eight signed biases, three strided row tails, FIFO stalls, completion and write handshake");
        $finish;
    end
    initial #50000 $fatal(1,"Timeout");
endmodule
