# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# AHCI + SATA build and test rules

CT_GROUP := ahci

-include $(COMMON)/sources.mk
include sources.mk
include tests/skip.mk
include tests/tests.mk

AHCI_VHDL_ALL := $(COMMON_PKGS) $(PCI_PKGS) $(PCI_RTL) $(AHCI_PCI_PKGS) \
                 $(SATA_PKGS) $(AHCI_PKGS) \
                 $(SATA_SRCS) $(AHCI_SRCS) $(AHCI_SIM)

$(eval $(call GROUP_RULES,ahci,AHCI,tests))

include fpga/ecp5/ecp5.mk

check: check-ahci
lint: lint-ahci
analyze: analyze-ahci
unit-tests: unit-tests-ahci

clean: clean-work clean-ecp5-board
	rm -f $(ECP5)/ahci_test.json $(ECP5)/ahci_test.config $(ECP5)/ahci_test.bit
	rm -f $(ECP5)/*.cf $(ECP5)/*.o

help::
	@echo "ahci targets:"
	@echo "  check                         Lint (--warn-error) + unit tests"
	@echo "  lint                          Lint only"
	@echo "  unit-tests                    Unit tests only"
	@echo "  docker-ahci-test-ecp5 AHCI_TEST=<harness>   Synthesize an FPGA test harness (Docker)"
	@echo "  program-ahci-test             Program the FPGA"
	@echo "  ahci-test AHCI_TEST=<harness> Synthesize + program"
	@echo ""

.PHONY: check lint analyze unit-tests clean
