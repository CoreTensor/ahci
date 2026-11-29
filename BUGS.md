<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Known bugs

Open bugs only. The commit that fixes a bug deletes its entry; git history
records the fix.

## ahci_core_test FPGA harness does not synthesize

- **Symptom:** GHDL synthesis of `fpga/ecp5/ahci_core_test.vhd` fails:
  `multiple assignments for "dma_s2m" offsets 0:0`. The other harnesses
  (`sata_oob_test`, `sata_fis_test`, `ahci_regs_test`, `ahci_dma_test`,
  `ahci_megatest`) synthesize.
- **Cause:** the harness assigns constants to `dma_s2m` fields while also
  connecting `dma_s2m` to an `ahci_top` port, giving the signal two drivers.
  Needs a harness redesign (decide which side owns the DMA slave response),
  not a one-line fix.
- **Origin:** g6.

## 16 testbenches pass while reporting assertion errors

- **Symptom:** `make check` reports 51/51 passing, but these testbenches
  print `(assertion error)` messages (count in parentheses): ahci_e2e (1),
  ahci_error_inject (1), ahci_fbs (1), ahci_irq (4), ahci_multiport (4),
  ahci_ncq_integration (9), ahci_ncq_pm (1), ahci_pio_data (3),
  ahci_pio_write (2), ahci_pm (1), ahci_port_engine (3), ahci_port_regs (4),
  port_stop_drain (3), sata_cmd_exec (1), sata_link (2), sata_pm_wake (1).
  Examples: "T2: NCQ H2D not sent", "Port 0 CLB readback mismatch", "IRQ not
  pending when single bit enabled", "TFD.BSY should be cleared by CLO",
  "CAP.PSC should be 1".
- **Cause:** the testbenches assert with `severity error`; GHDL only stops
  (and the run only fails) on `severity failure`. See rtl-build's BUGS.md
  for the cross-repository pass criterion. Each failing assertion is either
  an RTL bug (several match the entries below) or a wrong test.
- **Origin:** g6.

## BAR0 port registers decode to the wrong port

- **Cause:** `rtl/ahci_regs_hba.vhd` computes
  `port_num <= addr_latch(9 downto 7)` instead of `(addr - 0x100) / 0x80`:
  port 0 (0x100) selects instance 2, port 1 (0x180) instance 3, and 0x200
  and up overflow `natural range 0 to 3`. With `G_NUM_PORTS=1` (all FPGA
  harnesses) software's port 0 reaches no instance.

## CAP reports PMD=1, PSC=0

- **Cause:** CAP bits 15:13 are written "110" (PMD=1, PSC=0) while the
  comment intends PMD=0, PSC=1; `tb_ahci_fbs` asserts "CAP.PSC should be 1".

## Suspected (found by code reading, not yet confirmed)

- **Port register reads return the previous read's value:** in AXI_READ,
  `port_rd_en` is strobed in the cycle `port_rd_data` is sampled, but the
  port's read register updates a cycle later (matches the multiport/e2e
  readback assertions).
- **No host interrupt possible:** BAR0+0x800/0xC00 are not decoded
  separately, so MSI-X table writes land on port registers; `msix_engine`'s
  table ports are tied off and vectors reset masked; there is no INTx.
- **PxSIG never updates:** `app_core`'s `sig_r` is assigned only at reset
  (`ahci_megatest` test 10 expects 0x00000101).
- **DMA_CMD length units:** firmware passes dword counts but `dma_arbiter`
  treats `len` as 16-byte beats, and `app_core` keeps only the last beat in
  DMA_BUF0..3; unit testbenches use one-beat responders, hiding it.
- **Per-port DMA selectors re-arbitrate mid-transfer** when another port
  requests, so concurrent ports can receive each other's data beats.
- **NCQ path:** DMA Setup FISes are consumed without an event while the
  firmware waits for DMA Activate; CI stays set until SDB so the same slot
  is re-picked; DSS is never posted and the DSFIS area never written; the
  error path issues READ LOG EXT itself (nonstandard, no data consumer);
  NCQ completion writes PRDBC to a stale slot.
- **Unknown-FIS event on every D2H/PIO Setup/SDB FIS:** `raw_fis_last`
  precedes the parsed-FIS valid pulse by a cycle, so firmware DMAs the UFIS
  area for every FIS; and POST_INT ignores UFS, so PxIS.UFS is never set.
- **Partial reported as Slumber:** CSRW to PM_CONTROL does not store the
  value, so PM_ENTERED always sets IPM=Slumber.
- **No receiver flow control:** `sata_link_layer` ignores `rx_fis_ready` and
  never sends HOLD as receiver; `fis_txrx` drops Data FIS dwords when
  `data_rx_ready` is 0.
- **PRDT/SATA framing:** the PRDT engine ends chunks on the SATA `last`
  flag rather than beat count; each DMA_PRDT restarts at PRDT entry 0
  (breaks multi-DRQ PIO and writes over 8 KB); unaligned DBA is not shifted.
- **Smaller:** PIO Setup error status takes TFD.ERR from the last D2H;
  HANDLE_ERROR clears CI on TFES; STOPPING waits for FIS receive idle even
  with FRE=1 (50M-cycle timeout); the APP watchdog is not fed by Data FIS
  progress; neither `sim/` mock is instantiated by any testbench;
  `sata_cmd_exec` is unused by `ahci_top`.
