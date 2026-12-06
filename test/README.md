# PETit 6502 tests

Use Python 3.8 or later and Vivado 2026.1 with the XSim tools. From the release directory, run the offline bus smoke test.

```sh
python test/run.py
```

The runner finds `xvhdl`, `xelab` and `xsim` using `XILINX_VIVADO` or `PATH`. On Windows it also checks the standard 2026.1 installation folders under `C:/Xilinx` and `C:/AMDDesignTools`. If needed, add `--vivado-bin "<Vivado bin directory>"`. On Linux, source Vivado's `settings64.sh` first. Use `python3` if that is how Python 3 is installed.

| Command | What it checks |
| --- | --- |
| `python test/run.py bus` | Six exact writes and the final opcode fetch within 200 cycles. The program covers indexed addressing, a register transfer, and both writes of a read-modify-write instruction. |
| `python test/run.py starter` | 80 NMOS SingleStepTests cases, 16 each for `A9`, `96`, `7D`, `06`, and `D0`. |
| `python test/run.py full` | 1,510,000 NMOS SingleStepTests cases across all 151 documented opcodes. This download and simulation take substantially longer than the starter. |
| `python test/run.py klaus` | Klaus Dormann's NMOS functional test in a 64 KiB XPM block RAM with one-cycle read latency and `NO_CHANGE` writes. Three consecutive opcode fetches at `$3469` mark success. The testbench allows up to 120 million cycles. |

The runner saves each simulation in a fresh directory under `temp/`, including `simulation.log`. Use `--output-dir DIR` to choose another location for generated files and downloads. A run passes only when XSim exits successfully and the log contains the suite's expected `TEST_PASS` marker with no simulation errors.

## External test data

**SingleStepTests.** Starter and full download lowercase opcode JSON files into `temp/downloads/` as needed. The included converter turns those files into TextIO records. The testbench checks the bus address, read/write direction and data in each cycle, followed by the final PC, RAM, registers and stored status flags. For offline use, add `--source DIR` to point to a local copy of the upstream opcode JSON files. [NMOS dataset at the pinned revision](https://github.com/SingleStepTests/65x02/tree/2f6980a2d95757486c7bee24355c360e40e2a224/6502/v1) · [Upstream MIT license](https://github.com/SingleStepTests/65x02/blob/2f6980a2d95757486c7bee24355c360e40e2a224/LICENSE).

**Klaus Dormann.** The runner uses `6502_functional_test.bin` and `6502_functional_test.lst` and checks both SHA-256 digests on each run. For offline use, add `--source DIR` to point to those two upstream files. The generated `klaus.mem` changes the reset vector to `$0400` so the CPU uses its normal reset sequence to enter the test. [Binary and listing at the pinned revision](https://github.com/Klaus2m5/6502_65C02_functional_tests/tree/7954e2dbb49c469ea286070bf46cdd71aeb29e4b/bin_files).
