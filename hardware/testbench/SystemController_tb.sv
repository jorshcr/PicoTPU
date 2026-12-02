`timescale 1ns/1ps
module SystemController_tb;
    logic clk=0, ui_clk=0, rst=1, ui_rst=1, layer_start=0, layer_ack=0;
    always #5 clk=!clk;
    always #6.154 ui_clk=!ui_clk;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire [15:0] app_wdf_mask;
    wire [127:0] app_wdf_data;
    logic [127:0] app_rd_data, pending_data;
    logic [15:0] pending_mask;
    logic app_rd_data_valid=0, pending=0;
    int tick=0, writes=0;
    wire app_rdy=tick%5!=0, app_wdf_rdy=tick%3!=0;
    localparam W=17,H=5,D=2,F=2,STRIDE=32,OUT=4096,WT=8192,BIAS=9216;
    logic [7:0] mem [0:10239];

    logic button=0, upload_valid=0, upload_last=0, read_valid=0, read_last=0, result_ready=0;
    logic [26:0] upload_byte_addr, read_byte_addr;
    logic [127:0] upload_data;
    logic [15:0] upload_mask=0;
    wire [127:0] result_data;
    wire model_ready,frame_armed,capture_active,infer_armed,export_active,upload_ready,read_ready,result_valid;
    wire model_request, frame_word_valid, camera_done, camera_error;
    wire [8:0] model_frame_size;
    wire [23:0] frame_word_addr;
    wire [63:0] frame_word_data;
    wire pclk=clk, cam_vsync=0, cam_href=0, frame_word_ready=1;
    wire [7:0] cam_data=0;
    logic init_calib_complete=0;
    task automatic upload(int addr, logic [127:0] data, bit last);
        @(negedge ui_clk);
        while (!upload_ready) @(negedge ui_clk);
        upload_byte_addr=addr; upload_data=data; upload_last=last; upload_valid=1;
        @(negedge ui_clk); upload_valid=0;
    endtask
    task automatic press_button;
        @(negedge ui_clk); button=1;
        repeat(10) @(negedge ui_clk);
        button=0;
        repeat(8) @(negedge ui_clk);
    endtask
    wire net_done,net_error,step_done,app_en,app_wdf_wren,app_wdf_end;
    wire [4:0] step_index,error_step;
    wire model_commit=0, frame_commit=0, frame_abort=0, export_commit=0;
    wire [3:0] state_code;
    SystemCore #(.TABLE_FILE("../testbench/network_smoke.mem"),.NUM_STEPS(3),.BUTTON_CYCLES(3)) dut
        (.*);
    always @(posedge ui_clk) begin
        tick <= tick+1;
        app_rd_data_valid <= 0;
        if (app_wdf_wren && app_wdf_rdy) begin
            if (pending || !app_wdf_end) $fatal;
            pending <= 1;
            pending_data <= app_wdf_data;
            pending_mask <= app_wdf_mask;
        end
        if (app_en && app_rdy) begin
            if (app_cmd==1) begin
                app_rd_data_valid <= 1;
                for (int i=0;i<16;i++) app_rd_data[8*i+:8] <= mem[2*app_addr+i];
            end else begin
                if (app_cmd!=0 || !pending) $fatal;
                pending <= 0;
                for (int i=0;i<16;i++) if (!pending_mask[i]) begin
                    mem[2*app_addr+i] <= pending_data[8*i+:8];
                    writes++;
                end
            end
        end
    end

    function automatic int pixel(int c,y,x);
        return -90 + (c*13 + y*7 + x*11)%70;
    endfunction
    initial begin
        int expected, previous, steps;
        foreach(mem[i]) mem[i]=0;
        repeat(16) @(negedge clk); rst=0; ui_rst=0;
        repeat(4) @(negedge ui_clk);
        if(upload_ready || frame_armed) $fatal;
        init_calib_complete=1;
        @(negedge ui_clk);
        if (!model_request || model_frame_size != 416) $fatal(1,"model request");
        upload(WT,128'h1 | (128'h1 << 72),0);
        upload(BIAS,0,0); upload(BIAS+16,0,1);
        for(int frame=0;frame<2;frame++) begin
        wait(frame_armed);
        if(!model_ready || model_request) $fatal;
        press_button();
        if(!capture_active) $fatal;
        for(int c=0;c<D;c++) for(int y=0;y<H;y++) for(int beat=0;beat<2;beat++) begin
            logic [127:0] pixels;
            pixels=0;
            for(int i=0;i<16;i++) if(beat*16+i<W) pixels[8*i+:8]=pixel(c,y,beat*16+i);
            upload((c*H+y)*STRIDE+16*beat,pixels,c==D-1 && y==H-1 && beat==1);
        end
        wait(infer_armed);
        press_button();
        steps=0;
        while (!net_done) begin
            @(negedge clk);
            if(step_done) begin
                if(step_index!=steps) $fatal(1,"step order");
                steps++;
            end
        end
        if(net_error || steps!=3) $fatal(1,"network error step %0d", error_step);
        for(int c=0;c<2;c++) begin
            for(int y=0;y<H;y++) for(int x=0;x<W;x++)
                if($signed(mem[OUT+(c*H+y)*32+x])!=pixel(c,y,x)) $fatal(1,"conv mismatch c=%0d y=%0d x=%0d got=%0d expected=%0d",c,y,x,$signed(mem[OUT+(c*H+y)*32+x]),pixel(c,y,x));
            for(int y=0;y<2;y++) for(int x=0;x<8;x++) begin
                expected=-128;
                for(int dy=0;dy<2;dy++) for(int dx=0;dx<2;dx++)
                    if(pixel(c,2*y+dy,2*x+dx)>expected) expected=pixel(c,2*y+dy,2*x+dx);
                if($signed(mem[512+(c*2+y)*16+x])!=expected) $fatal(1,"stride 2 mismatch");
                previous=-128;
                for(int dy=0;dy<2 && y+dy<2;dy++) for(int dx=0;dx<2 && x+dx<8;dx++)
                    if($signed(mem[512+(c*2+y+dy)*16+x+dx])>previous)
                        previous=$signed(mem[512+(c*2+y+dy)*16+x+dx]);
                if($signed(mem[1024+(c*2+y)*16+x])!=previous) $fatal(1,"stride 1 mismatch");
            end
        end
        wait(export_active);
        for(int req=0;req<2;req++) begin
            @(negedge ui_clk); read_valid=1; read_last=req==1; read_byte_addr=req==0 ? 0 : 1024;
            do @(posedge ui_clk); while(!read_ready);
            @(negedge ui_clk); read_valid=0;
            wait(result_valid);
            repeat(4) @(negedge ui_clk);
            for(int i=0;i<16;i++) if(result_data[i*8+:8] !== mem[read_byte_addr+i]) $fatal(1,"readback");
            result_ready=1; @(negedge ui_clk); result_ready=0;
        end
        end
        wait(frame_armed);
        $display("PASS system: model upload, two frames captured, run, planar conv and pooling checked, read back"); $finish;
    end
    initial begin #2000000; $fatal(1,"timeout"); end
endmodule

