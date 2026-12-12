# mav-gpu
A minimal GPU in Verilog, built from scratch to learn how GPUs work. 

mav: Because I like cats, 
gpu: Because I am working on GPUs

## Docs
- [mav_gpu_architecture.md](mav_gpu_architecture.md): block diagram, execution cycle, ISA
- [development-plan.md](development-plan.md): build order and progress
- `src/<module>.md`: line-by-line walkthrough of each `src/<module>.sv`

## Running the tests
Needs [Icarus Verilog](https://steveicarus.github.io/iverilog/) (`iverilog`, `vvp`).

```
cd test
make          # build and run every testbench
make core     # just one
make clean    # remove .vvp/.vcd build output
```
