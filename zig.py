#!/usr/bin/python
import subprocess
import sys

STUB = """\
const std = @import("std");

pub fn main() !void {{
{code}
}}
"""


def main():
    code = sys.stdin.read()
    prog = STUB.format(code=code)

    with open("prog.zig", mode="w") as f:
        _ = f.write(prog)

    _ = subprocess.call(
        ["/usr/bin/zig", "build-exe", "prog.zig"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    _ = subprocess.check_output(
        ["./prog"],
        text=True,
    )


if __name__ == "__main__":
    main()
