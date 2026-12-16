`default_nettype none
`timescale 1ns/1ns

// GPU (top level)
// Wires every unit together:
//
//   host ──▶ DCR (thread_count) ──▶ dispatcher ──▶ cores 0..NUM_CORES-1
//                                                    │ fetchers      │ LSUs
//                                                    ▼               ▼
//                                     program-memory controller   data-memory controller
//                                                    │               │
//                                                    ▼               ▼
//                                          external program mem   external data mem
//
// The cores expose per-thread signals as unpacked arrays, while the
// controllers take flattened (packed) buses. The generate loop below is the
// glue: core i, lane j becomes data-memory consumer i*THREADS_PER_BLOCK + j,
// and core i's fetcher becomes program-memory consumer i.
module gpu #(
    parameter NUM_CORES                = 2,
    parameter THREADS_PER_BLOCK        = 4,
    parameter PROGRAM_MEM_ADDR_BITS    = 8,
    parameter PROGRAM_MEM_DATA_BITS    = 16,
    parameter PROGRAM_MEM_NUM_CHANNELS = 1,
    parameter DATA_MEM_ADDR_BITS       = 8,
    parameter DATA_MEM_DATA_BITS       = 8,
    parameter DATA_MEM_NUM_CHANNELS    = 4
) (
    input  wire clock,
    input  wire reset,

    // Kernel launch
    input  wire start,                             // Host: run the kernel (hold high until done)
    output wire done,                              // Every block has finished

    // Device control register write port
    input  wire       device_control_write_enable,
    input  wire [7:0] device_control_data,         // Kernel thread count

    // External program memory (read-only)
    output wire [PROGRAM_MEM_NUM_CHANNELS-1:0]                       program_mem_read_valid,
    output wire [PROGRAM_MEM_NUM_CHANNELS*PROGRAM_MEM_ADDR_BITS-1:0] program_mem_read_address,
    input  wire [PROGRAM_MEM_NUM_CHANNELS-1:0]                       program_mem_read_ready,
    input  wire [PROGRAM_MEM_NUM_CHANNELS*PROGRAM_MEM_DATA_BITS-1:0] program_mem_read_data,

    // External data memory
    output wire [DATA_MEM_NUM_CHANNELS-1:0]                    data_mem_read_valid,
    output wire [DATA_MEM_NUM_CHANNELS*DATA_MEM_ADDR_BITS-1:0] data_mem_read_address,
    input  wire [DATA_MEM_NUM_CHANNELS-1:0]                    data_mem_read_ready,
    input  wire [DATA_MEM_NUM_CHANNELS*DATA_MEM_DATA_BITS-1:0] data_mem_read_data,
    output wire [DATA_MEM_NUM_CHANNELS-1:0]                    data_mem_write_valid,
    output wire [DATA_MEM_NUM_CHANNELS*DATA_MEM_ADDR_BITS-1:0] data_mem_write_address,
    output wire [DATA_MEM_NUM_CHANNELS*DATA_MEM_DATA_BITS-1:0] data_mem_write_data,
    input  wire [DATA_MEM_NUM_CHANNELS-1:0]                    data_mem_write_ready
);

    localparam NUM_LSUS = NUM_CORES * THREADS_PER_BLOCK;   // data-memory consumers

    // ---- Device control register ----
    wire [7:0] thread_count;

    dcr dcr_unit (
        .clock        (clock),
        .reset        (reset),
        .write_enable (device_control_write_enable),
        .write_data   (device_control_data),
        .lock         (start && !done),          // no reconfiguring mid-kernel
        .thread_count (thread_count)
    );

    // ---- Dispatcher ----
    wire                               core_start        [NUM_CORES-1:0];
    wire                               core_reset        [NUM_CORES-1:0];
    wire                               core_done         [NUM_CORES-1:0];
    wire [7:0]                         core_block_id     [NUM_CORES-1:0];
    wire [$clog2(THREADS_PER_BLOCK):0] core_thread_count [NUM_CORES-1:0];

    dispatcher #(
        .NUM_CORES         (NUM_CORES),
        .THREADS_PER_BLOCK (THREADS_PER_BLOCK)
    ) dispatch_unit (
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

    // ---- Flattened consumer buses (one slot per fetcher / per LSU) ----
    wire [NUM_CORES-1:0]                       fetcher_read_valid;
    wire [NUM_CORES*PROGRAM_MEM_ADDR_BITS-1:0] fetcher_read_address;
    wire [NUM_CORES-1:0]                       fetcher_read_ready;
    wire [NUM_CORES*PROGRAM_MEM_DATA_BITS-1:0] fetcher_read_data;

    wire [NUM_LSUS-1:0]                    lsu_read_valid;
    wire [NUM_LSUS*DATA_MEM_ADDR_BITS-1:0] lsu_read_address;
    wire [NUM_LSUS-1:0]                    lsu_read_ready;
    wire [NUM_LSUS*DATA_MEM_DATA_BITS-1:0] lsu_read_data;
    wire [NUM_LSUS-1:0]                    lsu_write_valid;
    wire [NUM_LSUS*DATA_MEM_ADDR_BITS-1:0] lsu_write_address;
    wire [NUM_LSUS*DATA_MEM_DATA_BITS-1:0] lsu_write_data;
    wire [NUM_LSUS-1:0]                    lsu_write_ready;

    // ---- Program-memory controller: consumers = one fetcher per core ----
    controller #(
        .ADDR_BITS     (PROGRAM_MEM_ADDR_BITS),
        .DATA_BITS     (PROGRAM_MEM_DATA_BITS),
        .NUM_CONSUMERS (NUM_CORES),
        .NUM_CHANNELS  (PROGRAM_MEM_NUM_CHANNELS)
    ) program_mem_controller (
        .clock                  (clock),
        .reset                  (reset),
        .consumer_read_valid    (fetcher_read_valid),
        .consumer_read_address  (fetcher_read_address),
        .consumer_read_ready    (fetcher_read_ready),
        .consumer_read_data     (fetcher_read_data),
        // Program memory is read-only: the write side is tied off
        .consumer_write_valid   ({NUM_CORES{1'b0}}),
        .consumer_write_address ({(NUM_CORES*PROGRAM_MEM_ADDR_BITS){1'b0}}),
        .consumer_write_data    ({(NUM_CORES*PROGRAM_MEM_DATA_BITS){1'b0}}),
        .consumer_write_ready   (),
        .mem_read_valid         (program_mem_read_valid),
        .mem_read_address       (program_mem_read_address),
        .mem_read_ready         (program_mem_read_ready),
        .mem_read_data          (program_mem_read_data),
        .mem_write_valid        (),
        .mem_write_address      (),
        .mem_write_data         (),
        .mem_write_ready        ({PROGRAM_MEM_NUM_CHANNELS{1'b0}})
    );

    // ---- Data-memory controller: consumers = every thread's LSU ----
    controller #(
        .ADDR_BITS     (DATA_MEM_ADDR_BITS),
        .DATA_BITS     (DATA_MEM_DATA_BITS),
        .NUM_CONSUMERS (NUM_LSUS),
        .NUM_CHANNELS  (DATA_MEM_NUM_CHANNELS)
    ) data_mem_controller (
        .clock                  (clock),
        .reset                  (reset),
        .consumer_read_valid    (lsu_read_valid),
        .consumer_read_address  (lsu_read_address),
        .consumer_read_ready    (lsu_read_ready),
        .consumer_read_data     (lsu_read_data),
        .consumer_write_valid   (lsu_write_valid),
        .consumer_write_address (lsu_write_address),
        .consumer_write_data    (lsu_write_data),
        .consumer_write_ready   (lsu_write_ready),
        .mem_read_valid         (data_mem_read_valid),
        .mem_read_address       (data_mem_read_address),
        .mem_read_ready         (data_mem_read_ready),
        .mem_read_data          (data_mem_read_data),
        .mem_write_valid        (data_mem_write_valid),
        .mem_write_address      (data_mem_write_address),
        .mem_write_data         (data_mem_write_data),
        .mem_write_ready        (data_mem_write_ready)
    );

    // ---- Cores, plus the array <-> flattened-bus glue ----
    genvar i, j;
    generate
        for (i = 0; i < NUM_CORES; i = i + 1) begin : cores
            // This core's per-thread data-memory signals (core.sv's array style)
            wire                          read_valid    [THREADS_PER_BLOCK-1:0];
            wire [DATA_MEM_ADDR_BITS-1:0] read_address  [THREADS_PER_BLOCK-1:0];
            wire                          read_ready    [THREADS_PER_BLOCK-1:0];
            wire [DATA_MEM_DATA_BITS-1:0] read_data     [THREADS_PER_BLOCK-1:0];
            wire                          write_valid   [THREADS_PER_BLOCK-1:0];
            wire [DATA_MEM_ADDR_BITS-1:0] write_address [THREADS_PER_BLOCK-1:0];
            wire [DATA_MEM_DATA_BITS-1:0] write_data    [THREADS_PER_BLOCK-1:0];
            wire                          write_ready   [THREADS_PER_BLOCK-1:0];

            // Lane j of core i is data-memory consumer i*THREADS_PER_BLOCK + j
            for (j = 0; j < THREADS_PER_BLOCK; j = j + 1) begin : lanes
                localparam integer K = i * THREADS_PER_BLOCK + j;

                // Core -> controller (requests)
                assign lsu_read_valid[K]                                        = read_valid[j];
                assign lsu_read_address[K*DATA_MEM_ADDR_BITS +: DATA_MEM_ADDR_BITS]  = read_address[j];
                assign lsu_write_valid[K]                                       = write_valid[j];
                assign lsu_write_address[K*DATA_MEM_ADDR_BITS +: DATA_MEM_ADDR_BITS] = write_address[j];
                assign lsu_write_data[K*DATA_MEM_DATA_BITS +: DATA_MEM_DATA_BITS]    = write_data[j];

                // Controller -> core (responses)
                assign read_ready[j]  = lsu_read_ready[K];
                assign read_data[j]   = lsu_read_data[K*DATA_MEM_DATA_BITS +: DATA_MEM_DATA_BITS];
                assign write_ready[j] = lsu_write_ready[K];
            end

            core #(
                .THREADS_PER_BLOCK     (THREADS_PER_BLOCK),
                .PROGRAM_MEM_ADDR_BITS (PROGRAM_MEM_ADDR_BITS),
                .PROGRAM_MEM_DATA_BITS (PROGRAM_MEM_DATA_BITS),
                .DATA_MEM_ADDR_BITS    (DATA_MEM_ADDR_BITS),
                .DATA_MEM_DATA_BITS    (DATA_MEM_DATA_BITS)
            ) core_unit (
                .clock                    (clock),
                // Global reset, or the dispatcher parking this core between blocks
                .reset                    (reset || core_reset[i]),
                .start                    (core_start[i]),
                .done                     (core_done[i]),
                .block_id                 (core_block_id[i]),
                .thread_count             (core_thread_count[i]),

                // Core i's fetcher is program-memory consumer i
                .program_mem_read_valid   (fetcher_read_valid[i]),
                .program_mem_read_address (fetcher_read_address[i*PROGRAM_MEM_ADDR_BITS +: PROGRAM_MEM_ADDR_BITS]),
                .program_mem_read_ready   (fetcher_read_ready[i]),
                .program_mem_read_data    (fetcher_read_data[i*PROGRAM_MEM_DATA_BITS +: PROGRAM_MEM_DATA_BITS]),

                .data_mem_read_valid      (read_valid),
                .data_mem_read_address    (read_address),
                .data_mem_read_ready      (read_ready),
                .data_mem_read_data       (read_data),
                .data_mem_write_valid     (write_valid),
                .data_mem_write_address   (write_address),
                .data_mem_write_data      (write_data),
                .data_mem_write_ready     (write_ready)
            );
        end
    endgenerate

endmodule
