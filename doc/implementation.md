# PETit 6502 in Vivado

The reference measurement used AMD Vivado 2026.1 (build 6511674) and the
Artix UltraScale+ `xcau10p-ffvb676-1-e` device. Use a Vivado installation that
includes this device and provides `vivado` on `PATH`.

## Run the measurement

From the release root, create a fresh `temp/` directory and launch Vivado from
inside it. In PowerShell, run

```powershell
New-Item -ItemType Directory -Force -Path temp | Out-Null
Push-Location temp
try {
    vivado -mode batch -notrace -source ../scripts/area.tcl -log vivado.log -journal vivado.jou
} finally {
    Pop-Location
}
```

In a POSIX shell, run

```sh
mkdir -p temp
(cd temp && vivado -mode batch -notrace -source ../scripts/area.tcl -log vivado.log -journal vivado.jou)
```

The [batch script](../scripts/area.tcl) reads the five VHDL-2008 files in `rtl/`.
It synthesizes `cpu6502_au10p` out of context with a packed register file, a
one-hot state machine and distributed opcode storage. It uses
`AreaOptimized_high` synthesis with resource sharing, `ExploreArea` logic
optimization, default placement and default routing.

Retrieve the results from `temp/` at the release root.

- `utilization-synthesized.rpt`, `utilization-placed.rpt` and
  `utilization-routed.rpt` show resource use at each stage.
- `utilization-hierarchy.rpt` and `block-*.rpt` break down placed utilization.
- `route-status.rpt` records routing status. `timing-routed.rpt` and
  `timing-*.rpt` report post-route setup and hold paths.
- `write-data-cones.rpt` reports LUTs in the first two cell levels of `data_o`
  fan-in. `vivado.log` and `vivado.jou` capture the batch session.

## Interpret the results

The reference run routed all 354 routable nets and reported 258 LUTs (250
logic LUTs and 8 LUTRAM), 108 flip-flops, 3 CARRY8 cells and 0 block RAM tiles.

The script applies a 10 ns clock to `clk_i` after routing, for static timing
analysis. The reference run's worst internal setup slack was +2.322 ns and
its worst internal hold slack was +0.042 ns. Subtracting the setup slack from
10 ns gives an estimated internal period of 7.678 ns (130.2 MHz) for that
routed netlist. The estimate excludes external memory, I/O timing and the
integrated system clock network. A full-system timing analysis is needed to
establish a system clock frequency.
