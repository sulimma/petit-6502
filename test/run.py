#!/usr/bin/env python3
"""Run the 6502 release testbenches with Vivado XSim."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.request import urlopen


TEST_DIR = Path(__file__).resolve().parent
RELEASE = TEST_DIR.parent
RTL = RELEASE / "rtl"
RTL_SOURCES = tuple(
    RTL / f"36_cpu6502_{unit}.vhd"
    for unit in ("pkg", "decode_grouped", "rf", "alu", "au10p")
)
SUITES = {
    "bus": ("tb_bus", "TEST_PASS: memory bus"),
    "starter": ("tb_singlestep", "TEST_PASS: SingleStepTests matched 80 vectors"),
    "full": ("tb_singlestep", "TEST_PASS: SingleStepTests matched 1510000 vectors"),
    "klaus": ("tb_klaus", "TEST_PASS: Klaus 6502 at $3469"),
}
KLAUS_REVISION = "7954e2dbb49c469ea286070bf46cdd71aeb29e4b"
KLAUS_URL = (
    "https://raw.githubusercontent.com/Klaus2m5/6502_65C02_functional_tests/"
    f"{KLAUS_REVISION}/bin_files"
)
KLAUS_HASHES = {
    "6502_functional_test.bin": "fa12bfc761e6f9057e4cc01a665a7b800ff01ae91f598af1e39a1201d01953fd",
    "6502_functional_test.lst": "a85bf71692a7087182f3a574830e74d420d166032f37d385e34940e7bb8d49e3",
}
SIMULATION_ERROR = re.compile(r"^\s*(?:fatal|failure|error)\s*:", re.IGNORECASE | re.MULTILINE)


def find_tools(vivado_bin):
    if vivado_bin is None and os.environ.get("XILINX_VIVADO"):
        vivado_bin = Path(os.environ["XILINX_VIVADO"]) / "bin"
    if vivado_bin is None and os.name == "nt" and not shutil.which("xvhdl.bat"):
        for base in (Path("C:/Xilinx"), Path("C:/AMDDesignTools")):
            candidate = base / "2026.1" / "Vivado" / "bin"
            if (candidate / "xvhdl.bat").is_file():
                vivado_bin = candidate
                break
    tools = {}
    for name in ("xvhdl", "xelab", "xsim"):
        executable = f"{name}.bat" if os.name == "nt" else name
        path = vivado_bin / executable if vivado_bin is not None else shutil.which(executable)
        if path is None or not Path(path).is_file():
            raise ValueError(f"Cannot find {executable}. Use --vivado-bin or set up Vivado on PATH.")
        tools[name] = Path(path).resolve()
    return tools


def prepare_klaus(work, source):
    inputs = {}
    for name, digest in KLAUS_HASHES.items():
        if source is None:
            with urlopen(f"{KLAUS_URL}/{name}", timeout=60) as response:
                data = response.read(2 * 1024 * 1024 + 1)
        else:
            data = (source / name).read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f"SHA-256 mismatch for {name}. Expected {digest}.")
        inputs[name] = data
    for name, data in inputs.items():
        (work / name).write_bytes(data)

    image = bytearray(inputs["6502_functional_test.bin"])
    # The upstream reset vector enters a trap. Boot the unmodified program at $0400.
    image[0xFFFC:0xFFFE] = b"\x00\x04"
    with (work / "klaus.mem").open("w", encoding="ascii", newline="\n") as stream:
        stream.writelines(f"{byte:02x}\n" for byte in image)


def prepare_singlestep(suite, work, source):
    command = [
        sys.executable, TEST_DIR / "prepare_singlestep.py",
        "--output", work / "vectors.txt", "--cache-root", work.parent / "downloads",
    ]
    if source is not None:
        command.extend(("--source", source))
    if suite == "full":
        command.extend(("--all", "--limit", "0"))
    subprocess.run([str(part) for part in command], cwd=work, check=True)


def run_suite(suite, tools, work, source):
    if suite in ("starter", "full"):
        prepare_singlestep(suite, work, source)
    elif suite == "klaus":
        prepare_klaus(work, source)

    bench, success = SUITES[suite]
    sources = (*RTL_SOURCES, TEST_DIR / f"{bench}.vhd")
    libraries = ["-L", "xpm"] if suite == "klaus" else []
    commands = (
        (tools["xvhdl"], "--2008", *sources),
        (tools["xelab"], *libraries, f"work.{bench}", "-s", bench),
        (tools["xsim"], bench, "-runall", "-log", "simulation.log"),
    )
    for command in commands:
        subprocess.run([str(part) for part in command], cwd=work, check=True)

    log = (work / "simulation.log").read_text(encoding="utf-8", errors="replace")
    if success not in log or SIMULATION_ERROR.search(log):
        raise ValueError("Simulation did not reach its expected PASS marker without errors.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", nargs="?", choices=SUITES, default="bus",
                        help="test suite to run (default: bus)")
    parser.add_argument("--vivado-bin", type=Path, metavar="DIR",
                        help="Vivado bin directory (otherwise use XILINX_VIVADO or PATH)")
    parser.add_argument("--output-dir", type=Path, default=RELEASE / "temp", metavar="DIR",
                        help="directory for generated files (default: release temp/)")
    parser.add_argument("--source", type=Path, metavar="DIR",
                        help="use local upstream JSON or Klaus files instead of downloading")
    args = parser.parse_args()
    if args.source is not None and args.suite == "bus":
        parser.error("--source applies to starter, full, and klaus")

    try:
        tools = find_tools(args.vivado_bin)
        output = args.output_dir.resolve()
        output.mkdir(parents=True, exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix=f"{args.suite}-", dir=output))
        source = args.source.resolve() if args.source is not None else None
        print(f"Running {args.suite}. Output directory: {work}", flush=True)
        run_suite(args.suite, tools, work, source)
    except subprocess.CalledProcessError as error:
        print(f"{Path(error.cmd[0]).name} failed with status {error.returncode}. See {work}.",
              file=sys.stderr)
        return 1
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        return 1
    print(f"PASS: {args.suite}. Log: {work / 'simulation.log'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
