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
