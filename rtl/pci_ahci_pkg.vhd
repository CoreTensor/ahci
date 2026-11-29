-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- pci_ahci_pkg.vhd
-- Standard: VHDL-2008
-- PCIe configuration constants for AHCI SATA controller
-- Reference: PCI Local Bus Specification, AHCI 1.3.1

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package pci_ahci_pkg is

    ---------------------------------------------------------------------------
    -- Vendor/Device IDs
    -- Using placeholder IDs (real implementation would use assigned IDs)
    ---------------------------------------------------------------------------
    constant AHCI_VENDOR_ID      : std_logic_vector(15 downto 0) := x"1234";
    constant AHCI_DEVICE_ID      : std_logic_vector(15 downto 0) := x"0106";  -- AHCI SATA

    -- Subsystem IDs
    constant AHCI_SUBSYS_VENDOR  : std_logic_vector(15 downto 0) := x"1234";
    constant AHCI_SUBSYS_ID      : std_logic_vector(15 downto 0) := x"0002";

    ---------------------------------------------------------------------------
    -- PCI Class Code for AHCI
    -- Class 0x01 = Mass Storage Controller
    -- Subclass 0x06 = SATA
    -- Prog IF 0x01 = AHCI 1.0
    ---------------------------------------------------------------------------
    constant AHCI_CLASS_CODE     : std_logic_vector(23 downto 0) := x"010601";
    constant AHCI_REV_ID         : std_logic_vector(7 downto 0)  := x"01";

    -- Header type (Type 0 endpoint)
    constant AHCI_HEADER_TYPE    : std_logic_vector(7 downto 0)  := x"00";

    ---------------------------------------------------------------------------
    -- BAR0 Configuration
    -- AHCI requires memory-mapped BAR for HBA registers
    -- Size: 4KB (0x100 global + 0x80*4 ports = 0x300, rounded to 4KB)
    ---------------------------------------------------------------------------
    constant AHCI_BAR0_SIZE_BYTES : natural := 16#1000#;  -- 4KB
    constant AHCI_BAR0_SIZE_LOG2  : natural := 12;        -- log2(4KB) = 12

    -- BAR0 mask: inverted size - 1, aligned to 4KB minimum
    -- For 4KB: mask = 0xFFFFF000
    constant AHCI_BAR0_MASK      : std_logic_vector(31 downto 0) := x"FFFFF000";

    -- BAR0 attributes
    constant AHCI_BAR0_PREFETCH  : std_logic := '0';  -- Non-prefetchable
    constant AHCI_BAR0_TYPE_64   : std_logic := '0';  -- 32-bit addressing (use '1' for 64-bit)
    constant AHCI_BAR0_IO_SPACE  : std_logic := '0';  -- Memory space

    ---------------------------------------------------------------------------
    -- Config Space Offsets (byte addresses)
    ---------------------------------------------------------------------------
    constant AHCI_CFG_VENDOR_DEVICE   : natural := 16#00#;
    constant AHCI_CFG_COMMAND_STATUS  : natural := 16#04#;
    constant AHCI_CFG_REV_CLASS       : natural := 16#08#;
    constant AHCI_CFG_CACHE_LAT_HDR   : natural := 16#0C#;
    constant AHCI_CFG_BAR0            : natural := 16#10#;
    constant AHCI_CFG_BAR1            : natural := 16#14#;  -- Upper 32 bits if 64-bit BAR
    constant AHCI_CFG_BAR2            : natural := 16#18#;  -- Unused
    constant AHCI_CFG_BAR3            : natural := 16#1C#;  -- Unused
    constant AHCI_CFG_BAR4            : natural := 16#20#;  -- Unused
    constant AHCI_CFG_BAR5            : natural := 16#24#;  -- AHCI Index/Data (optional)
    constant AHCI_CFG_CARDBUS_CIS     : natural := 16#28#;
    constant AHCI_CFG_SUBSYS_IDS      : natural := 16#2C#;
    constant AHCI_CFG_EXPANSION_ROM   : natural := 16#30#;
    constant AHCI_CFG_CAP_PTR         : natural := 16#34#;
    constant AHCI_CFG_RESERVED        : natural := 16#38#;
    constant AHCI_CFG_INT_LINE_PIN    : natural := 16#3C#;

    ---------------------------------------------------------------------------
    -- Power Management Capability Structure (offset 0x40)
    ---------------------------------------------------------------------------
    constant AHCI_PM_CAP_OFFSET   : natural := 16#40#;
    constant AHCI_PM_CAP_ID       : std_logic_vector(7 downto 0) := x"01";
    constant AHCI_PM_NEXT_CAP     : std_logic_vector(7 downto 0) := x"50";  -- → MSI

    -- PMC: Version 3 (PCI PM 1.2), D0+D3hot only, no PME, no D1/D2
    constant AHCI_PMC_VALUE       : std_logic_vector(15 downto 0) := x"0003";

    ---------------------------------------------------------------------------
    -- MSI-X Capability Structure (offset 0x50)
    ---------------------------------------------------------------------------
    constant AHCI_MSIX_CAP_OFFSET    : natural := 16#50#;
    constant AHCI_MSIX_CAP_ID        : std_logic_vector(7 downto 0) := x"11";
    constant AHCI_MSIX_NEXT_CAP      : std_logic_vector(7 downto 0) := x"00";
    constant AHCI_MSIX_TABLE_SIZE    : natural := 1;   -- 1 vector
    constant AHCI_MSIX_TABLE_OFFSET  : natural := 16#800#;  -- Within BAR0
    constant AHCI_MSIX_PBA_OFFSET    : natural := 16#C00#;  -- Within BAR0
    constant AHCI_MSIX_TABLE_BIR     : natural := 0;   -- BAR0
    constant AHCI_MSIX_PBA_BIR       : natural := 0;   -- BAR0

    ---------------------------------------------------------------------------
    -- Command Register Bits
    ---------------------------------------------------------------------------
    constant AHCI_CMD_IO_EN           : natural := 0;
    constant AHCI_CMD_MEM_EN          : natural := 1;
    constant AHCI_CMD_BUS_MASTER      : natural := 2;
    constant AHCI_CMD_SPECIAL_CYCLES  : natural := 3;
    constant AHCI_CMD_MWI_EN          : natural := 4;
    constant AHCI_CMD_VGA_PALETTE     : natural := 5;
    constant AHCI_CMD_PARITY_ERR      : natural := 6;
    constant AHCI_CMD_SERR_EN         : natural := 8;
    constant AHCI_CMD_FB2B_EN         : natural := 9;
    constant AHCI_CMD_INTX_DISABLE    : natural := 10;

    ---------------------------------------------------------------------------
    -- Status Register Bits
    ---------------------------------------------------------------------------
    constant AHCI_STATUS_INT_STATUS   : natural := 3;
    constant AHCI_STATUS_CAP_LIST     : natural := 4;
    constant AHCI_STATUS_66MHZ        : natural := 5;
    constant AHCI_STATUS_FB2B         : natural := 7;
    constant AHCI_STATUS_DEVSEL       : natural := 9;   -- 2 bits

    -- Status register default: Capabilities list present
    constant AHCI_STATUS_DEFAULT      : std_logic_vector(15 downto 0) := x"0010";

    ---------------------------------------------------------------------------
    -- Default Memory Addresses (per g6_root_complex_design.md)
    ---------------------------------------------------------------------------
    constant AHCI_BAR0_DEFAULT_BASE   : std_logic_vector(31 downto 0) := x"82000000";


    ---------------------------------------------------------------------------
    -- ABAR (AHCI Base Address Register) - AHCI specific
    -- ABAR is typically BAR5 in legacy mode, but we use BAR0 in AHCI-only mode
    ---------------------------------------------------------------------------
    constant AHCI_ABAR_INDEX          : natural := 0;  -- BAR0 is ABAR

end package pci_ahci_pkg;
