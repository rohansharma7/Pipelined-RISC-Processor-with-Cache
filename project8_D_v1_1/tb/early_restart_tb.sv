`timescale 1ns/1ps
module early_restart_tb #(parameter ENABLE = 1'b1, LAT = 4, II = 2);
    reg clk = 0, rst = 1, ren = 0;
    reg [31:0] addr = 0;
    always #5 clk = ~clk;
    wire ready, valid, read_mem, busy;
    wire [31:0] ma, md, data;
    memory #(.SIZE(2048), .LATENCY(LAT), .INTERVAL(II)) mem (
        .i_clk(clk), .i_rst(rst), .i_addr(ma), .i_ren(read_mem), .i_wen(1'b0),
        .i_mask(4'hf), .i_wdata(32'd0), .o_ready(ready), .o_valid(valid), .o_rdata(md));
    cache #(.EARLY_RESTART_ENABLE(ENABLE)) dut (
        .i_clk(clk), .i_rst(rst), .i_mem_ready(ready), .o_mem_addr(ma), .o_mem_ren(read_mem),
        .i_mem_rdata(md), .i_mem_valid(valid), .o_busy(busy), .i_req_addr(addr),
        .i_req_ren(ren), .i_req_wen(1'b0), .i_req_mask(4'hf), .i_req_wdata(32'd0),
        .o_res_rdata(data));

    integer reads, cycles, wait_edges, simultaneous;
    reg [31:0] base;
    always @(posedge clk) begin
        if (rst) begin reads = 0; cycles = 0; simultaneous = 0; end
        else begin
            cycles = cycles + 1;
            if (read_mem) begin
                if (!ready || ma[3:0] !== {reads[1:0],2'b00})
                    $fatal(1,"bad request order/handshake: %h",ma);
                if (ma[3:0] == 0) base = ma;
                if (ma !== base + 4*(reads%4)) $fatal(1,"line address changed");
                reads = reads + 1;
                if (valid) simultaneous = simultaneous + 1;
            end
            if (ENABLE && dut.refill_wait &&
                (dut.victim_r ? dut.valid1[dut.fill_set] : dut.valid0[dut.fill_set]))
                $fatal(1,"victim valid before commit");
        end
    end

    task reset_cache;
        @(negedge clk); rst = 1; ren = 0;
        repeat (2) @(negedge clk);
        rst = 0;
    endtask

    // Sample exactly where IF would latch the word. Disabled mode pulses
    // the request once; enabled mode keeps an unresolved lookup asserted.
    task fetch(input [31:0] a);
        @(negedge clk); addr = a; ren = 1; wait_edges = 0;
        @(posedge clk);
        while (busy === 1'b1) begin
            wait_edges = wait_edges + 1;
            @(negedge clk); ren = ENABLE;
            @(posedge clk);
        end
        if (busy !== 1'b0 || data !== (32'hacdc0000 + (a>>2)))
            $fatal(1,"wrong fetch addr=%h data=%h",a,data);
        #1 ren = 0;
    endtask

    task drain;
        while (!dut.lookup) @(negedge clk);
    endtask
    integer w;
    initial begin
        for (w=0; w<512; w=w+1)
            {mem.mem[4*w+3],mem.mem[4*w+2],mem.mem[4*w+1],mem.mem[4*w]} = 32'hacdc0000+w;
        for (w=0; w<4; w=w+1) begin
            reset_cache;
            fetch(32'h100 + 4*w);
            $display("enable=%d word=%0d latency=%0d",ENABLE,w,wait_edges);
            if (wait_edges != (ENABLE ? 1+LAT+w*II : 2+LAT+3*II))
                $fatal(1,"unexpected first response time");
            drain;
            if (reads != 4) $fatal(1,"expected one refill");
        end
        if (ENABLE) begin
            reset_cache;
            fetch(0); drain;
            fetch('h200); drain;
            fetch(0);                       // way containing 0 is now MRU
            fetch('h400);                   // must evict 0x200, not 0
            fetch('h400); if (wait_edges != 0) $fatal(1,"received word stalled");
            fetch(0); if (wait_edges != 0) $fatal(1,"other way hit blocked");
            fetch('h40c); if (wait_edges == 0) $fatal(1,"missing word returned");
            drain;
            if (reads != 12) $fatal(1,"unexpected refill or replacement");
            fetch('h200); if (!wait_edges) $fatal(1,"wrong victim");
            fetch(0);                       // accesses the evicted line mid-fill
            drain;
            if (reads != 20) $fatal(1,"deferred miss lost or duplicated");
            if (LAT == 4 && II == 2 && !simultaneous) $fatal(1,"no overlapping handshake");
            fetch('h180); reset_cache;
            fetch('h180); drain;
            if (reads != 4) $fatal(1,"reset left partial state");
        end
        $display("PASS early_restart_tb");
        $finish;
    end
    initial #100000 $fatal(1,"timeout");
endmodule
