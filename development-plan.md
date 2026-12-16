1. [x] alu.sv        → Test: does 2+3=5?
2. [x] registers.sv  → Test: write R1, read R1 back
3. [x] pc.sv         → Test: increment, branch
4. [x] decoder.sv    → Test: feed instruction, check control signals
5. [x] fetcher.sv    → Test: fetch from mock memory
6. [x] lsu.sv        → Test: load/store from mock memory
7. [x] scheduler.sv  → Test: state machine transitions
8. [x] core.sv       → Test: run single instruction (full + partial block)
9. [x] controller.sv → Test: handle memory requests
10. [x] dispatcher.sv → Test: distribute blocks
11. [x] gpu.sv        → Test: run full kernel (vector add, + dcr.sv)

Later (optional): cache between the cores and the memory controllers.

What's happening RN ?
All 11 steps done: the full GPU runs a vector-add kernel end to end
(`cd test && make gpu`), and every module has a passing testbench (`make`).
Ideas for next: a kernel with a loop + branch (e.g. matrix multiply),
the optional cache, or a tiny assembler so kernels aren't hand-encoded hex.
