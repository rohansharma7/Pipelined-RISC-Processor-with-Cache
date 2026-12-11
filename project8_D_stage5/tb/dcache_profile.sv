`timescale 1ns/1ps
module dcache_profile #(
    parameter LAT=4,
    parameter II=2,
    parameter DCACHE_EARLY_RESTART_ENABLE=0,
    parameter LOADONLY_METRICS_ENABLE=0
);
    reg clk=0, rst=1;
    always #5 clk=~clk;
    wire ir, iv, dr, dv, rd, wr, fetch, retired, trap, halt;
    wire [31:0] ia, idata, da, rdata, wdata, pc, npc, inst, wb;
    wire [4:0] dest;
    wire [3:0] mask;
    memory #(.SIZE(16384),.LATENCY(LAT),.INTERVAL(II)) imem
        (.i_clk(clk),.i_rst(rst),.o_ready(ir),.i_addr(ia),.i_ren(fetch),.i_wen(1'b0),
         .i_mask(4'hf),.i_wdata(32'd0),.o_valid(iv),.o_rdata(idata));
    memory #(.SIZE(4096),.LATENCY(LAT),.INTERVAL(II)) dmem
        (.i_clk(clk),.i_rst(rst),.o_ready(dr),.i_addr(da),.i_ren(rd),.i_wen(wr),
         .i_mask(mask),.i_wdata(wdata),.o_valid(dv),.o_rdata(rdata));
    hart #(.EARLY_RESTART_ENABLE(1'b1),
           .DCACHE_EARLY_RESTART_ENABLE(DCACHE_EARLY_RESTART_ENABLE)) h
        (.i_clk(clk),.i_rst(rst),.o_imem_raddr(ia),.o_imem_ren(fetch),.i_imem_ready(ir),
         .i_imem_valid(iv),.i_imem_rdata(idata),.o_dmem_addr(da),.o_dmem_ren(rd),
         .o_dmem_wen(wr),.o_dmem_mask(mask),.o_dmem_wdata(wdata),.i_dmem_ready(dr),
         .i_dmem_valid(dv),.i_dmem_rdata(rdata),.o_retire_valid(retired),
         .o_retire_trap(trap),.o_retire_halt(halt),.o_retire_pc(pc),.o_retire_next_pc(npc),
         .o_retire_inst(inst),.o_retire_rd_waddr(dest),.o_retire_rd_wdata(wb));
    `define DC h.i_dcache
    wire ifwait=h.icache_busy && (h.send_req || h.req_pending);
    integer cycles=0, memwait=0, ifcycles=0, overlap=0, deps=0, redirects=0;
    integer reads=0, writes=0, occupancy=0, peak=0, full=0, blocked=0, lost=0;
    integer nret=0, i, dcache_demands=0, dcache_accepts=0, dcache_completions=0;
    integer backing_load_misses=0, backing_miss_latency_sum=0;
    integer early_completions=0, early_offset0=0, early_offset1=0;
    integer early_offset2=0, early_offset3=0, background_after_early=0;
    integer younger_load_wait=0, nonmem_exmem_background=0;
    integer nonmem_memwb_background=0, retired_background=0;
    integer original_retired_background=0, younger_retired_background=0;
    integer branches_background=0, redirects_background=0;
    integer active_miss_start_cycle=0;
    reg active_backing_load_miss=0;
    reg [31:0] active_backing_miss_pc=0;
    reg measuring=1;
    reg [7:0] expected[0:4095];
    initial begin
        $readmemh("inst.hex",imem.mem);
        $readmemh("data.hex",dmem.mem);
        $readmemh("expected.hex",expected);
        repeat(3) @(negedge clk);
        rst=0;
    end
    always @(posedge clk) if (!rst && measuring) begin
        cycles++;
        if (cycles>200000) $fatal(1,"execution timeout");
        memwait+=h.mem_stall; ifcycles+=ifwait; overlap+=(ifwait && h.mem_stall);
        deps+=(h.ifid_hold && !h.mem_stall);
        redirects+=(h.fetch_redirect && !h.mem_stall && !h.target_misaligned_ex);
        reads+=(rd && dr); writes+=(wr && dr);
        occupancy+=`DC.buf_count;
        if (`DC.buf_count>peak) peak=`DC.buf_count;
        full+=`DC.buf_full;
        blocked+=(`DC.lookup && `DC.hit && `DC.i_req_wen && !`DC.buf_room);
        lost+=(`DC.refill_req && `DC.buf_send);
        if (h.dcache_req_accept) dcache_accepts++;
        if (h.dcache_op_complete) dcache_completions++;
        if (`DC.start_refill && h.dcache_req_accept && !`DC.i_req_wen) begin
            backing_load_misses++;
            active_backing_load_miss=1;
            active_miss_start_cycle=cycles;
            active_backing_miss_pc=h.pc_mem;
        end
        if (h.dcache_op_complete && active_backing_load_miss) begin
            backing_miss_latency_sum += cycles-active_miss_start_cycle;
            active_backing_load_miss=0;
        end
        if (h.dcache_early_complete) begin
            early_completions++;
            case (`DC.refill_word)
                2'd0: early_offset0++;
                2'd1: early_offset1++;
                2'd2: early_offset2++;
                2'd3: early_offset3++;
            endcase
        end
        if ((`DC.curr_state==2'd1 || `DC.curr_state==2'd2) && `DC.early_done) begin
            background_after_early++;
            if (h.dcache_req_present && !h.dcache_req_accept && !h.dmem_sent)
                younger_load_wait++;
            if (!h.mem_stall && h.valid_ex && !h.mem_read_en_ex &&
                !h.mem_wr_en_ex && !h.ebreak_ex && !h.exmem_flush)
                nonmem_exmem_background++;
            if (!h.mem_stall && h.valid_mem && !h.mem_read_en_mem &&
                !h.mem_wr_en_mem && !h.ebreak_mem)
                nonmem_memwb_background++;
            if ((h.is_branch_ex || h.is_jal_ex || h.is_jalr_ex) &&
                !h.target_misaligned_ex)
                branches_background++;
            if (h.fetch_redirect && !h.target_misaligned_ex)
                redirects_background++;
        end
        if (`DC.lookup && (`DC.i_req_ren || `DC.i_req_wen)) begin
            dcache_demands++;
            $display("A %h %b %b %b %b %b %h",`DC.i_req_addr,`DC.i_req_wen,`DC.hit,
                     `DC.victim_restore,`DC.i_victim.i_insert && !`DC.i_victim.take_hit,
                     `DC.victim_restore && `DC.evicted_valid,
                     `DC.evicted_valid ? {`DC.evicted_tag,`DC.req_set} : 28'd0);
        end
        if (retired) begin
            if (trap) $fatal(1,"trap at %h",pc);
            nret++;
            if ((`DC.curr_state==2'd1 || `DC.curr_state==2'd2) && `DC.early_done) begin
                retired_background++;
                if (pc==active_backing_miss_pc)
                    original_retired_background++;
                else
                    younger_retired_background++;
            end
            $display("R %h %h %h %h %h",pc,npc,inst,dest,dest==0 ? 32'd0 : wb);
            if (halt) begin
                if (dcache_accepts != dcache_demands ||
                    dcache_completions != dcache_demands)
                    $fatal(1, "D-cache transactions accepted/completed %0d/%0d for %0d demands",
                           dcache_accepts, dcache_completions, dcache_demands);
                measuring=0;
                $display("M %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                         cycles,nret,memwait,ifcycles,overlap,deps,redirects,reads,writes,
                         occupancy,peak,full,blocked,lost);
                if (LOADONLY_METRICS_ENABLE)
                    $display("P %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                             backing_load_misses,early_completions,
                             early_offset0,early_offset1,early_offset2,early_offset3,
                             backing_miss_latency_sum,background_after_early,
                             younger_load_wait,nonmem_exmem_background,
                             nonmem_memwb_background,retired_background,
                             original_retired_background,younger_retired_background,
                             branches_background,redirects_background,ifcycles,deps);
            end
        end
    end
    initial begin
        wait(!measuring);
        // Check backing bytes after queued writes commit, outside the CPI window.
        repeat(5*II+LAT+2) @(negedge clk);
        for(i=0;i<4096;i++) if(dmem.mem[i] !== expected[i]) $fatal(1,"data mismatch at %h",i);
        $display("PASS"); $finish;
    end
    `undef DC
endmodule
