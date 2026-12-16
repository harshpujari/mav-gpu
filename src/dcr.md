# Device Control Register - Line by Line Explanation

This document explains every line of `dcr.sv` for learning purposes.

---

## What the DCR Does

The device control register (DCR) is how the **host** (the CPU) configures the
GPU before a launch. In mav-gpu it holds one value: the kernel's
`thread_count`. The dispatcher reads it to work out how many blocks to hand out.

```
                  ┌──────────────────────────┐
   write_enable ─▶│                          │
   write_data ───▶│   Device Control Reg     │──▶ thread_count  (to dispatcher)
   lock ─────────▶│   (8-bit)                │
                  └──────────────────────────┘
```

A launch from the host's side:

```
1. write_enable = 1, write_data = N   ─▶ DCR now holds N
2. start = 1                          ─▶ dispatcher reads N, runs the kernel
3. wait for done
```

---

## File Header (Lines 1-2)

```systemverilog
`default_nettype none
`timescale 1ns/1ns
```
Disable implicit nets, set the simulation time unit/precision to 1ns. Standard
boilerplate.

---

## Module Declaration and Ports (Lines 12-24)

```systemverilog
module dcr (
    input  wire       clock,
    input  wire       reset,
    input  wire       write_enable,
    input  wire [7:0] write_data,
    input  wire       lock,
    output wire [7:0] thread_count
);
```

| Port           | Dir | Purpose                                                |
|----------------|-----|--------------------------------------------------------|
| `clock`        | in  | Writes happen on the rising edge                       |
| `reset`        | in  | Clears the register to 0                               |
| `write_enable` | in  | Host: store `write_data` this cycle                    |
| `write_data`   | in  | The value to store (the kernel's thread count)         |
| `lock`         | in  | While high, writes are ignored                         |
| `thread_count` | out | The stored value, always visible                       |

`thread_count` is 8 bits, so one kernel can have at most 255 threads.

---

## The Register (Lines 26-28)

```systemverilog
reg [7:0] device_control_register;

assign thread_count = device_control_register;
```

One 8-bit register, wired straight to the output. The name says what it is in a
real GPU: a *control register*, which in bigger designs would hold several
fields (thread count, grid size, flags). mav-gpu needs only one.

---

## The Always Block (Lines 30-36)

```systemverilog
always @(posedge clock) begin
    if (reset) begin
        device_control_register <= 8'd0;
    end else if (write_enable && !lock) begin
        device_control_register <= write_data;
    end
end
```

| Condition                     | Result                     |
|-------------------------------|----------------------------|
| `reset`                       | register = 0               |
| `write_enable` and not `lock` | register = `write_data`    |
| anything else                 | register keeps its value   |

---

## Why `lock`?

The dispatcher computes `total_blocks` *combinationally* from `thread_count`.
If the host rewrote the DCR halfway through a kernel, the block count would
change under the dispatcher's feet: it could stop early, or hand out blocks for
threads that don't exist.

`gpu.sv` ties `lock` to `start && !done`, which means "a kernel is running":

```
start:   ____/▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
done:    ___________________________/▔▔▔▔
lock:    ____/▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔\____
              writes ignored here
```

`gpu_tb` checks this: it tries to rewrite the DCR mid-kernel and confirms the
kernel still runs the original number of threads.

---

## Hardware Synthesized

```
               ┌─────────────────── DCR ───────────────────┐
               │                    ┌──────────────┐       │
 write_data ───┼───────────────────▶│ D            │       │
               │   ┌─────┐          │   8-bit      │ Q ────┼──▶ thread_count
 write_enable ─┼──▶│ AND │─────────▶│ EN register  │       │
 lock ─────────┼─o▶│     │          │              │       │
               │   └─────┘          └──────▲───────┘       │
 clock/reset ──┼───────────────────────────┘               │
               └───────────────────────────────────────────┘
                 (o = inverted input: enable = write_enable & !lock)
```

An 8-bit register with a load-enable: about as small as a module gets.

---

## Common Gotchas

1. **Write before `start`.** The dispatcher reads `thread_count` as soon as
   `start` rises. Writing the DCR on the same cycle as `start` is too late
   (and `lock` would block it anyway).

2. **Global reset clears it.** After `reset` the DCR is 0, and a 0-thread
   kernel finishes immediately. Always write the DCR after reset.

3. **255 threads max.** The register is 8 bits wide, like every other value in
   mav-gpu.
