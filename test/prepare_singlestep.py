"""Convert upstream MOS 6502 bus traces to decimal VHDL TextIO records.

Source: SingleStepTests/65x02, 6502/v1 (MIT, Thomas Harte et al.).
The default fetches missing files at the pinned revision into an ignored cache.
Use --source with a directory of existing opcode JSON files for an offline run.
"""

import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import tempfile
from urllib.request import urlopen


REVISION = "2f6980a2d95757486c7bee24355c360e40e2a224"
SOURCE_URL = f"https://raw.githubusercontent.com/SingleStepTests/65x02/{REVISION}/6502/v1"
WORK_DIR = Path(__file__).resolve().parents[1] / "temp" / "singlestep"
CACHE_NAME = f"6502-v1-{REVISION}"
DEFAULT_OPCODES = ("A9", "96", "7D", "06", "D0")
# Official NMOS 6502 opcodes.
DOCUMENTED_OPCODES = tuple("""
00 01 05 06 08 09 0A 0D 0E
10 11 15 16 18 19 1D 1E
20 21 24 25 26 28 29 2A 2C 2D 2E
30 31 35 36 38 39 3D 3E
40 41 45 46 48 49 4A 4C 4D 4E
50 51 55 56 58 59 5D 5E
60 61 65 66 68 69 6A 6C 6D 6E
70 71 75 76 78 79 7D 7E
81 84 85 86 88 8A 8C 8D 8E
90 91 94 95 96 98 99 9A 9D
A0 A1 A2 A4 A5 A6 A8 A9 AA AC AD AE
B0 B1 B4 B5 B6 B8 B9 BA BC BD BE
C0 C1 C4 C5 C6 C8 C9 CA CC CD CE
D0 D1 D5 D6 D8 D9 DD DE
E0 E1 E4 E5 E6 E8 E9 EA EC ED EE
F0 F1 F5 F6 F8 F9 FD FE
""".split())
MAX_DOWNLOAD_BYTES = 32 * 1024 * 1024
REGISTER_NAMES = ("pc", "s", "a", "x", "y", "p")


@contextmanager
def atomic_file(path, mode):
    path.parent.mkdir(parents=True, exist_ok=True)
    options = {} if mode == "wb" else {"encoding": "ascii", "newline": "\n"}
    with tempfile.NamedTemporaryFile(
        mode=mode, prefix=f".{path.name}.", dir=path.parent, delete=False, **options
    ) as stream:
        temporary = Path(stream.name)
        try:
            yield stream
            stream.close()
            temporary.replace(path)
        finally:
            stream.close()
            temporary.unlink(missing_ok=True)


def load_cases(opcode, source, cache):
    filename = f"{opcode.lower()}.json"
    path = (source if source is not None else cache) / filename
    download = source is None and not path.exists()
    if download:
        with urlopen(f"{SOURCE_URL}/{filename}", timeout=30) as response:
            data = response.read(MAX_DOWNLOAD_BYTES + 1)
        if len(data) > MAX_DOWNLOAD_BYTES:
            raise ValueError(f"{filename}: download exceeds {MAX_DOWNLOAD_BYTES} bytes")
    else:
        data = path.read_bytes()

    try:
        cases = json.loads(data)
    except (ValueError, UnicodeError) as error:
        raise ValueError(f"{path}: invalid JSON: {error}") from error
    if not isinstance(cases, list) or not cases:
        raise ValueError(f"{path}: expected a nonempty array of cases")
    if download:
        with atomic_file(path, "wb") as stream:
            stream.write(data)
    return cases


def bounded_int(value, bits, name):
    if type(value) is not int or not 0 <= value < 2**bits:
        raise ValueError(f"{name}: expected an unsigned {bits}-bit integer")
    return value


def rows(value, width, minimum, maximum, name):
    if not isinstance(value, list) or not minimum <= len(value) <= maximum:
        raise ValueError(f"{name}: expected {minimum} to {maximum} rows")
    for row in value:
        if not isinstance(row, list) or len(row) != width:
            raise ValueError(f"{name}: expected rows with {width} fields")
    return value


def parse_state(state, name):
    if not isinstance(state, dict):
        raise ValueError(f"{name}: expected an object")
    registers = [
        bounded_int(state[register], 16 if register == "pc" else 8, f"{name}.{register}")
        for register in REGISTER_NAMES
    ]
    ram = [
        (bounded_int(addr, 16, f"{name}.ram address"),
         bounded_int(value, 8, f"{name}.ram value"))
        for addr, value in rows(state["ram"], 2, 1, 65536, f"{name}.ram")
    ]
    if len(dict(ram)) != len(ram):
        raise ValueError(f"{name}.ram: duplicate address")
    return registers, ram


def write_case(stream, opcode, index, case):
    if not isinstance(case, dict):
        raise ValueError("expected a case object")
    initial, initial_ram = parse_state(case["initial"], "initial")
    final, final_ram = parse_state(case["final"], "final")
    cycles = []
    for address, value, direction in rows(case["cycles"], 3, 1, 7, "cycles"):
        if direction not in ("read", "write"):
            raise ValueError("cycles: expected read or write")
        cycles.append((
            bounded_int(address, 16, "cycle address"),
            bounded_int(value, 8, "cycle value"),
            0 if direction == "read" else 1,
        ))
    if cycles[0] != (initial[0], opcode, 0) or dict(initial_ram).get(initial[0]) != opcode:
        raise ValueError("first cycle and initial RAM must show the opcode fetch")

    header = (opcode, index, *initial, *final, len(initial_ram), len(final_ram), len(cycles))
    for row in (header, *initial_ram, *final_ram, *cycles):
        stream.write(" ".join(map(str, row)) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--all", action="store_true", help="select all 151 documented opcodes")
    selection.add_argument("--opcodes", nargs="+", type=str.upper, choices=DOCUMENTED_OPCODES,
                           metavar="HEX", help="select space-separated documented opcodes")
    parser.add_argument("--limit", type=int, default=16,
                        help="maximum cases per opcode (default: 16, 0 means unlimited)")
    parser.add_argument("--source", type=Path, metavar="DIR",
                        help="local directory containing lowercase opcode JSON files (offline)")
    parser.add_argument("--output", type=Path, default=WORK_DIR / "vectors.txt",
                        help="output path (default: temp/singlestep/vectors.txt)")
    parser.add_argument("--cache-root", type=Path, default=WORK_DIR, metavar="DIR",
                        help="directory for the pinned download cache")
    args = parser.parse_args()
    if args.limit < 0:
        parser.error("--limit must be nonnegative")
    opcodes = DOCUMENTED_OPCODES if args.all else args.opcodes or DEFAULT_OPCODES
    if len(set(opcodes)) != len(opcodes):
        parser.error("--opcodes must not contain duplicates")

    total = 0
    try:
        with atomic_file(args.output, "w") as stream:
            for opcode in opcodes:
                cases = load_cases(opcode, args.source, args.cache_root / CACHE_NAME)
                for index, case in enumerate(cases[:args.limit or None]):
                    try:
                        write_case(stream, int(opcode, 16), index, case)
                    except (KeyError, ValueError) as error:
                        raise ValueError(f"{opcode} case {index}: {error}") from error
                    total += 1
    except (OSError, ValueError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")
    print(f"Wrote {total} cases from {len(opcodes)} opcodes to {args.output.resolve()}")


if __name__ == "__main__":
    main()

