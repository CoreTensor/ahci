<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# ahci design

Architecture of the AHCI 1.3.1 host bus adapter and its SATA transport,
link and PHY-interface layers. Entity names match file names
(`rtl/<entity>.vhd`, `rtl/sata/<entity>.vhd`); shared blocks named here
(`pci_cfg_msix`, `dma_arbiter`, `dmem_dma_engine`, `msix_engine`,
`rv32i_base_pkg`) come from the `common` submodule.

## 1. Overview

Top level `ahci_top` (`rtl/ahci_top.vhd`), generic `G_NUM_PORTS`
(default 4); specs AHCI 1.3.1 and Serial ATA 3.0; one clock, `clk`.
External interfaces:

| Interface | Signals | Purpose |
|---|---|---|
| PCIe config | `cfg_addr[7:0]`, `cfg_wdata`, `cfg_wen`, `cfg_be`, `cfg_ren`, `cfg_rdata` | Type 0 config space (`pci_cfg_msix`) |
| BAR0 MMIO | `s_axi_in` / `s_axi_out` (AXI4-Lite slave records) | HBA and port registers |
| DMA | `m_axi_*` flat AXI4 master, 64-bit address, 128-bit data | Command list, command tables, PRDT data, received-FIS writes |
| MSI-X | `msi_axi_out` / `msi_axi_in` (AXI4-Lite master records) | Interrupt message writes |
| SATA x4 | `sataN_tx_data/charisk/valid`, `sataN_rx_*`, `sataN_oob_tx_comreset/comwake`, `sataN_oob_rx_cominit/comwake` | Dword-level transceiver (or mock) interface per port |
| LEDs | `em_led_activity/locate/fault[3:0]` | Enclosure-management LED outputs |

The SATA port list is always four wide; internal per-port arrays are
`0 to 3`, so `G_NUM_PORTS` is 1-4 and higher ports are tied off by
`gen_unused_ports`. The FPGA harnesses use 1.

## 2. Block diagram and dataflow

```
            cfg_*                 s_axi (BAR0)
              |                        |
       +--------------+        +----------------+
       | pci_cfg_msix |        | ahci_regs_hba  |  CAP GHC IS PI VS CAP2 EM BOHC
       +--------------+        +----------------+
        msix_enable |            port_addr/wr/rd | (decode >= 0x100)
                    |      +---------------------+---------- x G_NUM_PORTS ---+
                    |      | ahci_regs_port  --> ahci_port_fsm                 |
                    |      |   CLB/FB/CI/SACT     (ST/FRE/DET -> engine_en)    |
                    |      |        |                                          |
                    |      |  ahci_port_engine                                 |
                    |      |   +-- app_core (APP RV32I + firmware ROM)         |
                    |      |   +-- ahci_dmem_dma  (DMEM -> host FIS area)      |
                    |      |   +-- ahci_dma_prdt  (PRDT scatter-gather)        |
                    |      |   +-- ahci_data_width_cvt (128b <-> 32b)          |
                    |      |        | FIS records / data dwords                |
                    |      |  sata_fis_txrx   (transport)                      |
                    |      |  sata_link_layer (primitives, CRC, scrambling)    |
                    |      |  sata_phy_if     (OOB, ALIGN, RX FIFO) --> sataN_* |
                    |      +--------------------------------------------------+
                    |        dma_cmd / dma_fis / dma_prdt (per-port, round-robin mux)
                    |                 |
     +---------------+       +----------------+
     | msix_engine   |<------| ahci_irq_agg   |        +-------------+
     | 1 vector      |       | IS&IE, GHC.IE  |        | dma_arbiter |--> m_axi_*
     +---------------+       +----------------+        | 2 RD + 2 WR |
         msi_axi_*                                     +-------------+
```

A command flows as follows:

1. Software writes PxCI (BAR0 → `ahci_regs_hba` → `ahci_regs_port`).
2. APP firmware sees the CI change, DMA-fetches the command header and
   CFIS into CSRs, and sends the H2D FIS (`sata_fis_txrx` →
   `sata_link_layer` → `sata_phy_if`).
3. On DMA Activate or PIO Setup the APP starts `ahci_dma_prdt`, which
   moves data between host memory (128-bit AXI) and the 32-bit SATA
   stream through `ahci_data_width_cvt`.
4. The final D2H or SDB FIS lands in APP data memory; firmware copies it
   to the host received-FIS area (`ahci_dmem_dma`), writes PRDBC, clears
   CI/SACT and posts PxIS bits. `ahci_irq_agg` feeds `msix_engine`.

## 3. PCIe function

`pci_cfg_msix` (common) gets literal generics in `ahci_top`: ID
`1234:0106`, class `010601` (SATA AHCI), subsystem `1234:0002`, 4 KB BAR0
(mask `FFFFF000`), PM capability at 0x40 chained to MSI-X at 0x50 (1
vector, table BAR0+0x800, PBA BAR0+0xC00). `pci_ahci_pkg` holds the same
values as named constants for testbenches and integrations. Only
`msix_enable` and `msix_func_mask` are used; `bar0_base`, `bus_master_en`
and `intx_disable` gate nothing, and there is no INTx output. Config space
is reset by the external `rst` only.

## 4. Register model

### 4.1 HBA global registers (`ahci_regs_hba`)

`ahci_regs_hba` is the AXI4-Lite slave. It decodes `araddr/awaddr[11:0]`.
Addresses at or above `AHCI_PORT_BASE` (0x100), including the MSI-X
table/PBA offsets 0x800/0xC00, go to the port register instances as a
1-cycle `port_rd_en` / `port_wr_en` strobe plus `port_addr[9:0]`; the
instance is selected by `addr[9:7]` (see BUGS.md). Everything else is
handled locally:

| Offset | Register | Behaviour |
|---|---|---|
| 0x00 | CAP | Constant `AHCI_CAP_VALUE` (`ahci_regs_pkg`): S64A, SNCQ, SSNTF, SALP, SCLO, ISS=Gen1, SAM, SPM, FBSS, PMD, SSC, NCS=32 slots, EMS, NP=4; PSC=0 (see BUGS.md) |
| 0x04 | GHC | HR is a self-clearing pulse that drives `hba_reset`. IE is read/write. AE resets to 1 and can only be set |
| 0x08 | IS | Bits 3:0 OR in each port's `is_out` (PxIS & PxIE ≠ 0) every cycle. Write 1 to clear |
| 0x0C | PI | Constant 0xF. Not derived from `G_NUM_PORTS` |
| 0x10 | VS | 0x00010301 |
| 0x14/0x18 | CCC_CTL/PORTS | Storage only (CAP.CCCS=0) |
| 0x1C/0x20 | EM_LOC/EM_CTL | LED messages, transmit-only, activity LED hardware-driven (ALHD) |
| 0x24 | CAP2 | APST only (0x4) |
| 0x28 | BOHC | Storage only (CAP2.BOH=0) |
| 0x40-0x4C | EM buffer | Four dwords. EM_CTL.TM latches bit 17 (locate) and bit 18 (fault) of dword *i* into port *i*'s LEDs |

`em_led_activity` is wired directly to each port engine's `busy` output
(APP not halted, so it is on whenever the port's command engine is enabled).

### 4.2 Port registers (`ahci_regs_port`, one per port)

The standard 0x80-byte port block: PxCLB/CLBU, PxFB/FBU, PxIS, PxIE,
PxCMD, PxTFD, PxSIG, PxSSTS, PxSCTL, PxSERR, PxSACT, PxCI, PxSNTF, PxFBS
and PxDEVSLP. Reads are registered (`rd_data_r`). Behaviour:

- **Bases:** `clb_base` is forced 1 KB aligned, `fb_base` 256 B aligned.
- **PxCI / PxSACT:** RW1S from software; hardware clears bits through
  `ci_clear` / `sact_clear` (APP CSR writes). **PxIS / PxSERR:** set by
  hardware, write 1 to clear.
- **PxCMD:** the writable fields are ST, SUD, POD, CLO, FRE, PMA, APSTE,
  ATAPI, DLAE, ALPE, ASP and ICC. CR, FR and CCS mirror hardware, and
  FBSCP is forced to 1. ICC is cleared by the APP (`icc_clear`). CLO is
  cleared by the port FSM (only in RUNNING), which also clears TFD.BSY
  and TFD.DRQ for one cycle before PxTFD is reloaded from the APP.
- **PxFBS:** EN can be written only while ST=0. DEC is write-1 and clears
  SDE. DEV is writable. SDE and DWE are set by the APP firmware.
- **PxTFD, PxSIG:** from the APP (`tfd_sts`, `tfd_err`, `sig_out`);
  `sig_out` is never updated from its reset value 0xFFFFFFFF.
  **PxSSTS:** DET from the port FSM, SPD = Gen1 while `link_up`, IPM
  directly from the APP's `ipm_out` (`ipm_status_in`; the link-state
  fallback `ssts_ipm` computed in `ahci_top` is not used).

PxIS sources, assembled in `ahci_top`:

| Bit | Source |
|---|---|
| DHRS, PSS, DSS, SDBS, DPS, TFES, IPMS | APP (`is_*` pulses; DPS also comes from the PRDT I-bit through the APP) |
| PCS | port FSM, any `link_up` edge |
| PRCS | port FSM, any `phy_ready` edge |
| IFS | `link_error` or `frame_error` from the link layer |

PxSERR sources: DIAG.N = PRCS, DIAG.C = link CRC error, ERR.T = frame
error, ERR.P = transport `fis_error`.

### 4.3 Port FSM (`ahci_port_fsm`)

The port FSM implements the AHCI section 5 start/stop sequencing. Its
states are RESET, IDLE, WAIT_CLB_FB, FIS_RX_ENABLE, LINK_BRINGUP, RUNNING,
STOPPING and ERROR_RECOVERY.

- **COMRESET:** PxSCTL.DET becoming 1 (in RESET, IDLE, WAIT_CLB_FB or
  ERROR_RECOVERY) pulses `oob_start` (the PHY's `phy_reset`) and enters
  LINK_BRINGUP (DET=1); OOB completion with the link up sets
  PxSSTS.DET=3.
- **FRE / ST:** FRE with the link up sets FR; ST enables the command
  engine (`cmd_engine_en`) and sets CR. Clearing ST enters STOPPING,
  which waits for the engine and FIS receive to go idle or for
  `G_TIMEOUT_VAL` cycles (default 50M); with FRE still 1, FIS receive
  never goes idle, so it always waits the full timeout.
- **Errors:** a latched error (`error_latch` in `ahci_top`, set by TFES or
  by link, frame or FIS errors) in RUNNING, or link loss in RUNNING or
  FIS_RX_ENABLE, moves the FSM to ERROR_RECOVERY. It leaves that state when software clears ST or issues
  a COMRESET; either action clears the latch.

## 5. In-memory structures and DMA

### 5.1 Structures (`ahci_pkg`)

`ahci_pkg` defines the AHCI 1.3.1 structures: the 32-byte command header
(DW0 = CFL/A/W/P/R/B/C/PMP/PRDTL, DW1 = PRDBC, DW2-3 = CTBA), the command
table (CFIS 0x00, ACMD 0x40, PRDT 0x80), the 16-byte PRDT entry (DBA, DBC,
I) and the received-FIS area (DSFIS 0x00, PSFIS 0x20, RFIS 0x40, SDBFIS
0x58, UFIS 0x60).

### 5.2 DMA channels and arbitration

Each port engine has three DMA clients: `dma_cmd` (read, `app_core`
DMA_CMD: header/CFIS/ACMD fetch, each 128-bit beat copied to CSRs
DMA_BUF0..3), `dma_prdt` (read or write, `ahci_dma_prdt`) and `dma_fis`
(write, `ahci_dmem_dma`: APP DMEM → host). For each class `ahci_top`
picks one port with a registered round-robin selector (`cmd_port_sel`,
`fis_port_sel`, `prdt_port_sel`) and muxes it into `dma_arbiter` (2 read
channels: command fetch, PRDT read; 2 write: FIS, PRDT; fixed priority).
Responses route back through the same selectors. Request `len` is a
16-byte AXI beat count; bursts are INCR.

### 5.3 PRDT engine (`ahci_dma_prdt`)

The APP starts the engine with `prdt_base` (CTBA + 0x80), `prdt_count`
(PRDTL) and a direction (0 = device → memory, 1 = memory → device).

It prefetches up to `G_PREFETCH_ENTRIES` (default 8) entries per burst
into a local cache, rejects entries whose DBC bit 0 is 0 (odd byte count),
and splits each entry into chunks at 4 KB boundaries: memory → device is
an AXI read streamed to the width converter; device → memory is an AXI
write with a partial-beat WSTRB on the last beat, then a BRESP wait.
`prdt_bytes_xfrd` (PRDBC) counts bytes moved, an I-bit entry pulses
`prdt_dps_pulse`, and RRESP/BRESP errors raise `prdt_error`.

`ahci_data_width_cvt` serializes 128-bit beats into 32-bit SATA dwords
(TX) and packs received dwords into beats (RX). On TX, a mux in
`ahci_port_engine` gives APP-sourced data (ATAPI command packets, from
SEND_DATA_BUF) priority over the converter.

### 5.4 Received-FIS writes (`ahci_dmem_dma`)

`ahci_dmem_dma` wraps `dmem_dma_engine` (dword-count trigger, WSTRB, no
burst splitter): it reads 128-bit rows from the APP DMEM external port at
`dmem_dma_base` and writes up to 31 dwords to DMA_ADDR_HI:LO.

## 6. APP policy processor (`app_core`)

One `app_core` per port, inside `ahci_port_engine`, replaces a hardwired
command FSM. Command dispatch, FIS construction, NCQ tag bookkeeping,
power management and error handling live in firmware.

### 6.1 Core

- **Pipeline:** multi-cycle, unpipelined: FETCH → FETCH_WAIT (sync IMEM)
  → DECODE → EXECUTE → [MEMORY → MEM_ACCESS | CSR_WAIT → CSR_READ] →
  WRITEBACK, plus wait states for FIS TX, WAIT_EVT, DMA, PRDT, DMEM-DMA
  and SEND_DATA_BUF.
- **ISA:** RV32I subset (`rv32i_base_pkg`): LUI, AUIPC, JAL(R), branches,
  byte/half/word loads and stores, OP-IMM, OP. FENCE = no-op, SYSTEM =
  halt, unknown opcodes = no-op; no Zicsr, M or interrupts. AHCI
  extensions use CUSTOM-0, funct3 selecting the operation (`app_isa_pkg`):

| funct3 | Mnemonic | Operation |
|---|---|---|
| 000 | CSRS | rd ← CSR[{funct7[0], rs1}] (6-bit CSR address, 64 CSRs) |
| 001 | CSRW | CSR ← rs2. Some CSRs have side effects: CI_CLEAR, SACT_CLEAR, TFD_OUT_*, PM_CONTROL, PM_DEV_RESP, IPM_OUT, FBS_ERROR, IS_IPMS, ICC_VALUE (clears PxCMD.ICC), DMEM_DMA_BASE |
| 010 | SEND_FIS | Build a Register H2D FIS from the FIS_* CSRs and send it. With funct7[0]=1 (SEND_DATA_BUF), send DMA_BUF0..N-1 as a Data FIS instead |
| 011 | WAIT_EVT | Stall until (event bitmap & rs1) ≠ 0, latch the match in LAST_EVT_MATCH, clear the matched sticky events |
| 100 | DMA_CMD | AXI read at DMA_ADDR_HI:LO, length rs1[7:0] in 16-byte beats; each beat overwrites DMA_BUF0..3. With funct7[0]=1 (DMEM_DMA), DMEM → host write of rs1[4:0] dwords |
| 101 | DMA_PRDT | Start `ahci_dma_prdt` with CTBA+0x80, count rs1, direction rs2[0], and wait for completion |
| 110 | POST_INT | Pulse the PxIS bits selected by rs1; only DHRS, PSS, DSS, SDBS, DPS and TFES are implemented |
| 111 | HALT | Return to idle; with `run` high, execution restarts at PC 0 |

- **Events (sticky):** D2H, PIO Setup, SDB, DMA Activate, CI change, ICC
  change, device PM request, PM ACK/NAK, PM wake, ALPE idle timeout (1023
  cycles with CI=0 and ALPE=1), unknown FIS. SEND_FIS clears the FIS
  events once the FIS is accepted.
- **Watchdog / link loss:** `G_WDT_TIMEOUT` (2^24-1) counts while the core
  is busy outside WAIT_EVT, reset by received FISes and DMA/PRDT/FIS-TX
  completions; expiry, or `sata_link_ready` dropping while busy, posts
  TFES and aborts to idle.

### 6.2 Memories

- **IMEM:** `IMEM_SIZE_WORDS` = 768, initialized at elaboration from
  `app_ucode_pkg.init_app_ucode`; no load path, so effectively ROM.
- **DMEM:** `DMEM_SIZE_WORDS` = 4096 x 32 (16 KB) in four stride-4 banks,
  each stored twice (copy A: 128-bit external read for DMEM-DMA; copy B:
  core loads/stores; both take every write) for simple dual-port BRAMs.
  Hardware writes received FISes into DMEM at word addresses equal to the
  AHCI received-FIS offsets / 4 (`app_dmem_pkg`), so firmware copies them
  to the host unchanged:

| Word | Region | Written by |
|---|---|---|
| 0x000 | DSFIS (7 dwords) | Reserved; nothing writes it |
| 0x008 | PSFIS (5 dwords) | Hardware on PIO Setup receive |
| 0x010 | RFIS (5 dwords) | Hardware on D2H receive (5th dword one cycle later) |
| 0x016 | SDBFIS (2 dwords) | Hardware on SDB receive |
| 0x018 | UFIS (up to 16 dwords) | Hardware raw-FIS capture |
| 0x028+ | Scratch | Firmware (PRDBC staging) |

- **CSRs:** 6-bit address space (64); 0x00-0x33 are defined
  (`app_isa_pkg`). Read-only CSRs mirror hardware each cycle (CI, SACT,
  link, events, CLB/FB, last D2H/SDB/PIO fields, PM/FBS/ICC state, PRDT
  bytes, UFIS count); plain storage CSRs hold the fetched header, H2D FIS
  fields, DMA address and DMA_BUF0..3 (written by DMA_CMD). CSRW to a
  side-effect CSR (CI_CLEAR, PM_CONTROL, ...) does not store the value.

### 6.3 Firmware (`app_ucode_pkg`)

The firmware is hand-assembled with `rv_*` / `app_*` encoder functions.
Labels are fixed word addresses (the `L_*` constants). Main paths:

- **Main loop (0-31):** if CI and SACT are both zero, WAIT_EVT (CI change,
  SDB, ICC, device PM, wake, idle timeout, unknown FIS) and dispatch;
  otherwise pick the lowest set CI bit (halt if CI is 0 but SACT is
  not).
- **PROCESS_SLOT (32-65):** DMA-fetch the header (CLB + slot*32) and CFIS
  (CTBA) into CSRs; branch on header R (SRST), C (clear BSY), A (ATAPI);
  commands 0x60/0x61 (FPDMA QUEUED) take the NCQ path, all others the
  non-NCQ path. FBS_OVERRIDE puts PxFBS.DEV into the FIS pm_port when FBS
  is enabled.
- **Non-NCQ (80-123):** send H2D, wait for D2H / PIO Setup / DMA Activate.
  DMA Activate: PRDT transfer (direction = header W bit), then wait D2H.
  PIO Setup: PIO_DATA_PHASE (write PSFIS, post PSS, PRDT transfer with
  direction = PIO D bit, repeat until D2H). D2H: update PxTFD; on success
  write PRDBC and RFIS, clear CI, post DHRS.
- **NCQ (128-175):** send H2D, wait DMA Activate, run PRDT, return to the
  main loop. HANDLE_SDB clears SACT and CI from the SDB protocol bitmap,
  updates TFD, writes PRDBC and SDBFIS, posts SDBS; an SDB with ERR runs
  HANDLE_NCQ_ERROR (READ LOG EXT page 10h, TFES, halt).
- **Errors:** HANDLE_ERROR clears the slot's CI bit, posts TFES and halts
  (software toggles ST). With FBS enabled, FBS_ERROR sets PxFBS.SDE/DWE,
  clears the slot, posts TFES and continues.
- **SRST / ATAPI:** the R=1 FIS is sent with control.SRST and completes
  immediately; the C=1 follow-up waits for D2H and forces TFD=0x50.
  ATAPI (512-550) sends PACKET (0xA0), waits PIO Setup, sends the 16-byte
  ACMD (CTBA+0x40) via SEND_DATA_BUF, then proceeds as non-NCQ.
- **Power management (260-394):** ICC=2/6 or the ALPE idle timeout (ASP
  selects Slumber) requests Partial/Slumber via PM_CONTROL unless
  PxSCTL.IPM forbids it, then waits for wake or CI change. Device PMREQs
  are accepted or rejected per PxSCTL.IPM. PM_PORT_CHECK (called from
  HANDLE_SDB) posts IPMS for a FIS with pm_port ≠ 0 while PxCMD.PMA=0. Unknown FIS (489-501): DMA the
  captured UFIS to FB+0x60.

## 7. SATA layers (`rtl/sata/`)

### 7.1 PHY interface (`sata_phy_if`)

- **OOB:** COMRESET → wait COMINIT → COMWAKE → wait COMWAKE → ALIGN
  exchange until more than `OOB_ALIGN_RX_MIN` (3) ALIGNs arrive; then
  `phy_ready`,
  `link_up`, `oob_complete`. `phy_reset` restarts COMRESET. Timing
  generics default to sim-scale `sata_pkg` values (COMRESET 8/8/6,
  COMWAKE 4/4/6 cycles, `G_OOB_TIMEOUT` 200) and must be scaled for real
  transceivers. COMINIT/COMWAKE inputs are 2-FF synchronized.
- **TX/RX:** one ALIGN after every `G_ALIGN_INSERT_INTERVAL` (255)
  link-layer dwords (idle SYNC fill is not counted); primitives flagged
  with `charisk` = "0001". RX `{data, charisk}` goes
  through a 16-entry gray-pointer `sata_async_fifo` (both sides on
  `clk`), and ALIGNs are filtered before the link layer.

### 7.2 Link layer (`sata_link_layer`)

The link layer is a SATA 3.0 chapter 9 style link with a combined RX/idle
state machine (`link_state_t`) and a TX sub-state machine:

- **Frames:** TX X_RDY/R_RDY → SOF → data → EOF → WTRM → R_OK/R_ERR; RX
  R_RDY → R_IP → R_OK/R_ERR by CRC result; remote HOLD answered with
  HOLDA in both directions.
- **CRC / scrambling / CONT:** CRC-32 (poly 0x04C11DB7, init 0x52325032),
  16-bit LFSR scrambler (init 0xFFFF). RX is delayed one dword to strip
  the CRC dword. A TX primitive repeated more than twice becomes CONT +
  scrambled filler; after an RX CONT the filler dwords are ignored.
- **Errors and aborts:** DMAT aborts the current frame; R_ERR raises
  `link_error`. X_RDY during an
  RX frame, an RX-frame timeout, a remote-HOLD timeout or a WTRM timeout
  (`G_FRAME_TIMEOUT`, `G_HOLD_TIMEOUT`, default 2^20) raise `link_error`
  and enter SYNC_ESCAPE.
- **Power management:** PMREQ_P/S on `pm_req_valid`, PMACK/PMNAK
  reported; device PMREQs surface as `dev_pm_req_*`, answered from
  `dev_pm_accept/reject`; `pm_active`/`pm_wake` feed APP and port FSM.

### 7.3 Transport layer (`sata_fis_txrx`)

TX: a Register H2D FIS from an `fis_reg_h2d_t` record, or a Data FIS
from the `data_tx` stream. RX: D2H, PIO Setup and SDB FISes are parsed
into records with valid pulses; DMA Activate pulses `rx_dma_act`; Data FIS
payload goes to `data_rx`; DMA Setup and BIST Activate are consumed;
unknown types are consumed and raise `fis_error`. Every non-Data FIS is
also copied to `raw_fis_*`, which feeds the APP's UFIS capture.

`sata_cmd_exec` is a standalone transport-level command FSM (H2D,
DMA/PIO data phases, D2H wait). It is compiled in `SATA_SRCS` and has a
testbench, `tb_sata_cmd_exec` (currently in `BROKEN_AHCI`), but
`ahci_top` does not instantiate it; the APP firmware does that job.

`sata_pkg` holds the primitive encodings, OOB constants, FIS type codes
and sizes, ATA status bits, FIS records, and the CRC, scrambler and
FIS-packing helpers.

## 8. Interrupts

`ahci_irq_agg` registers (PxIS & PxIE) ≠ 0 for each port, ORs the ports
together and gates the result with GHC.IE to produce `irq_pending`.
`irq_pending` drives request 0 of `msix_engine` (1 vector, AXI4-Lite
message writes on `msi_axi_*`) and the `irq_pending` input of
`pci_cfg_msix`. The MSI-X table and PBA ports of `msix_engine` are tied
off in `ahci_top` (a TODO notes they are to be routed from the BAR0
decode). There is a single vector for all ports and no per-port vectors.

## 9. Clocking and reset

A single `clk` drives all logic; `sata_async_fifo` is in place for a
future PHY recovered RX clock. `internal_rst` asserts asynchronously with
`rst`, deasserts through a 3-stage synchronizer, and is reasserted by a
GHC.HR pulse (resetting registers, ports, link, APP and `msix_engine`, but
not `pci_cfg_msix`). `app_core` also treats `enable` = 0 as a reset of its
execution state.

## 10. Key generics and constants

| Name | Where | Default | Meaning |
|---|---|---|---|
| `G_NUM_PORTS` | `ahci_top`, `ahci_irq_agg` | 4 | Active ports (1-4) |
| `G_TIMEOUT_VAL` | `ahci_port_fsm` | 50,000,000 | CR/FR stop timeout (cycles) |
| `IMEM_SIZE_WORDS` / `DMEM_SIZE_WORDS` | `app_core` | 768 / 4096 | APP memories |
| `G_WDT_TIMEOUT` | `app_core` | 2^24-1 | APP watchdog |
| `G_PREFETCH_ENTRIES` | `ahci_dma_prdt` | 8 | PRDT entries per prefetch burst |
| `G_OOB_*`, `G_ALIGN_INSERT_INTERVAL` | `sata_phy_if` | sim-scale, 255 | OOB timing, ALIGN cadence |
| `G_FRAME_TIMEOUT` / `G_HOLD_TIMEOUT` | `sata_link_layer` | 2^20 | Link timeouts |

Of these, only `G_NUM_PORTS` is set by `ahci_top` (plus the `G_PORT_NUM`
indices); the others take their defaults inside the HBA.

## 11. Simulation and FPGA test strategy

- **Unit and integration tests:** `tests/vunit/tb_*.vhd` (51) are
  auto-discovered by `tests/tests.mk`; `make check` runs all except those
  in `BROKEN_AHCI` / `QUIRKS_AHCI` (`tests/skip.mk`; 16 broken). They
  drive individual blocks or `ahci_top` with testbench-local AXI memory
  models and FIS-level stimulus. A testbench passes when GHDL exits 0;
  `GHDL_SIM` (`rtl-build/mk/ghdl.mk`) sets `--assert-level=error`, so a
  `severity error` assertion fails the run.
- **Simulation models (`sim/`, `AHCI_SIM`):** `mock_sata_phy` (OOB
  response after `G_OOB_RESPONSE_DELAY`, `G_ALIGN_COUNT` ALIGNs, 1-in-N
  error injection) and `mock_sata_device` (FIS-level IDENTIFY and
  READ/WRITE DMA EXT over a sector array). No current testbench
  instantiates either.
- **FPGA (`fpga/ecp5/`, ECP5-5G EVN, Docker flow in `ecp5.mk`):** there is
  no SATA PHY or drive. `sata_fpga_mock` is a synthesizable device: the
  `sata_fpga_oob_resp` OOB responder, a device-side `sata_link_layer`
  instance crossed over to the host `sata_phy_if` on the same clock, and
  a FIS responder FSM over `G_DISK_SECTORS` (default 8) sectors: IDENTIFY
  returns only a D2H (no data), READ DMA EXT sends Data FISes, WRITE DMA
  EXT receives them without sending DMA Activate. The harnesses build up in steps, each driven
  by an on-chip test FSM reporting through LEDs: `sata_oob_test` (PHY
  only), `sata_fis_test` (PHY + link + transport), `ahci_regs_test`,
  `ahci_core_test` (IDENTIFY, no PRDT), `ahci_dma_test` (IDENTIFY, READ
  DMA EXT with PRDT), `ahci_megatest` (read/write/read-back, SRST,
  PxSERR, MSI-X write). The AHCI harnesses use `ahci_top` with
  `G_NUM_PORTS => 1`; all but `ahci_regs_test` add `eth_bram_axi_slave`
  (common) as 4 KB of host memory. Build one with
  `make docker-ahci-test-ecp5 AHCI_TEST=<harness>`.
