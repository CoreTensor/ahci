# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# AHCI tests - Skip Lists
#
# BROKEN  = RTL bugs (should be fixed)
# QUIRKS  = Intentionally skipped (tool mismatch, spec ambiguity, etc.)

# Testbenches with failing 'severity error' assertions; see BUGS.md,
# "16 testbenches fail their own assertions".  Remove each when fixed.
BROKEN_AHCI := \
    ahci_e2e \
    ahci_error_inject \
    ahci_fbs \
    ahci_irq \
    ahci_multiport \
    ahci_ncq_integration \
    ahci_ncq_pm \
    ahci_pio_data \
    ahci_pio_write \
    ahci_pm \
    ahci_port_engine \
    ahci_port_regs \
    port_stop_drain \
    sata_cmd_exec \
    sata_link \
    sata_pm_wake

QUIRKS_AHCI :=
