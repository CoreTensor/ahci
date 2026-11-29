<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Known bugs

Open bugs only. The commit that fixes a bug deletes its entry; git history
records the fix.

## ahci_core_test FPGA harness does not synthesize

- **Symptom:** GHDL synthesis of `fpga/ecp5/ahci_core_test.vhd` fails:
  `multiple assignments for "dma_s2m" offsets 0:0`.
- **Cause:** the harness assigns constants to every `dma_s2m` field
  (lines 156-164) while the `eth_bram_axi_slave` instance also drives
  `dma_s2m` through `axi_out` (line 250), giving the signal two drivers.
- **Origin:** g6.

## 16 testbenches fail their own assertions

- **Symptom:** these testbenches fail `severity error` assertions (count in
  parentheses); they are listed in `BROKEN_AHCI` (`tests/skip.mk`) and do
  not run in `make check` until fixed: ahci_e2e (1),
  ahci_error_inject (1), ahci_fbs (1), ahci_irq (4), ahci_multiport (4),
  ahci_ncq_integration (9), ahci_ncq_pm (1), ahci_pio_data (3),
  ahci_pio_write (2), ahci_pm (1), ahci_port_engine (3), ahci_port_regs (4),
  port_stop_drain (3), sata_cmd_exec (1), sata_link (2), sata_pm_wake (1).
  Examples: "T2: NCQ H2D not sent", "T1: Port 0 CLB readback mismatch",
  "IRQ not pending when single bit enabled", "TFD.BSY should be cleared by
  CLO", "CAP.PSC (Partial State Capable) should be 1".
- **Cause:** each failing assertion is either an RTL bug (several match the
  entries below) or a wrong test. They went unnoticed because GHDL used to
  fail a run only on `severity failure`; rtl-build now also fails on
  `severity error` (`--assert-level=error` in `rtl-build/mk/ghdl.mk`).
- **Origin:** g6.

## BAR0 port registers decode to the wrong port

- **Cause:** `rtl/ahci_regs_hba.vhd` line 123 computes
  `port_num <= addr_latch(9 downto 7)` instead of `(addr - 0x100) / 0x80`:
  port 0 (0x100) selects instance 2, port 1 (0x180) instance 3, and 0x200
  and up overflow `natural range 0 to 3`. With `G_NUM_PORTS=1` (all FPGA
  harnesses) software's port 0 reaches no instance.

## Port register reads return the previous read's value

- **Cause:** in AXI_READ, `rtl/ahci_regs_hba.vhd` lines 204-205 register
  `port_rd_en` and sample `port_rd_data` on the same edge, but
  `rtl/ahci_regs_port.vhd` (line 313) only updates `rd_data_r` on the edge
  after it sees `reg_rd_en`, so the AXI read returns that instance's
  previous read result.

## CAP reports PMD=1, PSC=0

- **Cause:** `AHCI_CAP_VALUE` in `rtl/ahci_regs_pkg.vhd` writes CAP bits
  15:13 as "110" (PMD=1, SSC=1, PSC=0) while the comment intends PMD=0,
  PSC=1; `tb_ahci_fbs` asserts "CAP.PSC (Partial State Capable) should be
  1".

## No host interrupt possible

- **Cause:** `msix_engine` vectors reset masked (`common/rtl/msix_engine.vhd`
  line 156) and its table write port is tied off in `rtl/ahci_top.vhd`
  (`msix_tbl_wr_en`, line 433), so the vector can never be unmasked;
  BAR0+0x800/0xC00 decode as port register accesses
  (`rtl/ahci_regs_hba.vhd`); there is no INTx output.

## PxSIG never updates

- **Cause:** `sig_r` in `rtl/app_core.vhd` is assigned only at reset
  (lines 342, 654), so PxSIG stays 0xFFFFFFFF (`ahci_megatest` test 10
  expects 0x00000101).

## PxSSTS.IPM ignores link state

- **Cause:** `rtl/ahci_regs_port.vhd` line 198 loads PxSSTS.IPM from
  `ipm_status_in` (raw APP `ipm_out`, reset to IPM_ACTIVE) and never uses
  `ssts_ipm_in`, the link-state fallback computed in `rtl/ahci_top.vhd`
  line 998; IPM reads Active with no device.

## CLO does not clear TFD.BSY/DRQ

- **Cause:** `rtl/ahci_port_fsm.vhd` line 314 handles PxCMD.CLO only in
  PORT_RUNNING (ST=1), and `rtl/ahci_regs_port.vhd` line 193 reloads
  PxTFD.STS from the APP every cycle, so the clear at line 213 lasts one
  cycle ("TFD.BSY should be cleared by CLO").

## Port stop with FRE=1 always waits the full timeout

- **Cause:** in PORT_STOPPING (`rtl/ahci_port_fsm.vhd` lines 339-347) the
  exit needs `fis_rx_running = '0'`, but `fis_rx_en_r` is only cleared
  when FRE=0, so clearing ST with FRE=1 stays in STOPPING (ignoring ST)
  for `G_TIMEOUT_VAL` (50M) cycles and then forces FR=0.

## DMA_CMD length passed in dwords, used as beats

- **Cause:** firmware passes dword counts (`rtl/app_ucode_pkg.vhd`
  rom(39) = 8 for the header, rom(53) = 5 for the CFIS), but
  `dma_arbiter` uses `len` as 16-byte beats (`arlen = len - 1`), and
  `rtl/app_core.vhd` S_WAIT_DMA (line 1493) overwrites DMA_BUF0..3 on
  every beat, so the CSRs hold the last of 8 (or 5) beats, not the
  header/CFIS.

## Per-port DMA selectors re-arbitrate mid-transfer

- **Cause:** the round-robin process in `rtl/ahci_top.vhd` (line 1075)
  moves `cmd_port_sel` / `fis_port_sel` / `prdt_port_sel` to the next
  requesting port every cycle regardless of an outstanding transfer, so
  with two or more active ports grants and data beats can be routed to
  the wrong port.

## Unknown-FIS event on every D2H/PIO Setup/SDB FIS

- **Cause:** `rtl/sata/sata_fis_txrx.vhd` raises `raw_fis_last` one cycle
  before the parsed-FIS valid pulse (PARSE states), and
  `rtl/app_core.vhd` line 813 sets `evt_ufis_valid` when no valid pulse
  coincides with `raw_fis_last_in`, so the firmware DMAs the UFIS area for
  every such FIS. POST_INT (line 1314) has no UFS bit, so PxIS.UFS is
  never set (`rtl/app_ucode_pkg.vhd` rom(499)).

## Partial reported as Slumber

- **Cause:** CSRW to PM_CONTROL (`rtl/app_core.vhd` line 1173) does not
  store the value, so PM_ENTERED (`rtl/app_ucode_pkg.vhd` rom(380)) reads
  0 and always sets IPM=Slumber.

## Data FIS receive never ends

- **Cause:** `rtl/sata/sata_link_layer.vhd` pulses `rx_fis_last` (line 504)
  in the CRC-check cycle without `rx_fis_valid`, but
  `rtl/sata/sata_fis_txrx.vhd` RX_ST_DATA (line 485) only honours
  `link_rx_last` together with `link_rx_valid`; unlike the D2H/PIO/SDB
  states it has no dword-count fallback, so it stays in RX_ST_DATA.

## No receiver flow control

- **Cause:** `rtl/sata/sata_link_layer.vhd` never reads its `rx_fis_ready`
  input and never sends HOLD as receiver; `rtl/sata/sata_fis_txrx.vhd`
  RX_ST_DATA (line 485) drops Data FIS dwords that arrive while
  `data_rx_ready` is 0.

## Non-NCQ DMA reads never start the PRDT engine

- **Cause:** the non-NCQ path (`rtl/app_ucode_pkg.vhd` rom(81)-(89))
  starts DMA_PRDT only on DMA Activate or PIO Setup; devices send DMA
  Activate only for host-to-device DMA, so a READ DMA's Data FISes arrive
  with no event and the D2H completes the command without moving data.

## PRDT engine framing

- **Cause:** in `rtl/ahci_dma_prdt.vhd`, device-to-memory chunks end on the
  SATA `last` flag (line 408) rather than the chunk's beat count; every
  start resets to PRDT entry 0 and PRDBC 0 (PRDT_IDLE, line 240), which
  breaks multi-DRQ PIO (firmware reissues DMA_PRDT per PIO Setup); a
  memory-to-device entry is sent as one Data FIS without waiting for
  further DMA Activates (writes over 8 KB); a DBA that is not 16-byte
  aligned is passed to AXI unshifted (line 315).

## NCQ path broken

- **Cause:** in `rtl/app_ucode_pkg.vhd`, HANDLE_NCQ waits only for DMA
  Activate (rom(129)), but `rtl/sata/sata_fis_txrx.vhd` consumes DMA Setup
  FISes without an event (RX_ST_DMA_SETUP), so NCQ reads stall; CI stays
  set until SDB (cleared only at rom(163)), so the main loop (rom(137))
  re-picks the same slot; DSS is never posted and the DSFIS area never
  written; the error path issues READ LOG EXT itself (rom(223)) and only
  waits for a D2H; SDB completion writes PRDBC to slot `s0`, the last
  slot processed, not the completed tags.

## PIO Setup error takes TFD.ERR from the last D2H

- **Cause:** HANDLE_PIO in `rtl/app_ucode_pkg.vhd` (rom(110)) writes
  TFD_OUT_ERR from D2H_ERROR instead of the PIO Setup FIS error field.

## SDBFIS copied to the host from the wrong DMEM words

- **Cause:** `DMEM_SDBFIS_BASE` = 0x16 (`rtl/app_dmem_pkg.vhd`) is not a
  multiple of 4, but `rtl/app_core.vhd` line 496 drops `dmem_ext_rd_addr`
  bits 1:0 and `dmem_dma_engine` starts at lane 0, so WRITE_SDBFIS copies
  DMEM words 0x14-0x15 to FB+0x58.

## Suspected (found by code reading, not yet confirmed)

- **HANDLE_ERROR clears CI on TFES** (`rtl/app_ucode_pkg.vhd` rom(203)),
  so software cannot identify the failed slot from PxCI.
- **APP watchdog not fed by Data FIS progress:** only FIS, DMA-last,
  PRDT-done and FIS-TX events reset it (`rtl/app_core.vhd`), so a long
  PRDT transfer may trip TFES.
- **Unaligned host addresses for DMEM-DMA:** PRDBC (CLB+slot*32+4) and
  SDBFIS (FB+0x58) targets are not 16-byte aligned, while the data and
  WSTRB start at byte lane 0; the result depends on how the AXI slave
  handles unaligned starts.
