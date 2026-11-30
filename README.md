<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# AHCI SATA host controller

This VHDL-2008 host bus adapter connects a PC's AHCI driver to SATA drives.
It implements the AHCI 1.3.1 register and DMA programming model and
provides SATA transport and link RTL. Each port has a local policy
processor; the host-side DMA engine is shared across ports. The core is
intended as a SATA storage option for the CoreTensor open-source PC.

```mermaid
flowchart LR
    DRV["Host driver and memory"] <--> HBA["AHCI host interface"]
    HBA <--> PORT["Port engine and firmware"]
    PORT <--> SATA["SATA transport and link"]
    SATA <--> PHY["SATA transceiver"]
```

| Feature | Current RTL |
| --- | --- |
| Host boundary | PCI Type 0 configuration, AXI4-Lite MMIO, 128-bit AXI4 DMA and a separate MSI-X message port. Integration supplies PCIe transport and PHY logic. |
| Port engines | One to four RTL ports with a local RV32I-subset policy core per port. Capability and implemented-port registers are currently fixed for four. |
| Data movement | Reads AHCI command structures and uses the physical region descriptor table (PRDT) for scatter/gather payload DMA. FIS receive delivery uses a separate DMA client. |
| SATA boundary | Dword data/control, out-of-band handshake and link bring-up logic, with a transport framer and link CRC/scrambling. The platform supplies the serial transceiver. |

Known issues affect MMIO port selection, interrupt delivery, non-NCQ DMA
reads and NCQ. See [BUGS.md](BUGS.md) for current behavior and test exclusions.

## Build and verify

```sh
git clone https://github.com/CoreTensor/ahci.git
cd ahci
make setup
make check
make unit-test MODULE=ahci_regs
```

The GHDL gate runs the enabled controller, SATA and firmware tests.
[tests/skip.mk](tests/skip.mk) excludes known failing assertions. The
progressive ECP5 harnesses use a synthesizable device model. The
historical full harness estimate was about 57,000 LUT4 and 42,000 FF on
LFE5UM5G-85F. The harness exercises internal logic and modeled transport.

See [DESIGN.md](DESIGN.md) for integration and implementation details and [CONTRIBUTING.md](CONTRIBUTING.md) for the development workflow.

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
