<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# ahci

AHCI 1.3.1 SATA host bus adapter in VHDL-2008, with its SATA 3.0 transport,
link and PHY-interface layers. A 4-port HBA: the standard AHCI register set
and in-memory command structures (command list, PRDT, received-FIS area)
for unmodified OS drivers, an embedded RV32I policy processor (APP) for
command processing, scatter-gather DMA, and MSI interrupts, presented as a
PCIe function.

## Blocks

### AHCI HBA (`rtl/`)

| File | Entity / package | Purpose |
|---|---|---|
| `ahci_top.vhd` | `ahci_top` | HBA top level: registers, per-port engines, APP, DMA arbiter, MSI-X |
| `ahci_pkg.vhd` | `ahci_pkg` | AHCI 1.3.1 data structures: command header, PRDT, FIS area |
| `ahci_regs_pkg.vhd` | `ahci_regs_pkg` | Register offsets, bitfields, masks |
| `ahci_regs_hba.vhd` | `ahci_regs_hba` | Global HBA registers (CAP, GHC, IS, PI, VS, CAP2) |
| `ahci_regs_port.vhd` | `ahci_regs_port` | Per-port registers (PxCLB, PxFB, PxIS, PxIE, PxCMD, PxTFD, PxSIG, ...) |
| `ahci_port_engine.vhd` | `ahci_port_engine` | Per-port command execution coordinator |
| `ahci_port_fsm.vhd` | `ahci_port_fsm` | Port state machine enforcing AHCI command/FIS ordering |
| `ahci_dma_prdt.vhd` | `ahci_dma_prdt` | PRDT scatter-gather DMA engine |
| `ahci_data_width_cvt.vhd` | `ahci_data_width_cvt` | Bidirectional data-width converter between port engine and DMA |
| `ahci_dmem_dma.vhd` | `ahci_dmem_dma` | Wrapper around common's `dmem_dma_engine` for received-FIS writes |
| `ahci_irq_agg.vhd` | `ahci_irq_agg` | IS/PxIS aggregation to a single MSI |
| `app_core.vhd` | `app_core` | APP (AHCI policy processor): RV32I subset + AHCI extensions |
| `app_isa_pkg.vhd`, `app_dmem_pkg.vhd`, `app_ucode_pkg.vhd` | packages | APP ISA, data-memory layout, microcode ROM |
| `pci_ahci_pkg.vhd` | `pci_ahci_pkg` | PCIe IDs, class code, BARs for the AHCI function |

### SATA layers (`rtl/sata/`)

| File | Entity / package | Purpose |
|---|---|---|
| `sata_pkg.vhd` | `sata_pkg` | SATA 3.0 constants, FIS types, helpers |
| `sata_phy_if.vhd` | `sata_phy_if` | PHY wrapper with a dword-level interface to the link layer |
| `sata_link_layer.vhd` | `sata_link_layer` | Primitives, flow control, CRC, scrambling |
| `sata_fis_txrx.vhd` | `sata_fis_txrx` | FIS encoder/decoder (transport layer) |
| `sata_cmd_exec.vhd` | `sata_cmd_exec` | Transport-layer command execution FSM |
| `sata_async_fifo.vhd` | `sata_async_fifo` | Async FIFO for PHY RX clock-domain crossing |

### Simulation and FPGA

| File | Purpose |
|---|---|
| `sim/mock_sata_phy.vhd`, `sim/mock_sata_device.vhd` | Simulation SATA PHY and device models (compiled with the tests) |
| `fpga/ecp5/sata_fpga_oob_resp.vhd`, `sata_fpga_mock.vhd` | Synthesizable OOB responder and SATA device mock for FPGA tests without a drive |
| `fpga/ecp5/sata_*_test.vhd`, `ahci_*_test.vhd`, `ahci_megatest.vhd` | Progressive ECP5 harnesses: OOB/link-up, FIS round trip, registers, AHCI+link, DMA, full integration |

`sources.mk` exports `SATA_PKGS`, `SATA_SRCS`, `AHCI_PCI_PKGS`, `AHCI_PKGS`,
`AHCI_SRCS` and `AHCI_SIM` (compile order, prefixed with `$(AHCI_DIR)`).
Dependencies: `common` (AXI, DMA arbiter, DMEM DMA engine, MSI-X engine,
`pci_cfg_msix`, `rv32i_base_pkg`).

## Quick start

```sh
git clone https://github.com/CoreTensor/ahci.git
cd ahci
make setup        # pinned rtl-build and common submodules
make check        # lint (--warn-error) + 51 unit testbenches
make unit-test MODULE=ahci_e2e
```

Live dependency checkouts: `make check RTL_BUILD=../rtl-build COMMON=../common`.

FPGA (ECP5-5G EVN, Docker): `make docker-ahci-test-ecp5 AHCI_TEST=ahci_megatest`,
then `make program-ahci-test`.

## Tests

51 self-checking testbenches in `tests/vunit/`: every AHCI and SATA
block, APP processor, multi-port, interrupt and end-to-end scenarios, and
PCIe configuration. Skip lists: `tests/skip.mk`.

## Validation status

- Simulation (GHDL): 51/51 pass.
- FPGA: progressive harnesses for the ECP5-5G EVN using a synthesizable
  SATA device mock (no physical drive or SATA PHY). `sata_oob_test`,
  `sata_fis_test`, `ahci_regs_test`, `ahci_dma_test` and `ahci_megatest`
  pass GHDL synthesis; `ahci_megatest` uses about 57k LUT4 and 42k FF (68% /
  49% of the LFE5UM5G-85F).
- **Known issue (inherited from g6):** `ahci_core_test` does not synthesize
  ("multiple assignments for dma_s2m"): the harness drives `dma_s2m` fields
  with constants while also connecting the signal to an `ahci_top` output.
  Needs a harness redesign, not a one-line fix.
- Not silicon-validated.

## License

Copyright 2026 CoreTensor Inc.

This source describes Open Hardware and is licensed under the CERN-OHL-S v2
(CERN Open Hardware Licence Version 2 - Strongly Reciprocal). You may
redistribute and modify this source and make products using it under the
terms of the CERN-OHL-S v2 (https://cern.ch/cern-ohl). This source is
distributed WITHOUT ANY EXPRESS OR IMPLIED WARRANTY, INCLUDING OF
MERCHANTABILITY, SATISFACTORY QUALITY AND FITNESS FOR A PARTICULAR PURPOSE.
Please see the CERN-OHL-S v2 for applicable conditions.

Source location: https://github.com/CoreTensor/ahci

CoreTensor Inc. also offers alternative commercial licensing for
proprietary integration.

See [LICENSE](LICENSE).
