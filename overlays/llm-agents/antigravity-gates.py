"""Patch the "account is not eligible in your region" gates out of Antigravity.

Two binaries are handled:

  agy              the CLI (also runs as `agy --hub` for the IDE)
  language_server  the language server shipped with antigravity-hub

Gate shapes and fixes follow vezlin1/antigravity-bypass-russia
(src/core/opcodes.rs), the reference implementation that tracks the upstream
binaries version by version.

Every gate is `test rax,rax / jne <error> / test rcx,rcx / je <skip> /
cmp byte [rcx+8],0 / jne <skip>`: rcx is the auth result and +8 is its
"ineligible" flag.  Blanking the comparison leaves the flags of `test rcx,rcx`
set (rcx is non-nil there), so `jne` always takes the skip branch and the
eligibility check never reports the account as ineligible.

Profiles, in the order they are tried:

  backend-v5  login gate (validateEligibilityWithRetry) + consumer plan gate
              (checkConsumerPlanEligibility, CLI 1.5.28+) + plan picker + hub gate
  backend-v4  login gate only + hub gate
  long-v2     older CLIs: 1..2 login gates inside the diagnostic helper

The diagnostic helper gate is left stock when a backend gate is found: it only
runs from the backend gate's error path, and a patched helper next to a stock
backend gate means a partially patched file.

CLI 1.5.28+ also runs a "unified" login flow that lists consumer plans right
after sign-in and asks the user to pick one. On a network Google does not serve
it lists zero plans and a refusal such as "your account is not eligible ...
not currently available in your location", which stops a fresh login even with
the gates above patched; dropping the picker makes the CLI continue with the
plan it would use anyway.
"""

import re
import struct
import sys

# Go encodes the plan gate's stack load with a 32-bit displacement, and the
# call may or may not be preceded by a 1-byte alignment NOP.

BACKEND_ORIG = re.compile(
    rb"\x48\x85\xc0\x0f\x85...."
    rb"\x48\x85\xc9\x0f\x84...."
    rb"\x80\x79\x08\x00"
    rb"\x0f\x85...."
    rb"\x48\x89\xc8\x90?\xe8....",
    re.DOTALL,
)
BACKEND_DONE = re.compile(
    rb"\x48\x85\xc0\x0f\x85...."
    rb"\x48\x85\xc9\x0f\x84...."
    rb"\x90\x90\x90\x90"
    rb"\x0f\x85...."
    rb"\x48\x89\xc8\x90?\xe8....",
    re.DOTALL,
)

PLAN_ORIG = re.compile(
    rb"\x48\x85\xc0\x0f\x85...."
    rb"\x48\x85\xc9\x0f\x84...."
    rb"\x80\x79\x08\x00"
    rb"\x0f\x85...."
    rb"\x48\x8b\x94\x24....\x48\x8b\x02\xff\xd0\x90?"
    rb"\x84\xc0\x0f\x85...."
    rb"\x48\x8b\x84\x24....\x90?\xe8....",
    re.DOTALL,
)
PLAN_DONE = re.compile(
    rb"\x48\x85\xc0\x0f\x85...."
    rb"\x48\x85\xc9\x0f\x84...."
    rb"\x90\x90\x90\x90"
    rb"\x0f\x85...."
    rb"\x48\x8b\x94\x24....\x48\x8b\x02\xff\xd0\x90?"
    rb"\x84\xc0\x0f\x85...."
    rb"\x48\x8b\x84\x24....\x90?\xe8....",
    re.DOTALL,
)

LONG_ORIG = re.compile(
    rb"\x48\x85\xc0\x0f\x84...."
    rb"\x80\x78\x08\x00"
    rb"(?:\x0f\x1f\x40\x00)?"
    rb"\x0f\x85....",
    re.DOTALL,
)
LONG_DONE = re.compile(
    rb"\x48\x85\xc0\x0f\x84...."
    rb"\x90\x90\x90\x90"
    rb"(?:\x0f\x1f\x40\x00)?"
    rb"\x0f\x85....",
    re.DOTALL,
)

# App 2.40.0 grew the frame, so the stack load in the hub gate uses a 32-bit
# displacement; only the first six bytes are rewritten and both forms share it.
HUB_ORIG = re.compile(
    rb"\x80\x78\x08\x00\x74."
    rb"\x48\x8b(?:.\x24.|[\x84\x8c\x94\x9c\xa4\xac\xb4\xbc]\x24....)"
    rb"\x48\x89.\x60",
    re.DOTALL,
)
HUB_DONE = re.compile(
    rb"\xc6\x40\x08\x01\x90\x90"
    rb"\x48\x8b(?:.\x24.|[\x84\x8c\x94\x9c\xa4\xac\xb4\xbc]\x24....)"
    rb"\x48\x89.\x60",
    re.DOTALL,
)

# plan picker Start: force the inactive branch it takes when AGY_UNIFIED_LOGIN is off
PICKER_ORIG = re.compile(
    rb"\x4c\x8d\xa4\x24\x48\xfa\xff\xff"
    rb"\x4d\x3b\x66\x10\x0f\x86...."
    rb"\x55\x48\x89\xe5\x48\x81\xec\x30\x06\x00\x00\x0f\x1f\x00"
    rb"\x48\x85\xc0\x0f\x84....\x48\x85\xdb\x0f\x84...."
    rb"\x48\x89\x84\x24\x40\x06\x00\x00\x48\x89\x9c\x24\x48\x06\x00\x00"
    rb"\x88\x8c\x24\x50\x06\x00\x00\x90"
    rb"\x48\x8d\x05....\xbb\x11\x00\x00\x00\xb9\x01\x00\x00\x00\x0f\x1f\x44\x00\x00"
    rb"\xe8....\x84\xc0\x0f\x84....",
    re.DOTALL,
)
PICKER_DONE = re.compile(
    rb"\x4c\x8d\xa4\x24\x48\xfa\xff\xff"
    rb"\x4d\x3b\x66\x10\x0f\x86...."
    rb"\x55\x48\x89\xe5\x48\x81\xec\x30\x06\x00\x00\x0f\x1f\x00"
    rb"\x48\x85\xc0\x0f\x84....\x48\x85\xdb\x0f\x84...."
    rb"\x48\x89\x84\x24\x40\x06\x00\x00\x48\x89\x9c\x24\x48\x06\x00\x00"
    rb"\x88\x8c\x24\x50\x06\x00\x00\x90"
    rb"\x48\x8d\x05....\xbb\x11\x00\x00\x00\xb9\x01\x00\x00\x00\x0f\x1f\x44\x00\x00"
    rb"\xe8....\x31\xc0\x0f\x84....",
    re.DOTALL,
)

NOP4 = b"\x90\x90\x90\x90"
HUB_FIX = b"\xc6\x40\x08\x01\x90\x90"
PICKER_FIX = b"\x31\xc0"

# name -> (orig, done, fix, fix_at, guard_at, guard_len); negative fix_at counts from the end
GATES = {
    "backend": (BACKEND_ORIG, BACKEND_DONE, NOP4, 18, 9, 19),
    "plan": (PLAN_ORIG, PLAN_DONE, NOP4, 18, 9, 19),
    "long": (LONG_ORIG, LONG_DONE, NOP4, 9, None, None),
    "hub": (HUB_ORIG, HUB_DONE, HUB_FIX, 0, None, None),
    "picker": (PICKER_ORIG, PICKER_DONE, PICKER_FIX, -8, None, None),
}

MAX_SITES = {"backend": 1, "plan": 1, "long": 2, "hub": 1, "picker": 1}


def executable_sections(data):
    if data[:4] != b"\x7fELF":
        raise SystemExit("not an ELF file")
    if data[4] != 2:
        raise SystemExit("not ELF64")
    if struct.unpack_from("<H", data, 0x12)[0] != 0x3E:
        raise SystemExit("not x86_64")
    shoff = struct.unpack_from("<Q", data, 0x28)[0]
    shentsize = struct.unpack_from("<H", data, 0x3A)[0]
    shnum = struct.unpack_from("<H", data, 0x3C)[0]
    out = []
    for index in range(shnum):
        base = shoff + index * shentsize
        sh_type = struct.unpack_from("<I", data, base + 4)[0]
        sh_flags = struct.unpack_from("<Q", data, base + 8)[0]
        if sh_type == 1 and sh_flags & 0x4:
            out.append(
                (
                    struct.unpack_from("<Q", data, base + 0x18)[0],
                    struct.unpack_from("<Q", data, base + 0x20)[0],
                )
            )
    return out


def branches_share_target(code, guard_at, guard_len):
    """The two conditional jumps of a gate must land on the same address."""
    guard = code[guard_at : guard_at + guard_len]
    if len(guard) < 19:
        return False
    je = struct.unpack_from("<i", guard, 5)[0]
    jne = struct.unpack_from("<i", guard, len(guard) - 4)[0]
    return 9 + je == len(guard) + jne


def find_gates(data):
    """Return {gate: [(offset, patched, code)]} for every executable section."""
    found = {name: [] for name in GATES}
    for offset, size in executable_sections(data):
        blob = bytes(data[offset : offset + size])
        for name, (orig, done, _fix, _at, guard_at, guard_len) in GATES.items():
            for match in orig.finditer(blob):
                code = match.group(0)
                if guard_at is not None and not branches_share_target(
                    code, guard_at, guard_len
                ):
                    raise SystemExit(
                        f"{name} gate branches diverge at {offset + match.start():#x}"
                    )
                found[name].append((offset + match.start(), False, code))
            for match in done.finditer(blob):
                found[name].append((offset + match.start(), True, match.group(0)))
    for name, sites in found.items():
        sites.sort()
        if len(sites) > MAX_SITES[name]:
            where = ", ".join(f"{site[0]:#x}" for site in sites)
            raise SystemExit(
                f"{name}: {len(sites)} gates ({where}), expected <= {MAX_SITES[name]}"
            )
    return found


def apply(data, sites, fix, fix_at, changes):
    for gate_at, done, code in sites:
        if done:
            continue
        at = gate_at + (len(code) + fix_at if fix_at < 0 else fix_at)
        data[at : at + len(fix)] = fix
        changes += 1
    return changes


def plan_agy(found):
    """Pick the profile that matches the gates present in the binary."""
    backend = found["backend"]
    plan = found["plan"]
    long = found["long"]
    hub = found["hub"]
    picker = found["picker"]
    if backend:
        if any(done for _at, done, _code in long):
            raise SystemExit("agy: patched diagnostic gate next to a backend gate")
        if plan and len(picker) != 1:
            raise SystemExit(
                f"agy: {len(picker)} plan picker gates, expected 1 for a plan gate profile"
            )
        gates = [("backend", backend), ("plan", plan), ("picker", picker)]
        profile = "backend-v5" if plan else "backend-v4"
    else:
        if not 1 <= len(long) <= 2:
            raise SystemExit(
                f"agy: no backend gate and {len(long)} diagnostic gates, expected 1..2"
            )
        if picker:
            raise SystemExit("agy: plan picker without a backend gate")
        gates = [("long", long)]
        profile = "long-v2"
    return profile, gates, hub


def main(kind, path):
    with open(path, "rb") as handle:
        data = bytearray(handle.read())
    found = find_gates(data)
    changes = 0
    if kind == "agy":
        profile, gates, hub = plan_agy(found)
        for name, sites in gates:
            _orig, _done, fix, fix_at, _ga, _gl = GATES[name]
            changes = apply(data, sites, fix, fix_at, changes)
        changes = apply(data, hub, HUB_FIX, 0, changes)
    elif kind == "hub":
        hub = found["hub"]
        if len(hub) != 1:
            raise SystemExit(f"hub: {len(hub)} gates, expected 1")
        profile = "hub"
        gates = [("hub", hub)]
        changes = apply(data, hub, HUB_FIX, 0, changes)
    else:
        raise SystemExit(f"unknown kind {kind!r}")
    if changes:
        with open(path, "wb") as handle:
            handle.write(data)
    summary = ", ".join(f"{name}={len(sites)}" for name, sites in gates)
    if kind == "agy":
        summary += f", hub={len(found['hub'])}"
    print(f"{kind}: {changes} gates patched, profile {profile}, {summary}")


main(sys.argv[1], sys.argv[2])
