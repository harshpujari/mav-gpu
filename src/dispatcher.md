# Dispatcher - Line by Line Explanation

This document explains every line of `dispatcher.sv` for learning purposes.

---

## What the Dispatcher Does

The dispatcher is the GPU's **work distributor**. The host asks for a kernel of
`thread_count` threads; the dispatcher cuts that into **blocks** of
`THREADS_PER_BLOCK` threads and hands each block to a free core.

```
   thread_count = 10, THREADS_PER_BLOCK = 4  ─▶  3 blocks

   block 0: threads 0-3   (4 threads)
   block 1: threads 4-7   (4 threads)
   block 2: threads 8-9   (2 threads, the leftover)
```

```
                  ┌──────────────────────────┐
   start ────────▶│                          │──▶ core_start[]        (to each core)
   thread_count ─▶│       Dispatcher         │──▶ core_reset[]        (to each core)
   core_done[] ──▶│                          │──▶ core_block_id[]     (to each core)
                  │                          │──▶ core_thread_count[] (to each core)
                  │                          │──▶ done                (to the host)
                  └──────────────────────────┘
```

Each core goes round a small loop:

```
   parked (core_reset=1) ──assign block──▶ running (core_start=1)
          ▲                                        │
          └────────────── core_done=1 ─────────────┘
```

**Why park in reset?** A core's scheduler stays in `DONE` until it is reset
(see `scheduler.md`). So before a core can run another block it must be reset
for a cycle. That conveniently also clears its registers, so every block starts
clean.

---

## File Header (Lines 1-2)

```systemverilog
`default_nettype none
`timescale 1ns/1ns
```
Disable implicit nets, set the simulation time unit/precision to 1ns. Standard
boilerplate.

---

## Module Declaration (Lines 19-22)

```systemverilog
module dispatcher #(
    parameter NUM_CORES         = 2,
    parameter THREADS_PER_BLOCK = 4
) (
```

| Parameter           | Meaning                                         |
|---------------------|-------------------------------------------------|
| `NUM_CORES`         | How many cores the dispatcher feeds             |
| `THREADS_PER_BLOCK` | Lanes per core; must match the cores' parameter |

---

## Ports (Lines 23-35)

| Port                  | Dir | Purpose                                                  |
|-----------------------|-----|----------------------------------------------------------|
| `clock`, `reset`      | in  | Heartbeat and global reset                               |
| `start`               | in  | Host launches the kernel; hold it high while it runs     |
| `thread_count`        | in  | Total threads in the kernel (8-bit, so at most 255)      |
| `core_done[]`         | in  | Each core's `done`: its current block has finished       |
| `core_start[]`        | out | Each core's `start`: run the block you were just given   |
| `core_reset[]`        | out | Each core's `reset`: parked / clearing between blocks    |
| `core_block_id[]`     | out | Which block this core is running (becomes `%blockIdx`)   |
| `core_thread_count[]` | out | Active lanes in that block (drives the core's SIMT mask) |
| `done`                | out | Whole kernel finished                                    |

The per-core signals are **unpacked arrays** (`[NUM_CORES-1:0]`), the same
style `core.sv` uses for its per-thread ports, so `gpu.sv` can wire
`core_start[i]` straight into core `i`.

`core_thread_count` is `$clog2(THREADS_PER_BLOCK)+1` bits wide (3 bits for 4
lanes), exactly matching the core's `thread_count` port. It needs the extra bit
because it has to hold the value 4 itself, not just 0-3.

---

## Block Count (Lines 38-39)

```systemverilog
wire [7:0] total_blocks = (thread_count + THREADS_PER_BLOCK - 1) / THREADS_PER_BLOCK;
```

**Ceiling division.** Plain `thread_count / 4` rounds down: 10 / 4 = 2, which
would drop threads 8 and 9. Adding `THREADS_PER_BLOCK - 1` first makes it round
up: (10 + 3) / 4 = 3.

| `thread_count` | `total_blocks` |
|----------------|----------------|
| 0              | 0              |
| 3              | 1              |
| 8              | 2              |
| 10             | 3              |
| 255            | 64             |

It's a `wire`, so it's combinational: it simply follows `thread_count`.

---

## Counters (Lines 41-42)

```systemverilog
reg [7:0] blocks_dispatched;
reg [7:0] blocks_done;
```

- `blocks_dispatched`: how many blocks have been handed out. It doubles as the
  **next block_id**: the first block handed out is 0, then 1, and so on.
- `blocks_done`: how many blocks have finished. When it reaches `total_blocks`
  the kernel is complete.

---

## Scratch Variables (Lines 44-49)

```systemverilog
integer i;
integer dispatched_now;
integer done_now;
integer remaining;
```

`dispatched_now` and `done_now` are **working copies** of the two counters,
updated with blocking `=` inside the loop. This matters when two cores are free
in the same cycle: core 0 takes block `dispatched_now`, bumps it, and core 1
immediately sees the bumped value and takes the next block. With the real
registers (`<=`), both cores would read the *old* value and get the same block.

This is the same trick the memory controller uses with its `consumer_busy`
scoreboard.

---

## The Always Block (Lines 51-90)

### Reset (Lines 52-61)

```systemverilog
if (reset) begin
    done              <= 1'b0;
    blocks_dispatched <= 8'd0;
    blocks_done       <= 8'd0;
    for (i = 0; i < NUM_CORES; i = i + 1) begin
        core_start[i]        <= 1'b0;
        core_reset[i]        <= 1'b1;
        core_block_id[i]     <= 8'd0;
        core_thread_count[i] <= 0;
    end
end
```

Clear the counters and **park every core** (`core_reset = 1`). Parked is the
"available" state: the dispatch loop only hands blocks to parked cores.

---

### Running Only While Launched (Line 62)

```systemverilog
end else if (start && !done) begin
```

Nothing happens until the host raises `start`. Once `done` is set, the
dispatcher freezes: no more blocks, `done` stays high until the next reset.

---

### Snapshot the Counters (Lines 63-64)

```systemverilog
dispatched_now = blocks_dispatched;
done_now       = blocks_done;
```

Copy the registers into the scratch variables before walking the cores.

---

### Assign a Block to a Parked Core (Lines 67-77)

```systemverilog
if (core_reset[i]) begin
    if (dispatched_now < total_blocks) begin
        remaining = thread_count - dispatched_now * THREADS_PER_BLOCK;
        core_reset[i]        <= 1'b0;
        core_start[i]        <= 1'b1;
        core_block_id[i]     <= dispatched_now;
        core_thread_count[i] <= (remaining > THREADS_PER_BLOCK)
                                ? THREADS_PER_BLOCK : remaining;
        dispatched_now       = dispatched_now + 1;
    end
end
```

A parked core gets the next block, if any are left:

| Step | What happens |
|------|--------------|
| `remaining` | Threads not yet covered by earlier blocks |
| release reset + raise start | The core leaves reset and its scheduler starts on the next edge |
| `core_block_id` | Becomes the core's `%blockIdx` register (R13) |
| `core_thread_count` | A full block, or the leftover for the last one |

Example, 10 threads: block 0 sees `remaining = 10` → 4; block 1 sees 6 → 4;
block 2 sees 2 → 2.

If no blocks are left, the core simply **stays parked**: with only 1 block and
2 cores, core 1 is never started.

---

### Retire a Finished Core (Lines 78-83)

```systemverilog
end else if (core_start[i] && core_done[i]) begin
    core_start[i] <= 1'b0;
    core_reset[i] <= 1'b1;
    done_now      = done_now + 1;
end
```

When a running core reports `done`, count the block as finished and park the
core. One cycle later the assign branch above sees it parked and, if blocks
remain, gives it the next one.

**Why check `core_start[i]` too?** Strictly, it's redundant: a core that isn't
parked is always running, because `core_reset` and `core_start` are always
flipped together. A parked core can still show the `done` left over from its
last block during the cycle its reset is applied, but it takes the
`if (core_reset[i])` branch above, so it never reaches this one. The check is a
safety net that also states the intent: only a *running* core can finish a
block.

---

### Commit and Finish (Lines 86-88)

```systemverilog
blocks_dispatched <= dispatched_now;
blocks_done       <= done_now;
if (done_now == total_blocks) done <= 1'b1;
```

Write the scratch values back into the real registers. When every block has
finished, raise `done`. A kernel of 0 threads has 0 blocks, so `done` rises on
the first cycle after `start`.

**Why compare `done_now` and not `dispatched_now`?** Handing out the last block
doesn't mean it has *finished*. Using `dispatched_now` would tell the host the
kernel is done while the last blocks are still running.

---

## Timing Diagram

10 threads, 2 cores. Core 1 is slower than core 0 in this example:

```
core 0:  parked │ run B0 ......│park│ run B2 ....│park ─────────────
core 1:  parked │ run B1 ....................................│park ──
                ▲               ▲    ▲            ▲          ▲
             start          B0 done  B2 given   B2 done   B1 done
                                     to core 0                 │
done:    ──────────────────────────────────────────────────────┘▔▔▔▔
```

- Blocks 0 and 1 go out on the same cycle (the scratch counter at work).
- Core 0 finishes first, so it gets block 2: work goes to whichever core frees
  up, not round-robin.
- `done` rises only after the **last** block to finish (B1 here), not after the
  last block handed out.

---

## Hardware Synthesized

```
              ┌───────────────────────── DISPATCHER ─────────────────────────┐
 thread_count ┼─▶┌──────────────┐                                            │
              │  │ ceil divide  │── total_blocks ──┐                          │
              │  └──────────────┘                  ▼                          │
              │  ┌────────────────────┐   ┌─────────────────┐                 │
 start ───────┼─▶│ blocks_dispatched  │◀─▶│  per-core loop  │── core_start[] ─┼─▶
              │  │ blocks_done (8-bit)│   │  park / assign / │── core_reset[] ─┼─▶
 core_done[] ─┼─▶└─────────┬──────────┘   │  retire          │── block_id[] ───┼─▶
              │            │              └─────────────────┘── thread_cnt[] ─┼─▶
              │            ▼                                                  │
              │   ┌─────────────────┐                                         │
              │   │ blocks_done ==  │── done ─────────────────────────────────┼─▶
              │   │ total_blocks ?  │                                         │
              │   └─────────────────┘                                         │
              └───────────────────────────────────────────────────────────────┘
```

---

## Common Gotchas

1. **Ceiling, not floor.** `thread_count / THREADS_PER_BLOCK` silently drops the
   leftover threads. Always round up when counting blocks.

2. **Scratch counters must be blocking.** Using `<=` for `dispatched_now` would
   give two free cores the same block in one cycle. `dispatcher_tb` catches this.

3. **`done` means finished, not dispatched.** Compare the *completed* count
   against `total_blocks`.

4. **Cores must be reset between blocks.** The scheduler's `DONE` state only
   ends on reset, so a core that is simply re-`start`ed would never run.

5. **Hold `thread_count` steady while running.** `total_blocks` follows it
   combinationally, so changing it mid-kernel changes the block count. The
   device control register will hold it stable.

6. **Not fair, but simple.** Core 0 is checked first, so if several cores are
   free at once, the lowest-numbered one gets the next block. That's fine: every
   block still runs exactly once.
