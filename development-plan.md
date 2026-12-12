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
11. [ ] gpu.sv        → Test: run full kernel

Later (optional): cache between the cores and the memory controllers.

What's happening RN ?
Steps 1-10 done, every module has a passing testbench (`cd test && make`).
Next: device control register (holds thread_count), then wire everything
together in gpu.sv.
