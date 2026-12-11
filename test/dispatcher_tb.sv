`default_nettype none
`timescale 1ns/1ns

// DISPATCHER TESTBENCH
// Drives the dispatcher with mock cores. Mock core k "runs" a block for
// 3 + 4*k cycles and then raises done, so the cores finish at different times
// and a freed core must pick up the next block. Every launch is logged by
// block_id, and each kernel checks that:
//   - every block was launched exactly once and no extra blocks were launched
//   - each block got the right thread_count (full, or the leftover for the last)
//   - done rises only after every block has finished, and cores end parked
module dispatcher_tb;
    localparam NUM_CORES         = 2;
    localparam THREADS_PER_BLOCK = 4;

    reg        clock;
    reg        reset;
    reg        start;
    reg  [7:0] thread_count;
    wire       done;

    reg        core_done         [NUM_CORES-1:0];
    wire       core_start        [NUM_CORES-1:0];
    wire       core_reset        [NUM_CORES-1:0];
    wire [7:0] core_block_id     [NUM_CORES-1:0];
    wire [2:0] core_thread_count [NUM_CORES-1:0];

    dispatcher #(
        .NUM_CORES         (NUM_CORES),
        .THREADS_PER_BLOCK (THREADS_PER_BLOCK)
    ) uut (
        .clock             (clock),
        .reset             (reset),
        .start             (start),
        .thread_count      (thread_count),
        .core_done         (core_done),
        .core_start        (core_start),
        .core_reset        (core_reset),
        .core_block_id     (core_block_id),
        .core_thread_count (core_thread_count),
        .done              (done)
    );

    // Clock: 10ns period
    always #5 clock = ~clock;

    // ----- Launch log, indexed by block_id -----
    integer launches      [0:255];   // times this block was launched
    integer block_threads [0:255];   // thread_count it was launched with
    integer served_by     [0:255];   // which core ran it
    integer completions;             // blocks the mock cores have finished
    integer busy_cycles   [NUM_CORES-1:0];

    // ----- Mock cores -----
    integer k;
    always @(posedge clock) begin
        for (k = 0; k < NUM_CORES; k = k + 1) begin
            if (reset || core_reset[k]) begin
                core_done[k]   <= 1'b0;
                busy_cycles[k] <= 0;
            end else if (core_start[k] && !core_done[k]) begin
                if (busy_cycles[k] == 0) begin
                    // First cycle of a new block: log the launch
                    launches[core_block_id[k]]      = launches[core_block_id[k]] + 1;
                    block_threads[core_block_id[k]] = core_thread_count[k];
                    served_by[core_block_id[k]]     = k;
                end
                if (busy_cycles[k] >= 3 + 4 * k) begin
                    core_done[k] <= 1'b1;
                    completions  = completions + 1;
                end else begin
                    busy_cycles[k] <= busy_cycles[k] + 1;
                end
            end
        end
    end

    integer tests_passed = 0;
    integer tests_failed = 0;
    integer guard;
    integer b;
    integer total_launches;
    integer thread_sum;
    integer ok;

    task check_signal;
        input integer actual;
        input integer expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                $display("[PASS] %s", label);
                tests_passed = tests_passed + 1;
            end else begin
                $display("[FAIL] %s: expected %0d, got %0d", label, expected, actual);
                tests_failed = tests_failed + 1;
            end
        end
    endtask

    // Reset everything, launch a kernel of n threads, run until done
    task run_kernel;
        input [7:0] n;
        begin
            start = 0;
            reset = 1;
            thread_count = n;
            completions = 0;
            for (b = 0; b < 256; b = b + 1) begin
                launches[b] = 0; block_threads[b] = -1; served_by[b] = -1;
            end
            #20;
            reset = 0;
            #10;
            start = 1;

            guard = 0;
            while (done !== 1'b1 && guard < 2000) begin
                #10;
                guard = guard + 1;
            end
            $display("\n--- %0d threads finished (guard = %0d cycles) ---", n, guard);
        end
    endtask

    // Check a finished kernel of n threads against the launch log
    task check_kernel;
        input [7:0] n;
        input integer expected_blocks;
        begin
            check_signal(done, 1, "done asserted");
            check_signal(completions, expected_blocks, "all blocks finished before done");

            // Each block launched exactly once, nothing beyond the last block
            ok = 1;
            total_launches = 0;
            thread_sum = 0;
            for (b = 0; b < 256; b = b + 1) begin
                total_launches = total_launches + launches[b];
                if (b < expected_blocks) begin
                    if (launches[b] != 1) ok = 0;
                    thread_sum = thread_sum + block_threads[b];
                end else if (launches[b] != 0) ok = 0;
            end
            check_signal(ok, 1, "each block launched exactly once");
            check_signal(total_launches, expected_blocks, "total launches");
            check_signal(thread_sum, n, "thread counts add up to kernel size");

            // Cores end parked in reset with start low
            ok = 1;
            for (b = 0; b < NUM_CORES; b = b + 1)
                if (core_reset[b] !== 1'b1 || core_start[b] !== 1'b0) ok = 0;
            check_signal(ok, 1, "all cores parked after done");
        end
    endtask

    initial begin
        $dumpfile("dispatcher_tb.vcd");
        $dumpvars(0, dispatcher_tb);

        clock        = 0;
        reset        = 1;
        start        = 0;
        thread_count = 0;
        completions  = 0;
        for (b = 0; b < 256; b = b + 1) launches[b] = 0;

        $display("\n========================================");
        $display("Dispatcher Testbench Starting");
        $display("========================================\n");

        // ==========================================
        // Reset and idle behaviour
        // ==========================================
        $display("--- Reset / idle ---\n");
        #20;
        check_signal(done,          0, "Reset: done = 0");
        check_signal(core_reset[0], 1, "Reset: core 0 parked");
        check_signal(core_reset[1], 1, "Reset: core 1 parked");
        check_signal(core_start[0], 0, "Reset: core 0 not started");

        // Without start, nothing is dispatched
        reset = 0;
        thread_count = 8'd10;
        #50;
        check_signal(core_start[0], 0, "No start: core 0 stays idle");
        check_signal(core_reset[1], 1, "No start: core 1 stays parked");
        check_signal(done,          0, "No start: done stays 0");

        // ==========================================
        // 10 threads -> blocks of 4, 4, 2
        // ==========================================
        run_kernel(8'd10);
        check_kernel(8'd10, 3);
        check_signal(block_threads[0], 4, "block 0 has 4 threads");
        check_signal(block_threads[1], 4, "block 1 has 4 threads");
        check_signal(block_threads[2], 2, "block 2 (last) has 2 threads");
        check_signal(served_by[0], 0, "block 0 -> core 0");
        check_signal(served_by[1], 1, "block 1 -> core 1");
        check_signal(served_by[2], 0, "block 2 -> core 0 (finished first)");

        // done is sticky while start stays high
        #50;
        check_signal(done, 1, "done stays high");

        // ==========================================
        // 8 threads -> exactly 2 full blocks
        // ==========================================
        run_kernel(8'd8);
        check_kernel(8'd8, 2);
        check_signal(block_threads[1], 4, "block 1 is full (no leftover)");

        // ==========================================
        // 3 threads -> 1 partial block, core 1 never used
        // ==========================================
        run_kernel(8'd3);
        check_kernel(8'd3, 1);
        check_signal(block_threads[0], 3, "single block has 3 threads");
        check_signal(served_by[0], 0, "single block -> core 0");

        // ==========================================
        // 0 threads -> done immediately, nothing launched
        // ==========================================
        run_kernel(8'd0);
        check_kernel(8'd0, 0);

        // ==========================================
        // 255 threads -> 64 blocks, last has 3
        // ==========================================
        run_kernel(8'd255);
        check_kernel(8'd255, 64);
        check_signal(block_threads[63], 3, "block 63 (last) has 3 threads");

        // ==========================================
        // Summary
        // ==========================================
        #20;
        $display("\n========================================");
        $display("Test Summary");
        $display("========================================");
        $display("Passed: %d", tests_passed);
        $display("Failed: %d", tests_failed);
        $display("========================================\n");

        if (tests_failed == 0)
            $display("ALL TESTS PASSED!\n");
        else
            $display("SOME TESTS FAILED!\n");

        $finish;
    end

endmodule
