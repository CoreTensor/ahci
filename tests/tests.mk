# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# AHCI test discovery
# Auto-discover AHCI tests from tests/vunit/

AHCI_TESTS_ALL := $(patsubst tests/vunit/tb_%.vhd,%,$(wildcard tests/vunit/tb_*.vhd))
AHCI_TESTS_ENABLED := $(filter-out $(BROKEN_AHCI) $(QUIRKS_AHCI),$(AHCI_TESTS_ALL))
