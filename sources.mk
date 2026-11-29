# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# AHCI + SATA RTL sources

ifndef AHCI_SOURCES_MK
AHCI_SOURCES_MK := 1
# Self-locating: paths below are relative to this file's directory,
# so an integration repo can include it from a submodule.
AHCI_DIR := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))

SATA_PKGS := $(AHCI_DIR)/rtl/sata/sata_pkg.vhd

SATA_SRCS := $(AHCI_DIR)/rtl/sata/sata_async_fifo.vhd \
             $(AHCI_DIR)/rtl/sata/sata_phy_if.vhd \
             $(AHCI_DIR)/rtl/sata/sata_link_layer.vhd \
             $(AHCI_DIR)/rtl/sata/sata_fis_txrx.vhd \
             $(AHCI_DIR)/rtl/sata/sata_cmd_exec.vhd

# AHCI PCIe IDs/BARs (used by testbenches and integrations)
AHCI_PCI_PKGS := $(AHCI_DIR)/rtl/pci_ahci_pkg.vhd

AHCI_PKGS := $(AHCI_DIR)/rtl/ahci_pkg.vhd \
             $(AHCI_DIR)/rtl/ahci_regs_pkg.vhd \
             $(AHCI_DIR)/rtl/app_dmem_pkg.vhd \
             $(AHCI_DIR)/rtl/app_isa_pkg.vhd \
             $(AHCI_DIR)/rtl/app_ucode_pkg.vhd

AHCI_SRCS := $(AHCI_DIR)/rtl/ahci_dmem_dma.vhd \
             $(AHCI_DIR)/rtl/ahci_regs_hba.vhd \
             $(AHCI_DIR)/rtl/ahci_regs_port.vhd \
             $(AHCI_DIR)/rtl/ahci_port_fsm.vhd \
             $(AHCI_DIR)/rtl/ahci_dma_prdt.vhd \
             $(AHCI_DIR)/rtl/ahci_data_width_cvt.vhd \
             $(AHCI_DIR)/rtl/ahci_irq_agg.vhd \
             $(AHCI_DIR)/rtl/app_core.vhd \
             $(AHCI_DIR)/rtl/ahci_port_engine.vhd \
             $(AHCI_DIR)/rtl/ahci_top.vhd

AHCI_SIM := $(AHCI_DIR)/sim/mock_sata_phy.vhd \
            $(AHCI_DIR)/sim/mock_sata_device.vhd
endif
