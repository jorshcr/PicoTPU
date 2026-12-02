`timescale 1ns/1ps
module LayerPrefetch_tb;
    bit clk,rst=1,layer_start;
    always #5 clk=!clk;
    wire load_weight,load_input,write_tile,tile_done,tile_start,tile_out_ack,layer_done;
    wire window_prepare,window_ready,tile_rows_ready,rd,feed,last_diag;
    wire [3:0] positions,filters;
    wire [8:0] tile_x,tile_y,requested_y;
    wire [13:0] addr;
    logic input_load_done=0;
    logic [4:0] post;
    always_ff @(posedge clk) post<=rst?0:{post[3:0],last_diag};
    Layer_Controller b(.clk,.rst,.x_in(9'd13),.y_in(9'd3),.d_in(11'd3),
        .x_out(9'd13),.y_out(9'd3),.d_out(11'd9),.first_layer(1'b1),
        .input_map_base(27'd0),.output_map_base(27'h1400000),.input_channel(11'd0),
        .input_row(9'd0),.layer_start,.layer_ack(1'b0),.tile_done,.tile_start,
        .tile_out_ack,.layer_done,.load_weight,.load_input,.write_tile,
        .weight_load_done(load_weight),.input_load_done,.tile_write_done(write_tile),
        .positions,.filters,.window_prepare,.window_ready,.tile_rows_ready,.tile_x,.tile_y,.requested_y);
    wire [1:0] slots[0:2]='{2'd0,2'd1,2'd2};
    Spatial_Window_Generator gen_i(.clk,.rst,.prepare(window_prepare),.rows_ready(tile_rows_ready),
        .kernel_3x3(1'b1),.tile_x,.tile_y,.width(9'd13),.height(9'd3),
        .channels(11'd3),.active_lanes(positions),.row_slot(slots),.tile_ready(window_ready),
        .buffer_rd_en(rd),.buffer_addr(addr),.line_data(64'd0));
    Tile_Controller c(.clk,.rst,.k(14'd27),.rows(positions),.cols(filters),
        .tile_start,.tile_ack(tile_out_ack),.tile_done,.post_process_done(post[4]),
        .buffer_rd_en(rd),.buffer_addr(addr),.feed_valid(feed),.post_last_diagonal(last_diag));

    int requests=0, launches=0, early=0,late=0,overlap=0,committed=-1;
    initial forever begin
        int target,delay_cycles;
        @(posedge load_input);target=requested_y;
        if(target!=requests%3) $fatal(1,"duplicate or skipped row");
        requests++;
        delay_cycles=(target==2)?170:8;
        repeat(delay_cycles) begin
            @(negedge clk);
            if(!load_input || requested_y!=target) $fatal(1,"unstable request");
            if(feed && target>tile_y) overlap++;
            if(target==2 && tile_y==2 && !tile_rows_ready) late++;
        end
        if(target==1 && tile_y==0) early++;
        committed=target;
        input_load_done=1;
        wait(!load_input);repeat(4) @(negedge clk);input_load_done=0;
    end
    always @(posedge clk) begin
        if(load_weight) committed=-1;
        if(tile_start) begin
            if(!window_ready || tile_y>committed || tile_x!=(launches%2)*8 ||
               tile_y!=(launches/2)%3 || positions!=(tile_x==0?8:5) ||
               filters!=(launches<6?8:1)) $fatal(1,"incorrect launch");
            launches++;
        end
    end
    initial begin
        repeat(5) @(negedge clk);rst=0;layer_start=1;
        @(negedge clk);layer_start=0;
        wait(layer_done);
        if(requests!=6 || launches!=12 || !early || !late || !overlap) $fatal;
        $display("PASS prefetch requests=%0d launches=%0d overlap=%0d late_wait=%0d",requests,launches,overlap,late);
        $finish;
    end
    initial #50000 $fatal(1,"timeout");
endmodule
