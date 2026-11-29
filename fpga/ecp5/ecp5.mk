# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# ahci FPGA targets for the Lattice ECP5-5G Evaluation Board.
# Extracted from g6 boards/ecp5/Makefile.inc.  Shared board files
# (constraints, common PLL wrappers, scripts) come from
# $(ECP5_BOARD) = rtl-build/boards/ecp5; this core's tops,
# firmware and PLLs live in $(ECP5) = fpga/ecp5.

ECP5 := fpga/ecp5
include $(RTL_BUILD_DIR)/mk/ecp5.mk

# ---------------------------------------------------------------------------
# AHCI/SATA FPGA test harnesses (progressive validation)
# Usage:
#   make docker-ahci-test-ecp5 AHCI_TEST=sata_oob_test     — Phase 1: OOB + Link Up
#   make docker-ahci-test-ecp5 AHCI_TEST=sata_fis_test     — Phase 2: FIS Round-Trip
#   make docker-ahci-test-ecp5 AHCI_TEST=ahci_regs_test    — Phase 3: Register Smoke
#   make docker-ahci-test-ecp5 AHCI_TEST=ahci_core_test    — Phase 4: AHCI + SATA Link
#   make docker-ahci-test-ecp5 AHCI_TEST=ahci_dma_test     — Phase 5: DMA Round-Trip
#   make docker-ahci-test-ecp5 AHCI_TEST=ahci_megatest     — Phase 6: Full Integration
#   make program-ahci-test                                  — Program FPGA
# ---------------------------------------------------------------------------
AHCI_TEST ?= sata_oob_test

# Phase 1: SATA PHY only (OOB + link up)
AHCI_TEST_SRCS_sata_oob_test := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd $(SATA_PKGS) rtl/sata/sata_async_fifo.vhd \
    rtl/sata/sata_phy_if.vhd \
    fpga/ecp5/sata_fpga_oob_resp.vhd

# Phase 2: Full SATA stack (PHY + link + FIS)
AHCI_TEST_SRCS_sata_fis_test := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd $(SATA_PKGS) $(SATA_SRCS) \
    fpga/ecp5/sata_fpga_oob_resp.vhd fpga/ecp5/sata_fpga_mock.vhd

# Phase 3+: Full AHCI stack
AHCI_FULL_SRCS := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd $(COMMON_DIR)/rtl/axi4_pkg.vhd $(COMMON_DIR)/rtl/axi4lite_pkg.vhd \
    $(COMMON_DIR)/rtl/axi_dma_pkg.vhd $(COMMON_DIR)/rtl/rv32i_base_pkg.vhd \
    $(COMMON_DIR)/rtl/axi_burst_splitter.vhd $(COMMON_DIR)/rtl/dmem_dma_engine.vhd \
    $(COMMON_DIR)/rtl/dma_arbiter.vhd $(COMMON_DIR)/rtl/msix_engine.vhd \
    $(COMMON_DIR)/rtl/axil_to_regbus.vhd \
    $(PCI_PKGS) $(PCI_RTL) $(AHCI_PCI_PKGS) \
    $(SATA_PKGS) $(SATA_SRCS) \
    $(AHCI_PKGS) $(AHCI_SRCS) \
    fpga/ecp5/sata_fpga_oob_resp.vhd fpga/ecp5/sata_fpga_mock.vhd \
    $(COMMON_DIR)/rtl/eth_bram_axi_slave.vhd

AHCI_TEST_SRCS_ahci_regs_test := $(AHCI_FULL_SRCS)
AHCI_TEST_SRCS_ahci_core_test := $(AHCI_FULL_SRCS)
AHCI_TEST_SRCS_ahci_dma_test  := $(AHCI_FULL_SRCS)
AHCI_TEST_SRCS_ahci_megatest  := $(AHCI_FULL_SRCS)

AHCI_TEST_SRCS = $(AHCI_TEST_SRCS_$(AHCI_TEST)) $(ECP5)/$(AHCI_TEST).vhd
AHCI_TEST_ABS  = $(abspath $(AHCI_TEST_SRCS))

ahci-test-ecp5: $(ECP5)/ahci_test.bit

$(ECP5)/ahci_test.json: $(AHCI_TEST_SRCS) $(ECP5_BOARD)/pll_usb_test.v
	cd $(ECP5) && $(ECP5_GHDL_PFX) yosys -m ghdl -p \
	  "ghdl --std=08 $(AHCI_TEST_ABS) -e $(AHCI_TEST); \
	   rename $(AHCI_TEST) spirit_ecp5_core; \
	   read_verilog $(ECP5_BOARD)/pll_usb_test.v; \
	   hierarchy -top spirit_ecp5_top; \
	   synth_ecp5 -top spirit_ecp5_top -run begin:coarse; \
	   proc; flatten; tribuf -logic; deminout; \
	   opt_expr; opt_clean; check; opt; \
	   fsm; opt; wreduce; peepopt; opt_clean; \
	   techmap -map +/cmp2lut.v -D LUT_WIDTH=4; \
	   opt_expr; opt_clean; \
	   alumacc; opt; memory -nomap; opt_clean; \
	   synth_ecp5 -top spirit_ecp5_top -run map_ram:check; \
	   hierarchy -check; stat; check -noinit; blackbox =A:whitebox; \
	   delete t:\$$assert; \
	   write_json ahci_test.json"

$(ECP5)/ahci_test.config: $(ECP5)/ahci_test.json $(ECP5_BOARD)/spirit_ecp5.lpf
	python3 $(ECP5_BOARD)/fix_bram_initval.py $<
	nextpnr-ecp5 $(ECP5_DEV) --package $(ECP5_PKG) \
	  --json $< --lpf $(ECP5_BOARD)/spirit_ecp5.lpf --textcfg $@

$(ECP5)/ahci_test.bit: $(ECP5)/ahci_test.config
	ecppack $< $@

program-ahci-test: $(ECP5)/ahci_test.bit
	openFPGALoader -b $(ECP5_BRD) $<

docker-ahci-test-ecp5:
	$(ECP5_DOCKER_RUN) make ahci-test-ecp5 $(ECP5_DOCKER_VARS) AHCI_TEST=$(AHCI_TEST)

# Convenience: synth + program
ahci-test:
	$(MAKE) docker-ahci-test-ecp5 AHCI_TEST=$(AHCI_TEST)
	$(MAKE) program-ahci-test
