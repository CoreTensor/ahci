-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_pkg.vhd
-- Standard: VHDL-2008
-- AHCI 1.3.1 data structures: Command Header, PRDT, FIS area
-- Reference: Serial ATA AHCI 1.3.1 Specification

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package ahci_pkg is

    ---------------------------------------------------------------------------
    -- AHCI Configuration Constants
    ---------------------------------------------------------------------------
    constant AHCI_NUM_PORTS     : natural := 4;     -- 4 ports
    constant AHCI_NUM_CMD_SLOTS : natural := 32;    -- 32 command slots per port
    constant AHCI_MAX_PRDT      : natural := 65535; -- Max PRDT entries per cmd
    constant AHCI_PRDT_MAX_SIZE : natural := 4194304; -- 4MB max per PRDT entry

    -- Memory region sizes
    constant AHCI_CMD_LIST_SIZE : natural := 1024;  -- 1KB command list (32 slots * 32 bytes)
    constant AHCI_FIS_RX_SIZE   : natural := 256;   -- 256 bytes received FIS area
    constant AHCI_CMD_TBL_SIZE  : natural := 256;   -- Min command table size (no PRDT)

    -- Command header sizing
    constant AHCI_CMD_HDR_BYTES     : natural := 32;   -- 32 bytes per command header
    constant AHCI_CMD_HDR_DWORDS    : natural := 8;    -- 8 dwords per command header
    constant AHCI_CFIS_MAX_DWORDS   : natural := 16;   -- 64 bytes max CFIS

    -- Task File Data initial value (no device present state)
    constant AHCI_TFD_INIT          : std_logic_vector(31 downto 0) := x"0000007F";

    -- Signature for no device present
    constant AHCI_SIG_NO_DEVICE     : std_logic_vector(31 downto 0) := x"FFFFFFFF";

    ---------------------------------------------------------------------------
    -- Command Header (32 bytes each, 32 per port = 1KB command list)
    ---------------------------------------------------------------------------
    -- DW0 layout
    constant CH_DW0_CFL_LO    : natural := 0;   -- Command FIS Length (2:0) in dwords
    constant CH_DW0_CFL_HI    : natural := 4;   -- CFL bits (4:0), 5 bits total
    constant CH_DW0_ATAPI     : natural := 5;   -- ATAPI command
    constant CH_DW0_WRITE     : natural := 6;   -- Write (1) vs Read (0)
    constant CH_DW0_PREFETCH  : natural := 7;   -- Prefetchable
    constant CH_DW0_RESET     : natural := 8;   -- Reset
    constant CH_DW0_BIST      : natural := 9;   -- BIST
    constant CH_DW0_CLEAR_BSY : natural := 10;  -- Clear Busy on R_OK
    constant CH_DW0_RESERVED  : natural := 11;  -- Reserved
    constant CH_DW0_PMP_LO    : natural := 12;  -- Port Multiplier Port (15:12)
    constant CH_DW0_PMP_HI    : natural := 15;
    constant CH_DW0_PRDTL_LO  : natural := 16;  -- PRDT Length (31:16)
    constant CH_DW0_PRDTL_HI  : natural := 31;

    -- Command header record (32 bytes = 8 dwords)
    type ahci_cmd_header_t is record
        -- DW0: Flags and PRDT length
        cfl         : std_logic_vector(4 downto 0);   -- Command FIS length in dwords
        atapi       : std_logic;                       -- ATAPI command
        write       : std_logic;                       -- Write direction
        prefetch    : std_logic;                       -- Prefetchable
        reset       : std_logic;                       -- Reset
        bist        : std_logic;                       -- BIST
        clear_bsy   : std_logic;                       -- Clear BSY on R_OK
        reserved0   : std_logic;
        pmp         : std_logic_vector(3 downto 0);   -- Port multiplier port
        prdtl       : std_logic_vector(15 downto 0);  -- PRDT entry count

        -- DW1: Physical Region Descriptor Byte Count (RO by HBA)
        prdbc       : std_logic_vector(31 downto 0);  -- Bytes transferred

        -- DW2-3: Command Table Base Address (128-byte aligned)
        ctba        : std_logic_vector(63 downto 0);  -- Command table base (bits 6:0 reserved)

        -- DW4-7: Reserved
        reserved1   : std_logic_vector(127 downto 0);
    end record ahci_cmd_header_t;

    constant AHCI_CMD_HEADER_INIT : ahci_cmd_header_t := (
        cfl         => (others => '0'),
        atapi       => '0',
        write       => '0',
        prefetch    => '0',
        reset       => '0',
        bist        => '0',
        clear_bsy   => '0',
        reserved0   => '0',
        pmp         => (others => '0'),
        prdtl       => (others => '0'),
        prdbc       => (others => '0'),
        ctba        => (others => '0'),
        reserved1   => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Physical Region Descriptor Table Entry (16 bytes)
    ---------------------------------------------------------------------------
    type ahci_prdt_entry_t is record
        -- DW0-1: Data Base Address (2-byte aligned, 64-bit)
        dba         : std_logic_vector(63 downto 0);  -- Bits 0 reserved

        -- DW2: Reserved
        reserved    : std_logic_vector(31 downto 0);

        -- DW3: Description Information
        dbc         : std_logic_vector(21 downto 0);  -- Byte count (21:0), zero-based
        reserved1   : std_logic_vector(8 downto 0);   -- Reserved (30:22)
        i           : std_logic;                       -- Interrupt on completion
    end record ahci_prdt_entry_t;

    constant AHCI_PRDT_ENTRY_INIT : ahci_prdt_entry_t := (
        dba         => (others => '0'),
        reserved    => (others => '0'),
        dbc         => (others => '0'),
        reserved1   => (others => '0'),
        i           => '0'
    );

    ---------------------------------------------------------------------------
    -- Command Table (variable size: 128-byte CFIS + 64-byte ACMD + 16-byte reserved + N*16 PRDT)
    ---------------------------------------------------------------------------
    constant CMD_TBL_CFIS_OFFSET  : natural := 0;    -- 0x00: Command FIS (64 bytes max)
    constant CMD_TBL_ACMD_OFFSET  : natural := 64;   -- 0x40: ATAPI command (16 bytes)
    constant CMD_TBL_PRDT_OFFSET  : natural := 128;  -- 0x80: PRDT starts here

    ---------------------------------------------------------------------------
    -- Received FIS Area Layout (256 bytes per port)
    ---------------------------------------------------------------------------
    constant FIS_RX_DSFIS_OFFSET : natural := 0;     -- 0x00: DMA Setup FIS (28 bytes)
    constant FIS_RX_PSFIS_OFFSET : natural := 32;    -- 0x20: PIO Setup FIS (20 bytes)
    constant FIS_RX_RFIS_OFFSET  : natural := 64;    -- 0x40: D2H Register FIS (20 bytes)
    constant FIS_RX_SDBFIS_OFFSET: natural := 88;    -- 0x58: Set Device Bits FIS (8 bytes)
    constant FIS_RX_UFIS_OFFSET  : natural := 96;    -- 0x60: Unknown FIS (64 bytes max)

    ---------------------------------------------------------------------------
    -- Port Signature Values (from IDENTIFY response)
    ---------------------------------------------------------------------------
    constant SIG_ATA_DEVICE      : std_logic_vector(31 downto 0) := x"00000101";
    constant SIG_ATAPI_DEVICE    : std_logic_vector(31 downto 0) := x"EB140101";
    constant SIG_SEMB_DEVICE     : std_logic_vector(31 downto 0) := x"C33C0101";
    constant SIG_PM_DEVICE       : std_logic_vector(31 downto 0) := x"96690101";

    ---------------------------------------------------------------------------
    -- Command Slot State Machine States
    ---------------------------------------------------------------------------
    type cmd_slot_state_t is (
        SLOT_IDLE,
        SLOT_FETCH_HEADER,
        SLOT_FETCH_CFIS,
        SLOT_SEND_FIS,
        SLOT_WAIT_DMA,
        SLOT_PRDT_FETCH,
        SLOT_PRDT_XFER,
        SLOT_WAIT_D2H,
        SLOT_COMPLETE,
        SLOT_ERROR
    );

    ---------------------------------------------------------------------------
    -- Port Command Engine States
    ---------------------------------------------------------------------------
    type port_cmd_state_t is (
        PCMD_IDLE,
        PCMD_SELECT_SLOT,
        PCMD_FETCH_CMD_HDR,
        PCMD_PARSE_CMD_HDR,
        PCMD_FETCH_CMD_TBL,
        PCMD_SEND_H2D_FIS,
        PCMD_WAIT_D2H,
        PCMD_RX_DATA,
        PCMD_TX_DATA,
        PCMD_UPDATE_PRDBC,
        PCMD_POST_INT,
        PCMD_COMPLETE,
        PCMD_ERROR
    );

    ---------------------------------------------------------------------------
    -- DMA Request Type
    ---------------------------------------------------------------------------
    type dma_req_type_t is (
        DMA_READ,       -- Read from memory
        DMA_WRITE       -- Write to memory
    );

    -- DMA request record
    type dma_request_t is record
        valid       : std_logic;
        req_type    : dma_req_type_t;
        addr        : std_logic_vector(63 downto 0);
        length      : std_logic_vector(21 downto 0);  -- Up to 4MB
        last        : std_logic;                       -- Last transfer
        port_num    : std_logic_vector(1 downto 0);   -- Source port
    end record dma_request_t;

    constant DMA_REQUEST_INIT : dma_request_t := (
        valid       => '0',
        req_type    => DMA_READ,
        addr        => (others => '0'),
        length      => (others => '0'),
        last        => '0',
        port_num    => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- FIS Receive Buffer Types
    ---------------------------------------------------------------------------
    type fis_rx_update_t is (
        FIS_UPDATE_NONE,
        FIS_UPDATE_D2H,
        FIS_UPDATE_PIO,
        FIS_UPDATE_DMA,
        FIS_UPDATE_SDB,
        FIS_UPDATE_UNK
    );

    ---------------------------------------------------------------------------
    -- Utility Functions
    ---------------------------------------------------------------------------
    -- Convert command header from 256-bit vector
    function to_cmd_header(data : std_logic_vector(255 downto 0)) return ahci_cmd_header_t;

    -- Convert command header to 256-bit vector
    function from_cmd_header(hdr : ahci_cmd_header_t) return std_logic_vector;

    -- Convert PRDT entry from 128-bit vector
    function to_prdt_entry(data : std_logic_vector(127 downto 0)) return ahci_prdt_entry_t;

    -- Get actual byte count from PRDT (zero-based DBC + 1)
    function prdt_byte_count(dbc : std_logic_vector(21 downto 0)) return unsigned;

end package ahci_pkg;

package body ahci_pkg is

    ---------------------------------------------------------------------------
    -- Convert 256-bit vector to command header
    ---------------------------------------------------------------------------
    function to_cmd_header(data : std_logic_vector(255 downto 0)) return ahci_cmd_header_t is
        variable hdr : ahci_cmd_header_t;
    begin
        -- DW0
        hdr.cfl       := data(4 downto 0);
        hdr.atapi     := data(5);
        hdr.write     := data(6);
        hdr.prefetch  := data(7);
        hdr.reset     := data(8);
        hdr.bist      := data(9);
        hdr.clear_bsy := data(10);
        hdr.reserved0 := data(11);
        hdr.pmp       := data(15 downto 12);
        hdr.prdtl     := data(31 downto 16);

        -- DW1
        hdr.prdbc     := data(63 downto 32);

        -- DW2-3 (64-bit CTBA)
        hdr.ctba      := data(127 downto 64);

        -- DW4-7 (reserved)
        hdr.reserved1 := data(255 downto 128);

        return hdr;
    end function;

    ---------------------------------------------------------------------------
    -- Convert command header to 256-bit vector
    ---------------------------------------------------------------------------
    function from_cmd_header(hdr : ahci_cmd_header_t) return std_logic_vector is
        variable result : std_logic_vector(255 downto 0);
    begin
        -- DW0
        result(4 downto 0)   := hdr.cfl;
        result(5)            := hdr.atapi;
        result(6)            := hdr.write;
        result(7)            := hdr.prefetch;
        result(8)            := hdr.reset;
        result(9)            := hdr.bist;
        result(10)           := hdr.clear_bsy;
        result(11)           := hdr.reserved0;
        result(15 downto 12) := hdr.pmp;
        result(31 downto 16) := hdr.prdtl;

        -- DW1
        result(63 downto 32) := hdr.prdbc;

        -- DW2-3
        result(127 downto 64) := hdr.ctba;

        -- DW4-7
        result(255 downto 128) := hdr.reserved1;

        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Convert 128-bit vector to PRDT entry
    ---------------------------------------------------------------------------
    function to_prdt_entry(data : std_logic_vector(127 downto 0)) return ahci_prdt_entry_t is
        variable entry : ahci_prdt_entry_t;
    begin
        -- DW0-1: Data Base Address
        entry.dba       := data(63 downto 0);

        -- DW2: Reserved
        entry.reserved  := data(95 downto 64);

        -- DW3: DBC and flags
        entry.dbc       := data(117 downto 96);
        entry.reserved1 := data(126 downto 118);
        entry.i         := data(127);

        return entry;
    end function;

    ---------------------------------------------------------------------------
    -- Get actual byte count from PRDT DBC (zero-based, so +1)
    ---------------------------------------------------------------------------
    function prdt_byte_count(dbc : std_logic_vector(21 downto 0)) return unsigned is
    begin
        return unsigned(dbc) + 1;
    end function;

end package body ahci_pkg;
