# PETit 6502

![PETit 6502 — a miniature PET on an FPGA, 258 LUTs and 0 BRAMs](doc/36_social.jpg)

▶ **[Try the synthesized VHDL netlist live in your browser at 6502.fpga.de](https://6502.fpga.de/)** — not a JS emulator, but a WebAssembly gate-level simulator compiled from the synthesized VHDL netlist (GHDL + Yosys + Clang), clocked edge by edge with live CPU registers and a digital bus/FSM waveform viewer.

PETit 6502 is a complete NMOS 6502 for FPGAs that leaves your block RAM alone. The name nods to the Commodore PET of 1977, and to the French *petit*. As far as I know, it is the smallest 6502 core for an FPGA: **258 LUTs, 0 BRAMs**, 108 flip-flops, about 130 MHz on an AMD Artix UltraScale+ AU10P.

| Core | FPGA (LUT6) | LUTs | FF | BRAM | Clock & evidence | Source |
| --- | --- | ---: | ---: | ---: | --- | --- |
| **PETit 6502 (rev. 36)** | Artix UltraScale+ AU10P | **258** *(250 + 8 LUTRAM)* | **108** | **0** | **130.2 MHz** *(own post-route OOC est., Vivado 2026.1)* | [Implementation](doc/implementation.md) |
| **MCL65** | Spartan-7 | 252 | 269 | 2 | — *(published, microcoded)* | [Published](doc/cores.md) |
| **MJoergen/65c02** | Artix-7 | 445 | 106 | 3 | 25 MHz *(published, in operation)* | [Published](doc/cores.md) |
| **T65** | Kintex-7 −3 | 575 | — | — | 291 MHz Fmax *(published, ISE 14.7)* | [Published](doc/cores.md) |
| **R6502_TC** | Kintex-7 −3 | 1,678 | — | — | 159 MHz Fmax *(published, ISE 14.7)* | [Published](doc/cores.md) |

*Numbers span different FPGA families, tools, and scopes (own post-route OOC measurement vs. published reports); see [doc/cores.md](doc/cores.md) for full details and additional cores.*

It is a small VHDL-2008 core you can drop into a design and mostly forget about. The CPU needs one external memory port, shared by code and data, and nothing else. That makes it a good fit for a tiny controller next to something bigger, for retro projects, or for teaching how a CPU works from the inside.

## Try it

### In your browser

▶ **[Open the live simulator at 6502.fpga.de](https://6502.fpga.de/)**

The page runs a 14 KB WebAssembly gate-level simulator compiled from the Yosys netlist of the [VHDL-2008 sources](rtl/) (via GHDL, Yosys, and Clang), with live CPU register readout, pause, single-cycle stepping, and a **Live Bus & Core Waveform** viewer (`CLK`, `SYNC`, `WRITE`, `ADDR`, `DATA` with opcode decoding, VHDL FSM `STATE`, toggleable register traces, and local `.vcd` export):

- **Microsoft BASIC 1.1** with one-click demo snippets and interactive 40 × 25 PETSCII output.
- **Contiki 2.7 (CTK desktop)** running a real cooperative multitasking window manager on the 258-LUT core — including **Minesweeper**, **Conway's Game of Life**, a live **6502 Hex Monitor**, integer calculator, shell (`HELP`, `PS`, `UPTIME`), and system clock.
- **Custom PET ROMs** (experimental): drop a compatible 12–64 KiB 40-column PET ROM onto the page. Everything runs locally in your browser.

### Locally with Vivado

You need Python 3.8+ and Vivado 2026.1. From the repository root:

```sh
python test/run.py
```

The test boots a small program in simulation, checks six bus writes and the final opcode fetch, and prints `PASS: bus`. No board and no extra downloads are needed.

## What you get

- All 151 documented NMOS 6502 opcodes, in [VHDL-2008 sources](rtl/) with [one top-level entity](rtl/36_cpu6502_au10p.vhd).
- A hardwired controller. There is no microcode ROM, so every BRAM stays free for your own use.
- 65C02-style reset: the PC loads from `$FFFC/$FFFD`, interrupts are disabled and decimal mode is cleared.
- A single memory port with one-cycle read latency.

The 258 LUTs include eight used as distributed RAM. The [post-route numbers from Vivado 2026.1](doc/implementation.md) cover the internal CPU paths, not your memory interface.

## How it stays small

![6502 signal paths from the decoder and dual-port register file through the ALU and program counter to external memory](doc/36_core.svg)

Most registers live in a [dual-port register file](rtl/36_cpu6502_rf.vhd), and its read ports do the multiplexing that would otherwise cost LUTs. A, S, Y, X and two temporary bytes share it. When `PHA` pushes the accumulator, one port supplies A to the write bus and the other supplies the stack pointer to the address bus and the ALU. The ALU writes S − 1 back to the same row on the clock edge.

The second trick is to look for don't-cares everywhere. On a read cycle, for example, the write-data bus can carry whatever value needs the least logic.

A word of warning: all this optimizing has made the source particularly ugly. I would not recommend designing a CPU this way. For using the core, it makes no difference: it is verified, it is a black box with one memory port, and you never need to read the VHDL.

## Where it comes from

In 1998 I worked with Dave Patterson and John Wawrzynek at UC Berkeley on FPGA architectures and synthesis software. We used open-source CPU cores as benchmarks, and they always seemed too big to me. How small could a CPU be if you designed it around the FPGA from the start?

I carried that question around for a long time while designing time-to-digital converters and FPGAs at [cronologic](https://www.cronologic.de/). With AI as a helper, I finally had time to try the ideas one at a time and measure each result. This core is the result.

Ted Fried's [MCL65](https://github.com/MicroCoreLabs/Projects/tree/master/MCL65) is the smallest FPGA 6502 I knew of before. He [reported 252 LUTs and two BRAMs](https://microcorelabs.com/2017/10/07/mcl65-running-apple-ii-programs/) on a Spartan-7. This core uses six LUTs more on a different device and no BRAMs at all. The numbers come from different tools and FPGA families, so treat the comparison as a rough one. [More FPGA 6502 cores](doc/cores.md) are listed for comparison.

## How it was checked

- [SingleStepTests/65x02](https://github.com/SingleStepTests/65x02): 10,000 cases per opcode, 1,510,000 in total, all passing in XSim. They cover bus cycles, next PC, registers, flags and memory.
- [Klaus Dormann's functional test](https://github.com/Klaus2m5/6502_65C02_functional_tests) runs from a writable 64 KiB block RAM outside the CPU. In XSim 2026.1, PETit 6502 reached the success loop at `$3469` after 96,241,377 cycles.

[Run the test suites](test/README.md) · [Reproduce the implementation](doc/implementation.md)

---

Kolja Sulimma · [kolja@cronologic.de](mailto:kolja@cronologic.de) · [Solderpad Hardware License 2.1](LICENSE) (`SHL-2.1`)

Kolja is the CEO of [cronologic](https://www.cronologic.de/), where they build time-to-digital converters and other instruments for picosecond measurements.
