`default_nettype none
`timescale 1ns/1ns

// GPU TESTBENCH (end-to-end)
// Runs a real kernel, vector addition C[i] = A[i] + B[i], on the full GPU:
// DCR -> dispatcher -> 2 cores x 4 threads -> memory controllers -> mock memories.
//
// Data memory layout:  A at 0x00, B at 0x20, C at 0x40  (up to 32 elements)
//
//   0: MUL   R0, R13, R14   ; R0 = blockIdx * blockDim
//   1: ADD   R0, R0, R15    ; i  = R0 + threadIdx
//   2: CONST R1, 0x00       ; base of A
//   3: CONST R2, 0x20       ; base of B
//   4: CONST R3, 0x40       ; base of C
//   5: ADD   R4, R1, R0     ; &A[i]
//   6: LDR   R4, R4         ; A[i]
//   7: ADD   R5, R2, R0     ; &B[i]
//   8: LDR   R5, R5         ; B[i]
//   9: ADD   R6, R4, R5     ; A[i] + B[i]
//  10: ADD   R7, R3, R0     ; &C[i]
//  11: STR   R7, R6         ; C[i] = A[i] + B[i]
//  12: RET
//
// Kernels run: 8 threads (2 full blocks, one per core), 13 threads (4 blocks,
// last one partial, so cores are reused) and 1 thread (core 1 never used).
module gpu_tb;
    localparam NUM_CORES         = 2;
    localparam THREADS_PER_BLOCK = 4;
    localparam P_CH              = 1;    // program-memory channels
    localparam D_CH              = 4;    // data-memory channels
    localparam MEM_LATENCY       = 2;    // cycles before a mock memory answers

    localparam A_BASE = 8'h00;
    localparam B_BASE = 8'h20;
    localparam C_BASE = 8'h40;

    reg        clock;
    reg        reset;
    reg        start;
    wire       done;
    reg        dcr_write_enable;
    reg  [7:0] dcr_data;

    wire [P_CH-1:0]    pmem_read_valid;
    wire [P_CH*8-1:0]  pmem_read_address;
    reg  [P_CH-1:0]    pmem_read_ready;
    reg  [P_CH*16-1:0] pmem_read_data;

    wire [D_CH-1:0]   dmem_read_valid;
    wire [D_CH*8-1:0] dmem_read_address;
    reg  [D_CH-1:0]   dmem_read_ready;
    reg  [D_CH*8-1:0] dmem_read_data;
    wire [D_CH-1:0]   dmem_write_valid;
    wire [D_CH*8-1:0] dmem_write_address;
    wire [D_CH*8-1:0] dmem_write_data;
    reg  [D_CH-1:0]   dmem_write_ready;

    gpu #(
        .NUM_CORES                (NUM_CORES),
        .THREADS_PER_BLOCK        (THREADS_PER_BLOCK),
        .PROGRAM_MEM_ADDR_BITS    (8),
        .PROGRAM_MEM_DATA_BITS    (16),
        .PROGRAM_MEM_NUM_CHANNELS (P_CH),
        .DATA_MEM_ADDR_BITS       (8),
        .DATA_MEM_DATA_BITS       (8),
        .DATA_MEM_NUM_CHANNELS    (D_CH)
    ) uut (
        .clock                       (clock),
        .reset                       (reset),
        .start                       (start),
        .done                        (done),
        .device_control_write_enable (dcr_write_enable),
        .device_control_data         (dcr_data),
        .program_mem_read_valid      (pmem_read_valid),
        .program_mem_read_address    (pmem_read_address),
        .program_mem_read_ready      (pmem_read_ready),
        .program_mem_read_data       (pmem_read_data),
        .data_mem_read_valid         (dmem_read_valid),
        .data_mem_read_address       (dmem_read_address),
        .data_mem_read_ready         (dmem_read_ready),
        .data_mem_read_data          (dmem_read_data),
        .data_mem_write_valid        (dmem_write_valid),
        .data_mem_write_address      (dmem_write_address),
        .data_mem_write_data         (dmem_write_data),
        .data_mem_write_ready        (dmem_write_ready)
    );

    // Clock: 10ns period
    always #5 clock = ~clock;

    // Backing memories
    reg [15:0] prog_mem [0:255];
    reg [7:0]  data_mem [0:255];

    // ----- Mock program memory (MEM_LATENCY cycles per read) -----
    integer pcnt [P_CH-1:0];
    integer pc;
    always @(posedge clock) begin
        for (pc = 0; pc < P_CH; pc = pc + 1) begin
            if (reset) begin
                pmem_read_ready[pc] <= 1'b0;
                pcnt[pc]            <= 0;
            end else if (pmem_read_valid[pc] && !pmem_read_ready[pc]) begin
                if (pcnt[pc] >= MEM_LATENCY) begin
                    pmem_read_ready[pc]           <= 1'b1;
                    pmem_read_data[pc*16 +: 16]   <= prog_mem[pmem_read_address[pc*8 +: 8]];
                    pcnt[pc]                      <= 0;
                end else pcnt[pc] <= pcnt[pc] + 1;
            end else begin
                pmem_read_ready[pc] <= 1'b0;
                pcnt[pc]            <= 0;
            end
        end
    end

    // ----- Mock data memory (MEM_LATENCY cycles per read / write) -----
    integer rcnt [D_CH-1:0];
    integer wcnt [D_CH-1:0];
    integer dc;
    integer writes;            // total stores that reached memory
    always @(posedge clock) begin
        for (dc = 0; dc < D_CH; dc = dc + 1) begin
            if (reset) begin
                dmem_read_ready[dc]  <= 1'b0;
                dmem_write_ready[dc] <= 1'b0;
                rcnt[dc] <= 0;
                wcnt[dc] <= 0;
            end else begin
                // read channel
                if (dmem_read_valid[dc] && !dmem_read_ready[dc]) begin
                    if (rcnt[dc] >= MEM_LATENCY) begin
                        dmem_read_ready[dc]        <= 1'b1;
                        dmem_read_data[dc*8 +: 8]  <= data_mem[dmem_read_address[dc*8 +: 8]];
                        rcnt[dc]                   <= 0;
                    end else rcnt[dc] <= rcnt[dc] + 1;
                end else begin
                    dmem_read_ready[dc] <= 1'b0;
                    rcnt[dc]            <= 0;
                end
                // write channel
                if (dmem_write_valid[dc] && !dmem_write_ready[dc]) begin
                    if (wcnt[dc] >= MEM_LATENCY) begin
                        dmem_write_ready[dc]                     <= 1'b1;
                        data_mem[dmem_write_address[dc*8 +: 8]]  <= dmem_write_data[dc*8 +: 8];
                        writes                                    = writes + 1;
                        wcnt[dc]                                 <= 0;
                    end else wcnt[dc] <= wcnt[dc] + 1;
                end else begin
                    dmem_write_ready[dc] <= 1'b0;
                    wcnt[dc]             <= 0;
                end
            end
        end
    end

    integer tests_passed = 0;
    integer tests_failed = 0;
    integer guard;
    integer x;
    integer ok;

    task check_signal;
        input integer actual;
        input integer expected;
        input [511:0] label;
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

    // Reset the GPU (memories keep their contents), clear C, write the DCR,
    // launch, and run until done. If poke_dcr is set, the host tries to
    // rewrite the DCR mid-kernel; the lock must ignore it.
    task run_kernel;
        input [7:0] n;
        input       poke_dcr;
        begin
            start = 0;
            reset = 1;
            writes = 0;
            for (x = 0; x < 32; x = x + 1) data_mem[C_BASE + x] = 8'd0;
            #20;
            reset = 0;

            // Host configures the kernel size
            dcr_write_enable = 1;
            dcr_data         = n;
            #10;
            dcr_write_enable = 0;

            // Launch
            start = 1;
            guard = 0;
            while (done !== 1'b1 && guard < 5000) begin
                #10;
                guard = guard + 1;
                if (poke_dcr && guard == 20) begin
                    dcr_write_enable = 1;
                    dcr_data         = 8'd32;
                end
                if (poke_dcr && guard == 21) dcr_write_enable = 0;
            end
            $display("\n--- %0d-thread kernel finished in %0d cycles ---", n, guard);
        end
    endtask

    // Every element below n must hold A+B; C[n..31] must be untouched
    task check_kernel;
        input [7:0] n;
        begin
            check_signal(done, 1, "done asserted");
            check_signal(writes, n, "one store per thread");

            ok = 1;
            for (x = 0; x < n; x = x + 1)
                if (data_mem[C_BASE + x] !== data_mem[A_BASE + x] + data_mem[B_BASE + x]) begin
                    $display("       C[%0d] = %0d, expected %0d", x, data_mem[C_BASE + x],
                             data_mem[A_BASE + x] + data_mem[B_BASE + x]);
                    ok = 0;
                end
            check_signal(ok, 1, "C[i] = A[i] + B[i] for all i");

            ok = 1;
            for (x = n; x < 32; x = x + 1)
                if (data_mem[C_BASE + x] !== 8'd0) ok = 0;
            check_signal(ok, 1, "C beyond thread_count untouched");
        end
    endtask

    initial begin
        $dumpfile("gpu_tb.vcd");
        $dumpvars(0, gpu_tb);

        // Kernel: vector add
        for (x = 0; x < 256; x = x + 1) prog_mem[x] = 16'h0000;
        prog_mem[0]  = 16'h50DE;   // MUL   R0, R13, R14
        prog_mem[1]  = 16'h300F;   // ADD   R0, R0, R15
        prog_mem[2]  = 16'h9100;   // CONST R1, 0x00
        prog_mem[3]  = 16'h9220;   // CONST R2, 0x20
        prog_mem[4]  = 16'h9340;   // CONST R3, 0x40
        prog_mem[5]  = 16'h3410;   // ADD   R4, R1, R0
        prog_mem[6]  = 16'h7440;   // LDR   R4, R4
        prog_mem[7]  = 16'h3520;   // ADD   R5, R2, R0
        prog_mem[8]  = 16'h7550;   // LDR   R5, R5
        prog_mem[9]  = 16'h3645;   // ADD   R6, R4, R5
        prog_mem[10] = 16'h3730;   // ADD   R7, R3, R0
        prog_mem[11] = 16'h8076;   // STR   R7, R6
        prog_mem[12] = 16'hF000;   // RET

        // Data: A[i] = i, B[i] = 2i + 1  ->  C[i] = 3i + 1
        for (x = 0; x < 256; x = x + 1) data_mem[x] = 8'd0;
        for (x = 0; x < 32; x = x + 1) begin
            data_mem[A_BASE + x] = x;
            data_mem[B_BASE + x] = 2 * x + 1;
        end

        clock            = 0;
        reset            = 1;
        start            = 0;
        dcr_write_enable = 0;
        dcr_data         = 8'd0;
        pmem_read_data   = 0;
        dmem_read_data   = 0;
        writes           = 0;

        $display("\n========================================");
        $display("GPU Testbench Starting");
        $display("========================================");

        // 8 threads: 2 full blocks, one per core, running in parallel
        run_kernel(8'd8, 1'b0);
        check_kernel(8'd8);
        check_signal(data_mem[C_BASE + 7], 22, "C[7] = 7 + 15 = 22");

        // 13 threads: blocks of 4,4,4,1 so cores are reused and the last
        // block is partial. The host also tries to rewrite the DCR mid-kernel.
        run_kernel(8'd13, 1'b1);
        check_kernel(8'd13);
        check_signal(data_mem[C_BASE + 12], 37, "C[12] = 12 + 25 = 37");
        check_signal(uut.thread_count, 13, "DCR ignored mid-kernel write");

        // 1 thread: a single 1-lane block, core 1 never runs
        run_kernel(8'd1, 1'b0);
        check_kernel(8'd1);
        check_signal(data_mem[C_BASE + 0], 1, "C[0] = 0 + 1 = 1");

        // A and B must be unchanged by all of the above
        ok = 1;
        for (x = 0; x < 32; x = x + 1)
            if (data_mem[A_BASE + x] !== x || data_mem[B_BASE + x] !== 2 * x + 1) ok = 0;
        check_signal(ok, 1, "inputs A and B unchanged");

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
