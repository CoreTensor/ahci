<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Roadmap

Planned work recorded in the source. Remove an item when it lands.

- **MSI-X table and PBA MMIO.** Decode BAR0+0x800 (table) and BAR0+0xC00
  (PBA) and route them to `msix_engine`. Its table ports are currently
  tied off in `ahci_top` ("TODO: route from BAR0 decode").
- **Asynchronous PHY RX clock.** Clock the write side of the
  `sata_async_fifo` in `sata_phy_if` from the transceiver's recovered RX
  clock instead of `clk`.
- **PI follows the port count.** Derive the PI register from
  `G_NUM_PORTS` instead of the fixed `AHCI_PI_VALUE` = 0xF (the
  `ahci_regs_test` harness notes "hardcoded, fix later"); CAP.NP is
  likewise fixed at 4 ports in `AHCI_CAP_VALUE`.
