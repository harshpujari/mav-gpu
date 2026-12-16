# GPU (Top Level) - Line by Line Explanation

This document explains `gpu.sv` for learning purposes.

Like `core.sv`, the top level contains no logic of its own. It is a
**structural** module: it creates every unit and wires them together. So this
doc focuses on the connections, and especially on the *glue* between the cores
and the memory controllers.

---

## What the GPU Does

```
                 host
                  │ device_control_write_enable / data, start
                  ▼
   ┌──────────────────────────────────── GPU ─────────────────────────────────────┐
   │  ┌─────┐  thread_count  ┌────────────┐  start/reset/block_id/thread_count    │
   │  │ DCR │───────────────▶│ dispatcher │──────────────┬──────────────┐         │
   │  └─────┘                └────────────┘◀── done ─────┤              │         │
   │                                                     ▼              ▼         │
   │                                                ┌────────┐     ┌────────┐     │
   │                                                │ core 0 │     │ core 1 │     │
   │                                                └─┬────┬─┘     └─┬────┬─┘     │
   │                                         fetcher  │    │ 4 LSUs  │    │       │
   │                       ┌──────────────────────────┘    │         │    │       │
   │                       │  ┌────────────────────────────┼─────────┘    │       │
   │                       ▼  ▼                            ▼              ▼       │
   │              ┌───────────────────┐          ┌──────────────────────────┐     │
   │              │ program-mem ctrl  │          │      data-mem ctrl       │     │
   │              │ 2 consumers       │          │ 8 consumers (2 x 4 LSUs) │     │
   │              └─────────┬─────────┘          └────────────┬─────────────┘     │
   └────────────────────────┼─────────────────────────────────┼───────────────────┘
                            ▼                                 ▼
                  external program memory             external data memory
```

A kernel launch end to end:

1. The host writes the thread count into the **DCR**, then raises `start`.
2. The **dispatcher** splits the threads into blocks and hands one to each core.
3. Each **core** fetches instructions through the **program-memory controller**
   and runs loads/stores through the **data-memory controller**.
4. When a core finishes a block, the dispatcher resets it and gives it the next.
5. When every block has finished, `done` rises.

---

## File Header (Lines 1-2)

```systemverilog
`default_nettype none
`timescale 1ns/1ns
```
Disable implicit nets, set the simulation time unit/precision to 1ns. Standard
boilerplate.

---

## Module Declaration (Lines 19-28)

| Parameter                  | Default | Meaning                                        |
|----------------------------|---------|------------------------------------------------|
| `NUM_CORES`                | 2       | Cores running blocks in parallel               |
| `THREADS_PER_BLOCK`        | 4       | Lanes per core                                 |
| `PROGRAM_MEM_ADDR_BITS`    | 8       | Program memory has 256 instruction slots       |
| `PROGRAM_MEM_DATA_BITS`    | 16      | One 16-bit instruction per slot                |
| `PROGRAM_MEM_NUM_CHANNELS` | 1       | Physical read channels to program memory       |
| `DATA_MEM_ADDR_BITS`       | 8       | Data memory has 256 bytes                      |
| `DATA_MEM_DATA_BITS`       | 8       | 8-bit data                                     |
| `DATA_MEM_NUM_CHANNELS`    | 4       | Physical read/write channels to data memory    |

---

## Ports (Lines 29-55)

| Group                  | Signals                                         | Purpose                          |
|------------------------|-------------------------------------------------|----------------------------------|
| Clock / reset          | `clock`, `reset`                                | Global                           |
| Kernel launch          | `start` in, `done` out                          | Host runs a kernel, waits for it |
| DCR write port         | `device_control_write_enable`, `device_control_data` | Host sets the thread count  |
| External program memory| `program_mem_read_*`                            | One read port per channel        |
| External data memory   | `data_mem_read_*`, `data_mem_write_*`           | Read + write port per channel    |

The memory ports are **flattened** (channel `c`'s address is
`[c*ADDR_BITS +: ADDR_BITS]`), because they come straight from the controllers,
which use that style. See `controller.md`.

---

## Consumer Count (Line 57)

```systemverilog
localparam NUM_LSUS = NUM_CORES * THREADS_PER_BLOCK;
```

Every thread has its own LSU, so the data-memory controller has
`2 × 4 = 8` consumers. The program-memory controller has one consumer per core,
because the fetcher is shared by all of a core's threads.

---

## Device Control Register (Lines 59-69)

```systemverilog
dcr dcr_unit (
    ...
    .lock         (start && !done),
    .thread_count (thread_count)
);
```

`lock` is high exactly while a kernel is running, so the host can't change
`thread_count` mid-kernel. See `dcr.md`.

---

## Dispatcher (Lines 71-92)

```systemverilog
wire                               core_start        [NUM_CORES-1:0];
wire                               core_reset        [NUM_CORES-1:0];
wire                               core_done         [NUM_CORES-1:0];
wire [7:0]                         core_block_id     [NUM_CORES-1:0];
wire [$clog2(THREADS_PER_BLOCK):0] core_thread_count [NUM_CORES-1:0];
```

One entry per core. These are **unpacked arrays**, matching the dispatcher's
ports, so core `i` is wired with plain `core_start[i]`. See `dispatcher.md`.

---

## Flattened Consumer Buses (Lines 94-107)

```systemverilog
wire [NUM_CORES-1:0]                       fetcher_read_valid;
wire [NUM_CORES*PROGRAM_MEM_ADDR_BITS-1:0] fetcher_read_address;
...
wire [NUM_LSUS-1:0]                    lsu_read_valid;
wire [NUM_LSUS*DATA_MEM_ADDR_BITS-1:0] lsu_read_address;
...
```

These are the controllers' consumer-side buses: **one slot per fetcher** and
**one slot per LSU**, packed side by side. The cores' signals get packed into
these slots in the generate loop below.

---

## Program-Memory Controller (Lines 109-135)

```systemverilog
controller #(
    .NUM_CONSUMERS (NUM_CORES),
    .NUM_CHANNELS  (PROGRAM_MEM_NUM_CHANNELS)
) program_mem_controller (
    ...
    .consumer_write_valid   ({NUM_CORES{1'b0}}),
    ...
    .mem_write_valid        (),
    ...
    .mem_write_ready        ({PROGRAM_MEM_NUM_CHANNELS{1'b0}})
);
```

The same `controller` module is reused here, with **the write side tied off**:
program memory is read-only, so no consumer ever writes (inputs tied to 0) and
the write outputs are left unconnected (`()`).

---

## Data-Memory Controller (Lines 137-162)

The second `controller`, with both sides connected: 8 LSU consumers funnelled
onto `DATA_MEM_NUM_CHANNELS` physical channels.

---

## The Glue: Cores and Lane Mapping (Lines 164-226)

This is the only part of `gpu.sv` with any thought in it.

### The problem

- `core.sv` exposes per-thread memory signals as **unpacked arrays**:
  `data_mem_read_valid [THREADS_PER_BLOCK-1:0]`.
- `controller.sv` takes **flattened buses**: `consumer_read_valid [NUM_LSUS-1:0]`,
  `consumer_read_address [NUM_LSUS*ADDR_BITS-1:0]`.

Something has to translate between the two.

### Per-core wires (Lines 168-176)

```systemverilog
for (i = 0; i < NUM_CORES; i = i + 1) begin : cores
    wire                          read_valid    [THREADS_PER_BLOCK-1:0];
    wire [DATA_MEM_ADDR_BITS-1:0] read_address  [THREADS_PER_BLOCK-1:0];
    ...
```

Inside the `cores` generate block, each core gets its own set of array wires,
in exactly the shape `core.sv` wants. They are local to the block, so
`cores[0].read_valid` and `cores[1].read_valid` are different wires.

### Lane mapping (Lines 179-193)

```systemverilog
for (j = 0; j < THREADS_PER_BLOCK; j = j + 1) begin : lanes
    localparam integer K = i * THREADS_PER_BLOCK + j;

    // Core -> controller (requests)
    assign lsu_read_valid[K]                                        = read_valid[j];
    assign lsu_read_address[K*DATA_MEM_ADDR_BITS +: DATA_MEM_ADDR_BITS] = read_address[j];
    ...
    // Controller -> core (responses)
    assign read_ready[j]  = lsu_read_ready[K];
    assign read_data[j]   = lsu_read_data[K*DATA_MEM_DATA_BITS +: DATA_MEM_DATA_BITS];
    ...
end
```

**Lane `j` of core `i` is consumer `K = i × THREADS_PER_BLOCK + j`:**

```
consumer:   0    1    2    3    4    5    6    7
            └─── core 0 ───┘    └─── core 1 ───┘
lane:       0    1    2    3    0    1    2    3
```

Requests flow **core → controller** (valid, address, write data); responses flow
**controller → core** (ready, read data). Getting a direction backwards gives
two drivers on one wire, which shows up as `x` in simulation.

`K` is a `localparam`, worked out once per lane when the design is built, so
`K*DATA_MEM_ADDR_BITS` is a constant and the part-selects are plain wires, with
no logic behind them.

### The core instance (Lines 195-224)

```systemverilog
core #(...) core_unit (
    .reset                    (reset || core_reset[i]),
    .start                    (core_start[i]),
    .done                     (core_done[i]),
    .block_id                 (core_block_id[i]),
    .thread_count             (core_thread_count[i]),
    .program_mem_read_valid   (fetcher_read_valid[i]),
    .program_mem_read_address (fetcher_read_address[i*PROGRAM_MEM_ADDR_BITS +: PROGRAM_MEM_ADDR_BITS]),
    ...
    .data_mem_read_valid      (read_valid),
    ...
);
```

- **`reset || core_reset[i]`**: a core resets on the global reset *or* when the
  dispatcher parks it between blocks. Without the second half, a finished core
  stays in `DONE` with `done` high, and the dispatcher would count its next
  block as finished without it ever running.
- **Fetcher → consumer `i`**: core `i`'s fetcher takes slot `i` of the
  program-memory buses.
- **Data memory**: the whole per-core array (`read_valid`, ...) is passed in
  one go; the lane loop above has already wired each element to its slot.

---

## A Real Kernel: Vector Add

`gpu_tb.sv` runs `C[i] = A[i] + B[i]` with A at `0x00`, B at `0x20`, C at
`0x40`:

```
MUL   R0, R13, R14   ; R0 = blockIdx * blockDim
ADD   R0, R0, R15    ; i  = R0 + threadIdx
CONST R1, 0x00       ; base of A
CONST R2, 0x20       ; base of B
CONST R3, 0x40       ; base of C
ADD   R4, R1, R0     ; &A[i]
LDR   R4, R4         ; A[i]
ADD   R5, R2, R0     ; &B[i]
LDR   R5, R5         ; B[i]
ADD   R6, R4, R5     ; A[i] + B[i]
ADD   R7, R3, R0     ; &C[i]
STR   R7, R6         ; C[i] = A[i] + B[i]
RET
```

The first two lines are the GPU idea in miniature: every thread runs the *same*
program, and the read-only registers (`%blockIdx`, `%blockDim`, `%threadIdx`)
are what give each thread a different `i`.

Measured in `gpu_tb` (memory latency 2 cycles):

| Threads | Blocks      | Cycles |
|---------|-------------|--------|
| 1       | 1           | 193    |
| 8       | 2 (1/core)  | 209    |
| 13      | 4 (2/core)  | 411    |

8 threads cost barely more than 1, because the two blocks run on the two cores
at the same time. 13 threads need two rounds of blocks, so roughly double.

---

## Common Gotchas

1. **Lane mapping must be `i * THREADS_PER_BLOCK + j`.** Using just `j` makes
   both cores drive consumer slots 0-3 at once. The wires go to `x`, half the
   stores never reach memory, and bigger kernels hang. `gpu_tb` catches this.

2. **Directions.** valid/address/write-data go *into* the controller;
   ready/read-data come *out*. Each `assign` must point the right way.

3. **The per-core reset is essential.** `reset || core_reset[i]`, not just
   `reset`. See the core instance above.

4. **One program-memory channel is a bottleneck.** Both cores' fetchers share
   `PROGRAM_MEM_NUM_CHANNELS = 1`, so their instruction fetches take turns.
   With more cores, raise it (or add an instruction cache).

5. **Hold `start` high until `done`.** Dropping `start` early freezes the
   dispatcher (it only runs while `start` is high) and unlocks the DCR.

6. **Memory is outside the GPU.** `gpu.sv` only has memory *ports*; the
   testbench provides the actual memories. The program and the input data must
   be loaded before `start`.
