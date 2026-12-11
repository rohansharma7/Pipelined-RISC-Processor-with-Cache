`timescale 1ns/1ps

module dcache_handshake_hart_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    wire imem_ready, imem_valid, imem_ren;
    wire [31:0] imem_addr, imem_rdata;
    wire dmem_ready, dmem_valid, dmem_ren, dmem_wen;
    wire [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    wire [3:0] dmem_mask;
    wire retired, retire_trap, retire_halt;
    wire [31:0] retire_pc, retire_npc, retire_inst, retire_wdata;
    wire [4:0] retire_rd;

    memory #(.SIZE(1024), .LATENCY(4), .INTERVAL(2)) imem (
        .i_clk(clk), .i_rst(rst), .o_ready(imem_ready),
        .i_addr(imem_addr), .i_ren(imem_ren), .i_wen(1'b0),
        .i_mask(4'hf), .i_wdata(32'd0), .o_valid(imem_valid),
        .o_rdata(imem_rdata)
    );

    memory #(.SIZE(1024), .LATENCY(4), .INTERVAL(2)) dmem (
        .i_clk(clk), .i_rst(rst), .o_ready(dmem_ready),
        .i_addr(dmem_addr), .i_ren(dmem_ren), .i_wen(dmem_wen),
        .i_mask(dmem_mask), .i_wdata(dmem_wdata),
        .o_valid(dmem_valid), .o_rdata(dmem_rdata)
    );

    hart #(.DCACHE_EARLY_RESTART_ENABLE(1'b0)) dut (
        .i_clk(clk), .i_rst(rst),
        .i_imem_ready(imem_ready), .o_imem_raddr(imem_addr),
        .o_imem_ren(imem_ren), .i_imem_valid(imem_valid),
        .i_imem_rdata(imem_rdata),
        .i_dmem_ready(dmem_ready), .o_dmem_addr(dmem_addr),
        .o_dmem_ren(dmem_ren), .o_dmem_wen(dmem_wen),
        .o_dmem_wdata(dmem_wdata), .o_dmem_mask(dmem_mask),
        .i_dmem_valid(dmem_valid), .i_dmem_rdata(dmem_rdata),
        .o_retire_valid(retired), .o_retire_trap(retire_trap),
        .o_retire_halt(retire_halt), .o_retire_pc(retire_pc),
        .o_retire_next_pc(retire_npc), .o_retire_inst(retire_inst),
        .o_retire_rd_waddr(retire_rd), .o_retire_rd_wdata(retire_wdata)
    );

    integer cycles = 0;
    integer held_redirects = 0;
    integer retire_count = 0;
    reg [31:0] observed_pc [0:7];
    reg txn_outstanding = 1'b0;
    reg txn_is_store = 1'b0;
    reg txn_store_enqueued = 1'b0;
    reg [31:0] txn_pc = 32'd0;
    reg [31:0] txn_inst = 32'd0;
    reg [31:0] txn_addr = 32'd0;

    always @(posedge clk) begin
        if (rst) begin
            cycles <= 0;
            held_redirects <= 0;
            retire_count <= 0;
            txn_outstanding <= 1'b0;
            txn_is_store <= 1'b0;
            txn_store_enqueued <= 1'b0;
            txn_pc <= 32'd0;
            txn_inst <= 32'd0;
            txn_addr <= 32'd0;
        end else begin
            cycles <= cycles + 1;
            if (dut.mem_stall && dut.fetch_redirect)
                held_redirects <= held_redirects + 1;
            if (dut.dcache_req_accept && txn_outstanding)
                $fatal(1, "D-cache accepted a second processor transaction while one was outstanding");
            if (dut.dcache_op_complete &&
                !(txn_outstanding || dut.dcache_req_accept))
                $fatal(1, "D-cache completed a processor transaction without acceptance");
            if (dut.dcache_op_complete && dut.i_dcache.o_busy &&
                !dut.i_dcache.o_early_complete)
                $fatal(1, "D-cache reported completion while busy without early completion");
            if (txn_outstanding &&
                (!dut.valid_mem || dut.pc_mem !== txn_pc ||
                 dut.inst_mem !== txn_inst || dut.dmem_addr !== txn_addr))
                $fatal(1, "MEM transaction identity changed before completion");
            if (dut.valid_wb && dut.reg_wen_wb && dut.wb_sel_wb == 2'b01 &&
                !dut.trap_wb && (^dut.loaded_data_wb === 1'bx))
                $fatal(1, "load advanced into WB without valid data");
            if (txn_outstanding && txn_is_store && dut.dcache_op_complete &&
                !(txn_store_enqueued || dut.i_dcache.store_ok))
                $fatal(1, "store completed without write-through FIFO enqueue");
            if (dut.dcache_req_accept && dut.dmem_wen && dut.dcache_op_complete &&
                !dut.i_dcache.store_ok)
                $fatal(1, "same-cycle store completion without FIFO enqueue");

            if (dut.dcache_op_complete) begin
                txn_outstanding <= 1'b0;
                txn_store_enqueued <= 1'b0;
            end else if (dut.dcache_req_accept) begin
                txn_outstanding <= 1'b1;
                txn_is_store <= dut.dmem_wen;
                txn_store_enqueued <= dut.i_dcache.store_ok;
                txn_pc <= dut.pc_mem;
                txn_inst <= dut.inst_mem;
                txn_addr <= dut.dmem_addr;
            end else if (txn_outstanding && dut.i_dcache.store_ok) begin
                txn_store_enqueued <= 1'b1;
            end

            if (retired) begin
                if (retire_trap)
                    $fatal(1, "unexpected trap at PC %h", retire_pc);
                observed_pc[retire_count] <= retire_pc;
                retire_count <= retire_count + 1;
                if (retire_halt) begin
                    if (retire_count != 3 ||
                        observed_pc[0] !== 32'h00000000 ||
                        observed_pc[1] !== 32'h00000004 ||
                        observed_pc[2] !== 32'h0000000c ||
                        retire_pc !== 32'h00000010)
                        $fatal(1, "branch redirect retired an incorrect instruction sequence");
                    if (held_redirects == 0)
                        $fatal(1, "did not observe branch redirect during MEM stall");
                    if (dut.i_rf.register_file[2] !== 32'h12345678)
                        $fatal(1, "load result was not written correctly before branch retirement");
                    $display("PASS: branch redirect held during blocking D-cache transaction");
                    $finish;
                end
            end
            if (cycles > 1000)
                $fatal(1, "hart transaction test timed out");
        end
    end

    integer b;
    initial begin
        for (b = 0; b < 1024; b = b + 1) begin
            imem.mem[b] = 8'd0;
            dmem.mem[b] = 8'd0;
        end

        imem.mem[0] = 8'h03; imem.mem[1] = 8'h21;
        imem.mem[2] = 8'h00; imem.mem[3] = 8'h00; // lw x2,0(x0)
        imem.mem[4] = 8'h63; imem.mem[5] = 8'h04;
        imem.mem[6] = 8'h00; imem.mem[7] = 8'h00; // beq x0,x0,+8
        imem.mem[8] = 8'h93; imem.mem[9] = 8'h01;
        imem.mem[10] = 8'h10; imem.mem[11] = 8'h00; // wrong path addi x3,x0,1
        imem.mem[12] = 8'h13; imem.mem[13] = 8'h02;
        imem.mem[14] = 8'h20; imem.mem[15] = 8'h00; // target addi x4,x0,2
        imem.mem[16] = 8'h73; imem.mem[17] = 8'h00;
        imem.mem[18] = 8'h10; imem.mem[19] = 8'h00; // ebreak

        dmem.mem[0] = 8'h78;
        dmem.mem[1] = 8'h56;
        dmem.mem[2] = 8'h34;
        dmem.mem[3] = 8'h12;

        repeat (3) @(negedge clk);
        rst = 1'b0;
        dut.i_icache.valid0[0] = 1'b1;
        dut.i_icache.tags0[0] = 23'd0;
        dut.i_icache.datas0[0][0] = 32'h00002103;
        dut.i_icache.datas0[0][1] = 32'h00000463;
        dut.i_icache.datas0[0][2] = 32'h00100193;
        dut.i_icache.datas0[0][3] = 32'h00200213;
        dut.i_icache.valid0[1] = 1'b1;
        dut.i_icache.tags0[1] = 23'd0;
        dut.i_icache.datas0[1][0] = 32'h00100073;
    end
endmodule
