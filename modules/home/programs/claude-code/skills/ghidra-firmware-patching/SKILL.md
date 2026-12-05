---
name: ghidra-firmware-patching
description: >-
  Workflow and guardrails for reverse engineering and binary-patching raw MCU
  firmware (ARM Cortex-M, STM32-like, bare-metal bins/Intel HEX) with
  ghidra-mcp and Unicorn emulation. Use when analyzing firmware in Ghidra MCP,
  recovering missing callers or dispatch tables, designing inline binary
  patches, or verifying patched .bin/.hex images.
---

# Ghidra MCP and MCU Firmware Patching

## Ghidra MCP GUI guardrails

- When `list_instances` returns empty, ask the user to launch Ghidra GUI with
  the MCP plugin instead of silently working around it.
- **Never call `open_project`** (from the `headless` tool group) against a GUI
  instance (`server_kind: "gui"`). It closes the active GUI project and holds
  the target `.lock` in the JVM while leaving `get_project_info` and
  `list_project_files` stuck on the closed handle (`file_count: -1`), forcing a
  GUI restart. If the GUI has a different project open, ask the user to switch
  projects in Ghidra GUI.
- If an existing program opens with `read_only: true` (older Ghidra DB format
  blocks `create_function` and `disassemble_bytes`), import a fresh writable
  copy into a subfolder (for example `/v2`).
- **Never pass `language=...` to `import_file` on an Intel `.hex` file** - it
  imports the ASCII hex text as raw bytes at `0x0`. Convert or import the raw
  `.bin` with `auto_analyze: false`, then:
  1. `set_image_base` to the app flash base (from the `.hex` extended linear
     address record or vector table).
  2. `create_memory_block` for SRAM (for example `0x20000000`, `rw-`).
  3. `create_function` at Reset_Handler and missed entry points, then
     `run_analysis`.

## Recovering all callers and state invariants before patching

Never patch a function from its own decompilation alone.

1. **Do not trust empty `get_xrefs_to` on raw MCU firmware.** Auto-analysis
   misses dispatch-table handlers and unlinked callers. Scan the raw `.bin` for
   direct branches (Thumb-2 `BL`/`B.W` encodings) and odd function pointers in
   tables, locate enclosing prologues, call `create_function`, and decompile
   every caller.
2. **Audit every reader and writer of every touched struct field.** Search
   literal-pool occurrences of the struct base address (`search_byte_patterns`)
   and inspect every referencing function.
3. **Check caller-side ordering invariants**:
   - Confirm whether callers write fresh inputs before or after calling the
     patched function.
   - Check what error, disconnect, sleep/wakeup, and user-cancel paths leave in
     sibling fields (stale values frequently cause false triggers).
   - Verify register liveness at every call site (clobber only caller-saved
     registers).

## Patching and three-stage verification

1. **Quick raw disassembly on NixOS**: `llvm-objdump` does not accept GNU
   `-b binary`. Disassemble raw Thumb-2 slices with:
   `nix shell nixpkgs#llvm -c llvm-mc --disassemble -triple=thumbv7m-none-eabi --show-encoding`.
2. **Static re-decompile**: import the patched `.bin` into Ghidra at the real
   base address, create/decompile the patched function, and verify every
   PC-relative literal load and branch target in the decompiled C.
3. **Control-vs-candidate emulation**: `ghidra-mcp`'s `emulate_function` is
   x86-only (`Undefined register: ESP` on ARM). Run the actual patched bytes in
   Unicorn:
   `nix shell --impure --expr 'with import <nixpkgs> {}; python3.withPackages (ps: [ ps.unicorn ])' -c python3 test.py`.
   Include a control run against the stock or buggy binary that reproduces the
   reported failure, plus edge cases (disconnect-reconnect, stale fields,
   boundary values, manual overrides, out-of-range inputs).
4. **Container round-trip (`.hex` <-> `.bin`)**:
   - Preserve original line endings (CRLF) and record layout; recompute Intel
     HEX checksums.
   - Assert parsing the output `.hex` back to bytes matches the patched `.bin`
     bit-for-bit.
   - Assert only the intended byte range differs from stock (bootloader, vendor
     signature/device header, and flasher metadata untouched).
