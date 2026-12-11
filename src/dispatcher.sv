`default_nettype none
`timescale 1ns/1ns

// DISPATCHER
// Splits a kernel into blocks and hands them out to the cores. A kernel of
// `thread_count` threads needs ceil(thread_count / THREADS_PER_BLOCK) blocks;
// every block is full except possibly the last, which gets the leftover threads.
//
// Per-core lifecycle (one core shown):
//
//   parked (core_reset=1) --assign block--> running (core_start=1)
//          ^                                        |
//          +------------- core_done=1 --------------+
//
// A core's scheduler stays in DONE until it is reset, so a finished core is
// parked in reset for a cycle, which also clears its registers, before it can
// take the next block. Cores with no block left stay parked. `done` rises once
// every block has finished, and stays high until reset.
module dispatcher #(
    parameter NUM_CORES         = 2,
    parameter THREADS_PER_BLOCK = 4
) (
    input  wire clock,
    input  wire reset,
    input  wire start,                     // Host: launch the kernel (hold high while it runs)
    input  wire [7:0] thread_count,        // Total threads in the kernel (from the device control register)

    // Per-core launch handshake (matches core.sv's start / done / block_id / thread_count)
    input  wire                               core_done         [NUM_CORES-1:0],
    output reg                                core_start        [NUM_CORES-1:0],
    output reg                                core_reset        [NUM_CORES-1:0],
    output reg  [7:0]                         core_block_id     [NUM_CORES-1:0],
    output reg  [$clog2(THREADS_PER_BLOCK):0] core_thread_count [NUM_CORES-1:0],

    output reg done                        // Kernel complete: every block has finished
);

    // Blocks needed to cover every thread (ceiling division)
    wire [7:0] total_blocks = (thread_count + THREADS_PER_BLOCK - 1) / THREADS_PER_BLOCK;

    reg [7:0] blocks_dispatched;   // Blocks handed out so far (also the next block_id)
    reg [7:0] blocks_done;         // Blocks that have finished

    // Scratch copies, updated with blocking `=` so several cores can be
    // served in the same cycle without handing out the same block twice
    integer i;
    integer dispatched_now;
    integer done_now;
    integer remaining;

    always @(posedge clock) begin
        if (reset) begin
            done              <= 1'b0;
            blocks_dispatched <= 8'd0;
            blocks_done       <= 8'd0;
            for (i = 0; i < NUM_CORES; i = i + 1) begin
                core_start[i]        <= 1'b0;
                core_reset[i]        <= 1'b1;   // Park every core until it gets a block
                core_block_id[i]     <= 8'd0;
                core_thread_count[i] <= 0;
            end
        end else if (start && !done) begin
            dispatched_now = blocks_dispatched;
            done_now       = blocks_done;

            for (i = 0; i < NUM_CORES; i = i + 1) begin
                if (core_reset[i]) begin
                    // Parked core: hand it the next block, if one is left
                    if (dispatched_now < total_blocks) begin
                        remaining = thread_count - dispatched_now * THREADS_PER_BLOCK;
                        core_reset[i]        <= 1'b0;
                        core_start[i]        <= 1'b1;
                        core_block_id[i]     <= dispatched_now;
                        core_thread_count[i] <= (remaining > THREADS_PER_BLOCK)
                                                ? THREADS_PER_BLOCK : remaining;
                        dispatched_now       = dispatched_now + 1;
                    end
                end else if (core_start[i] && core_done[i]) begin
                    // Block finished: park the core so it can take another
                    core_start[i] <= 1'b0;
                    core_reset[i] <= 1'b1;
                    done_now      = done_now + 1;
                end
            end

            blocks_dispatched <= dispatched_now;
            blocks_done       <= done_now;
            if (done_now == total_blocks) done <= 1'b1;
        end
    end

endmodule
