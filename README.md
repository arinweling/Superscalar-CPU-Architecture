# IITB-CPU — Two-Way Superscalar Out-of-Order Core (VHDL)

A 16-bit, two-way superscalar, out-of-order implementation of **IITB-CPU** — a teaching ISA originally specified for IIT Bombay's **EE-224: Digital Design** course project (see `ISA( EE 224)/EE-224-Project-1-CPU-IITB (1).pdf`, which itself only asks for a simple single-issue datapath+FSM). This implementation was instead built as the course project for **EE-739: Advanced Processor Design**, using the EE-224 ISA as the target instruction set but backing it with a Tomasulo-style out-of-order back end: register renaming, a Reorder Buffer (ROB), and Reservation Stations, issuing up to two instructions per cycle out of program order and retiring them in order. See `Report/ee739.pdf` ("Two-Way Superscalar Out-of-Order Core", Team 12 — Arin Weling, Jaswant S, Atharva Kolte, Viraansh Sontakkey, May 2025) for the design report.

The RTL was built in **Quartus Prime 18.1.0 Lite Edition** targeting a **MAX 10 (10M08DAF484C8G)**, and simulated with **ModelSim-Altera** via NativeLink.

## Repository Layout

```
ISA( EE 224)/    Course-provided ISA / project specification (PDF)
Report/          Project write-up / design report (ee739.pdf)
Vhdl Files/      All VHDL source (RTL + testbench)
Python Scripts/  Helper script to hand-assemble programs into the memory/register init files
txt files/       Memory.txt / Register.txt — plaintext initial contents loaded by the testbench
```

### `Vhdl Files/`

| File | Purpose |
|---|---|
| `CPU.vhdl` | Top-level `CPU` entity — wires together the ROB, fetch/decode/RS front end, RS+PRF issue logic, and the execute stage. |
| `if_id.vhdl` | `FetchDecodeRS_Top` — fetch and decode, dispatches up to 2 instructions/cycle into the reservation stations. |
| `new_rs.vhdl` | `RS_PRF_TOP` — reservation stations + physical register file (PRF), handles register renaming, wakeup/select, and issues to 2 ALU lanes + 1 memory lane. |
| `rob.vhdl` | `rob_core` — reorder buffer; tracks in-flight instructions, handles in-order retirement and branch misprediction signaling. |
| `exec.vhdl` | `exec_stage` — execution stage wrapping the ALU(s) for the issued lanes, produces the write-back/broadcast bus. |
| `alu.vhdl` | ALU and its primitives: `Full_Adder`, `Ripple_Adder`, `Full_Subtractor`, `multy` (multiplier), and the top-level `alu` entity. |
| `Memory.vhdl` | `Memory2Way` — dual-read/single-write 500×16 memory, initialized from `txt files/Memory.txt`. Instantiated inside `FetchDecodeRS_Top` as instruction memory, fetching two consecutive instructions per cycle. |
| `sign_extender.vhdl` | Sign-extension helper for immediate fields. |
| `left_shifter.vhdl` | Left-shift unit, instantiated in `FetchDecodeRS_Top` to compute `BEQ` branch targets. |
| `Testbench.vhdl` | Top-level testbench: instantiates `CPU` as `DUT`, drives clock/reset, and preloads memory from `txt files/Memory.txt`. |
| `full_adder.vhdl` | Full-adder cell. The adders wired into the datapath are declared inside `alu.vhdl` (`Full_Adder`, `Ripple_Adder`) and `if_id.vhdl` (`Full_Adder_new`). |

## Instruction Set — IITB-CPU

IITB-CPU is a 16-bit, 8-register (`R0`–`R7`) teaching ISA based on the Little Computer Architecture. Per the spec, `R7` is dedicated as the Program Counter, and the architecture defines a condition-code register with Carry (`C`) and Zero (`Z`) flags. There are three fixed-width (16-bit) instruction formats and 14 instructions:

| Format | Layout |
|---|---|
| R-type | `Opcode(4) · RA(3) · RB(3) · RC(3) · Unused(1) · CZ(2)` |
| I-type | `Opcode(4) · RA(3) · RB(3) · Immediate(6, signed)` |
| J-type | `Opcode(4) · RA(3) · Immediate(9, signed)` |

| Mnemonic | Opcode | Format | Assembly | Action |
|---|---|---|---|---|
| `ADD` | `0000` | R | `add rc, ra, rb` | `RC = RA + RB` |
| `ADI` | `0001` | I | `adi rb, ra, imm6` | `RB = RA + sext(imm6)` |
| `SUB` | `0010` | R | `sub rc, ra, rb` | `RC = RA - RB` |
| `MUL` | `0011` | R | `mul rc, ra, rb` | `RC = RA[3:0] * RB[3:0]` |
| `AND` | `0100` | R | `and rc, ra, rb` | `RC = RA AND RB` |
| `ORA` | `0101` | R | `ora rc, ra, rb` | `RC = RA OR RB` |
| `IMP` | `0110` | R | `imp rc, ra, rb` | `RC = RA implies RB` (`NOT RA OR RB`) |
| `LHI` | `1000` | J | `lhi ra, imm8` | `RA = imm8 << 8` (upper byte = imm, lower byte cleared) |
| `LLI` | `1001` | J | `lli ra, imm8` | `RA = imm8` (lower byte = imm, upper byte cleared) |
| `LW` | `1010` | I | `lw ra, rb, imm6` | `RA = MEM[RB + imm6]` |
| `SW` | `1011` | I | `sw ra, rb, imm6` | `MEM[RB + imm6] = RA` |
| `BEQ` | `1100` | I | `beq ra, rb, imm6` | if `RA == RB`: `PC += imm6 * 2` |
| `JAL` | `1101` | J | `jal ra, imm9` | `RA = PC`; `PC += imm9 * 2` |
| `JLR` | `1111` | R | `jlr ra, rb` | `RA = PC`; `PC = RB` |

See `ISA( EE 224)/EE-224-Project-1-CPU-IITB (1).pdf` for the full, authoritative course-issued ISA specification, and `Report/ee739.pdf` for the microarchitecture write-up (pipeline stages, ROB/RS design, and results) written for this specific implementation.

## Microarchitecture Overview

- **Fetch/Decode** (`FetchDecodeRS_Top`): fetches and decodes up to 2 instructions/cycle, stalls on `rs_stall` from the RS, and redirects the PC on branch resolution (`branch_dec` / `branch_addr`).
- **Rename + Issue** (`RS_PRF_TOP`): 16-entry reservation station, 64-entry physical register file (renaming 8 architectural registers), dispatches up to 2 instructions/cycle to 2 ALU lanes and 1 memory lane, and broadcasts results on a common write-back bus for wakeup.
- **Reorder Buffer** (`rob_core`): 32-entry ROB, inserts up to 2 speculative instructions/cycle, retires up to 1/cycle in program order, and drives branch-misprediction recovery.
- **Execute** (`exec_stage`): 2 ALU pipelines (add/sub/mul/logic) driven by `alu.vhdl`, plus a third MEM broadcast lane.

Write-back lanes are 22 bits wide: `tag[5:0] & value[15:0]`, three lanes packed into a 66-bit bus shared by `exec.vhdl`, `new_rs.vhdl`, and `rob.vhdl`.

## Toolchain / Build

The Quartus project lives alongside the original working copy of `Vhdl Files/`. The authoritative build configuration is `DUT.qsf`:

- **Quartus Prime 18.1.0 Lite Edition**, device **MAX 10 10M08DAF484C8G**, project created 6 May 2025
- **Top-level entity:** `CPU`
- **Simulator:** ModelSim-Altera (VHDL-93) via NativeLink; testbench module `Testbench`, design instance `DUT`

Files `DUT.qsf` compiles (14): `alu`, `CPU`, `controller`, `DataPath`, `exec`, `if_id`, `left_shifter`, `Memory`, `new_rs`, `Register_16bit`, `Register_File`, `rob`, `sign_extender`, `Testbench`.

Notable points about that list:

- **`new_rs.vhdl` is the live reservation-station source.** `RS.vhdl` (24 KB) and `rs_template.vhdl` exist in the original directory but are **not** in the build — they are earlier drafts.
- **`controller.vhdl`, `DataPath.vhdl`, `Register_File.vhdl`, `Register_16bit.vhdl`** are the separate *single-issue* FSM+datapath design the EE-224 handout asks for. `DataPath` instantiates `Register_File`/`Register_16bit`, but they sit outside the out-of-order hierarchy — `CPU.vhdl` instantiates only `rob_core`, `FetchDecodeRS_Top`, `RS_PRF_TOP`, and `exec_stage`.
- `full_adder.vhdl` and `ripple_adder.vhdl` are **not** in the build.

### Files in the original directory

The original working copy additionally contains the project files (`AppleM69ProMax.qpf`, `DUT.qsf`, `DUT.qws`, `DUT_nativelink_simulation.rpt`), six VHDL sources (`controller`, `DataPath`, `Register_File`, `Register_16bit`, `ripple_adder`, `RS`, `rs_template`), and 11 `.bak` revisions. All 11 files present in both copies are byte-for-byte identical (SHA-256 verified), so no source has drifted between them.

### Before simulating

`Testbench.vhdl:21` and `Memory.vhdl:36` hardcode an absolute path to `Memory.txt` — `C:\Users\Arin Weling\Desktop\Apple M69 Pro Max\...` — which reflects the project's earlier location. Update it in both files to match your local checkout before running.

`Memory.txt` has 501 lines while the init loops read `0 to 500`; line 501 is the cycle-count metadata written by `user.py` rather than an instruction word, so the loop bound should be `0 to 499`.

## Programming / Assembling Test Programs

`Python Scripts/user.py` is a small interactive assembler/loader: it prompts for data memory writes, register writes, or instructions (by mnemonic, e.g. `ADD`, `LW`, `BEQ`, ...), encodes them into 16-bit binary strings, and writes the result into `txt files/Memory.txt` and `txt files/Register.txt`.

```
python "Python Scripts/user.py"
```

It will ask whether to reset memory/registers, then loop asking for `0` (data memory write), `1` (register write), or `2` (instruction write) until you enter `-1` to save and exit.
