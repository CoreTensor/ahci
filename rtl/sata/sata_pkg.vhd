-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_pkg.vhd
-- Standard: VHDL-2008
-- SATA 3.0 protocol constants, FIS types, and utility functions
-- Reference: Serial ATA Revision 3.0 Specification

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package sata_pkg is

    ---------------------------------------------------------------------------
    -- SATA Primitives (4 bytes each, encoded in 8b/10b)
    -- Format: Kxx.y D10.2 D10.2 D10.2 where first byte is K-character
    ---------------------------------------------------------------------------
    -- Primitives use 32-bit representation (before 8b/10b encoding)
    constant SATA_PRIM_ALIGN  : std_logic_vector(31 downto 0) := x"7B4A4ABC";  -- ALIGN
    constant SATA_PRIM_CONT   : std_logic_vector(31 downto 0) := x"9999AA7C";  -- CONT (continue)
    constant SATA_PRIM_DMAT   : std_logic_vector(31 downto 0) := x"3636B57C";  -- DMAT (DMA terminate)
    constant SATA_PRIM_EOF    : std_logic_vector(31 downto 0) := x"D5D5B57C";  -- EOF
    constant SATA_PRIM_HOLD   : std_logic_vector(31 downto 0) := x"D5D5AA7C";  -- HOLD
    constant SATA_PRIM_HOLDA  : std_logic_vector(31 downto 0) := x"9595AA7C";  -- HOLDA
    constant SATA_PRIM_PMACK  : std_logic_vector(31 downto 0) := x"9595957C";  -- PMACK
    constant SATA_PRIM_PMNAK  : std_logic_vector(31 downto 0) := x"F5F5957C";  -- PMNAK
    constant SATA_PRIM_PMREQ_P: std_logic_vector(31 downto 0) := x"1717B57C";  -- PMREQ_P (partial)
    constant SATA_PRIM_PMREQ_S: std_logic_vector(31 downto 0) := x"7575957C";  -- PMREQ_S (slumber)
    constant SATA_PRIM_R_ERR  : std_logic_vector(31 downto 0) := x"5656B57C";  -- R_ERR
    constant SATA_PRIM_R_IP   : std_logic_vector(31 downto 0) := x"5555B57C";  -- R_IP (data in progress)
    constant SATA_PRIM_R_OK   : std_logic_vector(31 downto 0) := x"3535B57C";  -- R_OK
    constant SATA_PRIM_R_RDY  : std_logic_vector(31 downto 0) := x"4A4A957C";  -- R_RDY
    constant SATA_PRIM_SOF    : std_logic_vector(31 downto 0) := x"3737B57C";  -- SOF
    constant SATA_PRIM_SYNC   : std_logic_vector(31 downto 0) := x"B5B5957C";  -- SYNC
    constant SATA_PRIM_WTRM   : std_logic_vector(31 downto 0) := x"5858B57C";  -- WTRM
    constant SATA_PRIM_X_RDY  : std_logic_vector(31 downto 0) := x"5757B57C";  -- X_RDY

    ---------------------------------------------------------------------------
    -- OOB Signaling (Out-of-Band)
    ---------------------------------------------------------------------------
    -- OOB burst timing (scaled for simulation, real values in comments)
    constant OOB_COMRESET_BURST_CYCLES  : natural := 8;    -- ~106.7ns real
    constant OOB_COMRESET_GAP_CYCLES    : natural := 8;    -- ~106.7ns real
    constant OOB_COMRESET_COUNT         : natural := 6;    -- 6 burst/gap pairs
    constant OOB_COMINIT_BURST_CYCLES   : natural := 8;    -- Device response
    constant OOB_COMINIT_GAP_CYCLES     : natural := 8;
    constant OOB_COMINIT_COUNT          : natural := 6;
    constant OOB_COMWAKE_BURST_CYCLES   : natural := 4;    -- ~55ns real
    constant OOB_COMWAKE_GAP_CYCLES     : natural := 4;
    constant OOB_COMWAKE_COUNT          : natural := 6;
    constant OOB_ALIGN_TX_COUNT         : natural := 10;   -- ALIGNs to send
    constant OOB_ALIGN_RX_MIN          : natural := 3;    -- ALIGNs required for link up

    ---------------------------------------------------------------------------
    -- Power Management Types
    ---------------------------------------------------------------------------
    constant SATA_PM_TYPE_PARTIAL  : std_logic_vector(1 downto 0) := "01";
    constant SATA_PM_TYPE_SLUMBER  : std_logic_vector(1 downto 0) := "10";

    ---------------------------------------------------------------------------
    -- PHY CHARISK Constants
    ---------------------------------------------------------------------------
    constant SATA_CHARISK_PRIMITIVE: std_logic_vector(3 downto 0) := "0001";
    constant SATA_CHARISK_DATA     : std_logic_vector(3 downto 0) := "0000";

    ---------------------------------------------------------------------------
    -- Speed Negotiation
    ---------------------------------------------------------------------------
    constant SATA_SPEED_GEN1       : std_logic_vector(1 downto 0) := "01";

    -- OOB state machine states
    type oob_state_t is (
        OOB_IDLE,
        OOB_COMRESET_SEND,     -- Host sends COMRESET
        OOB_WAIT_COMINIT,      -- Wait for device COMINIT
        OOB_COMINIT_RECV,      -- Receiving COMINIT
        OOB_COMWAKE_SEND,      -- Host sends COMWAKE
        OOB_WAIT_COMWAKE_RECV, -- Wait for device COMWAKE
        OOB_COMWAKE_RECV,      -- Receiving device COMWAKE
        OOB_CALIBRATE,         -- D10.2 calibration pattern
        OOB_ALIGN_SEND,        -- Send ALIGN primitives
        OOB_COMPLETE           -- OOB complete, link ready
    );

    ---------------------------------------------------------------------------
    -- FIS Types (Frame Information Structure)
    ---------------------------------------------------------------------------
    constant FIS_TYPE_REG_H2D  : std_logic_vector(7 downto 0) := x"27";  -- Register H2D
    constant FIS_TYPE_REG_D2H  : std_logic_vector(7 downto 0) := x"34";  -- Register D2H
    constant FIS_TYPE_DMA_ACT  : std_logic_vector(7 downto 0) := x"39";  -- DMA Activate
    constant FIS_TYPE_DMA_SETUP: std_logic_vector(7 downto 0) := x"41";  -- DMA Setup
    constant FIS_TYPE_DATA     : std_logic_vector(7 downto 0) := x"46";  -- Data
    constant FIS_TYPE_BIST_ACT : std_logic_vector(7 downto 0) := x"58";  -- BIST Activate
    constant FIS_TYPE_PIO_SETUP: std_logic_vector(7 downto 0) := x"5F";  -- PIO Setup
    constant FIS_TYPE_DEV_BITS : std_logic_vector(7 downto 0) := x"A1";  -- Set Device Bits

    -- FIS sizes in dwords
    constant FIS_SIZE_REG_H2D  : natural := 5;   -- 20 bytes
    constant FIS_SIZE_REG_D2H  : natural := 5;   -- 20 bytes
    constant FIS_SIZE_DMA_ACT  : natural := 1;   -- 4 bytes
    constant FIS_SIZE_DMA_SETUP: natural := 7;   -- 28 bytes
    constant FIS_SIZE_PIO_SETUP: natural := 5;   -- 20 bytes
    constant FIS_SIZE_BIST_ACT: natural := 3;   -- 12 bytes
    constant FIS_SIZE_DEV_BITS : natural := 2;   -- 8 bytes
    constant FIS_MAX_DATA_DWORDS : natural := 2048;  -- 8KB max data FIS

    ---------------------------------------------------------------------------
    -- ATA Commands (subset for Phase 1)
    ---------------------------------------------------------------------------
    constant ATA_CMD_IDENTIFY_DEVICE : std_logic_vector(7 downto 0) := x"EC";
    constant ATA_CMD_READ_DMA_EXT    : std_logic_vector(7 downto 0) := x"25";
    constant ATA_CMD_WRITE_DMA_EXT   : std_logic_vector(7 downto 0) := x"35";
    constant ATA_CMD_READ_FPDMA_QUEUED : std_logic_vector(7 downto 0) := x"60";  -- NCQ
    constant ATA_CMD_WRITE_FPDMA_QUEUED: std_logic_vector(7 downto 0) := x"61";  -- NCQ
    constant ATA_CMD_FLUSH_CACHE_EXT : std_logic_vector(7 downto 0) := x"EA";
    constant ATA_CMD_SET_FEATURES    : std_logic_vector(7 downto 0) := x"EF";

    ---------------------------------------------------------------------------
    -- ATA Status Register Bits
    ---------------------------------------------------------------------------
    constant ATA_STATUS_ERR  : natural := 0;  -- Error
    constant ATA_STATUS_DRQ  : natural := 3;  -- Data Request
    constant ATA_STATUS_DF   : natural := 5;  -- Device Fault
    constant ATA_STATUS_DRDY : natural := 6;  -- Device Ready
    constant ATA_STATUS_BSY  : natural := 7;  -- Busy

    ---------------------------------------------------------------------------
    -- ATA Error Register Bits
    ---------------------------------------------------------------------------
    constant ATA_ERROR_AMNF  : natural := 0;  -- Address Mark Not Found
    constant ATA_ERROR_TK0NF : natural := 1;  -- Track 0 Not Found
    constant ATA_ERROR_ABRT  : natural := 2;  -- Command Aborted
    constant ATA_ERROR_MCR   : natural := 3;  -- Media Change Request
    constant ATA_ERROR_IDNF  : natural := 4;  -- ID Not Found
    constant ATA_ERROR_MC    : natural := 5;  -- Media Changed
    constant ATA_ERROR_UNC   : natural := 6;  -- Uncorrectable Data
    constant ATA_ERROR_ICRC  : natural := 7;  -- Interface CRC Error

    -- ATA initial status (DRDY set = device ready)
    constant ATA_STATUS_INIT        : std_logic_vector(7 downto 0) := x"50";

    -- ATA maximum sector count (0 means 65536)
    constant ATA_MAX_SECTOR_COUNT   : natural := 65536;

    -- ATA sector size in dwords
    constant ATA_SECTOR_DWORDS      : natural := 128;   -- 512 bytes / 4

    -- Maximum FIS dword counter range
    constant SATA_MAX_FIS_DWORDS    : natural := 16384;  -- 8KB max data FIS

    ---------------------------------------------------------------------------
    -- CRC-32 for SATA (same polynomial as Ethernet)
    ---------------------------------------------------------------------------
    constant SATA_CRC32_POLY  : std_logic_vector(31 downto 0) := x"04C11DB7";
    constant SATA_CRC32_INIT  : std_logic_vector(31 downto 0) := x"52325032";  -- SATA-specific init
    constant SATA_CRC32_CHECK : std_logic_vector(31 downto 0) := x"C704DD7B";

    ---------------------------------------------------------------------------
    -- Scrambler LFSR (x^16 + x^15 + x^13 + x^4 + 1)
    ---------------------------------------------------------------------------
    constant SATA_SCRAMBLER_INIT : std_logic_vector(15 downto 0) := x"FFFF";
    constant SATA_SCRAMBLER_POLY : std_logic_vector(15 downto 0) := x"A011";

    ---------------------------------------------------------------------------
    -- Link Layer States
    ---------------------------------------------------------------------------
    type link_state_t is (
        LINK_RESET,
        LINK_IDLE,
        LINK_SYNC_ESCAPE,
        LINK_NO_COMM,
        LINK_NO_COMM_ERR,
        LINK_PM_DENY,
        LINK_PM_PARTIAL,
        LINK_PM_SLUMBER,
        -- Transmit states
        LINK_TX_HOLD,
        LINK_TX_SYNC,
        LINK_TX_XRDY,
        LINK_TX_SOF,
        LINK_TX_DATA,
        LINK_TX_HOLD_DATA,
        LINK_TX_EOF,
        LINK_TX_WTRM,
        LINK_TX_SYNC_OUT,
        -- Receive states
        LINK_RX_WAIT,
        LINK_RX_RDY,
        LINK_RX_SOF,
        LINK_RX_DATA,
        LINK_RX_HOLD,
        LINK_RX_EOF,
        LINK_RX_GOOD_CRC,
        LINK_RX_BAD_CRC
    );

    ---------------------------------------------------------------------------
    -- FIS Record Types
    ---------------------------------------------------------------------------
    -- Register FIS Host to Device (5 dwords = 20 bytes)
    type fis_reg_h2d_t is record
        fis_type    : std_logic_vector(7 downto 0);   -- 0x27
        pm_port     : std_logic_vector(3 downto 0);   -- Port multiplier port
        reserved0   : std_logic_vector(2 downto 0);
        c           : std_logic;                       -- Command (1) or Control (0)
        command     : std_logic_vector(7 downto 0);   -- ATA command
        features_lo : std_logic_vector(7 downto 0);   -- Features (7:0)
        lba_lo      : std_logic_vector(23 downto 0);  -- LBA (23:0)
        device      : std_logic_vector(7 downto 0);   -- Device/Head register
        lba_hi      : std_logic_vector(23 downto 0);  -- LBA (47:24)
        features_hi : std_logic_vector(7 downto 0);   -- Features (15:8)
        count       : std_logic_vector(15 downto 0);  -- Sector count
        icc         : std_logic_vector(7 downto 0);   -- Isochronous command completion
        control     : std_logic_vector(7 downto 0);   -- Control register
    end record fis_reg_h2d_t;

    constant FIS_REG_H2D_INIT : fis_reg_h2d_t := (
        fis_type    => FIS_TYPE_REG_H2D,
        pm_port     => (others => '0'),
        reserved0   => (others => '0'),
        c           => '0',
        command     => (others => '0'),
        features_lo => (others => '0'),
        lba_lo      => (others => '0'),
        device      => (others => '0'),
        lba_hi      => (others => '0'),
        features_hi => (others => '0'),
        count       => (others => '0'),
        icc         => (others => '0'),
        control     => (others => '0')
    );

    -- Register FIS Device to Host (5 dwords = 20 bytes)
    type fis_reg_d2h_t is record
        fis_type    : std_logic_vector(7 downto 0);   -- 0x34
        pm_port     : std_logic_vector(3 downto 0);
        reserved0   : std_logic_vector(1 downto 0);
        i           : std_logic;                       -- Interrupt bit
        reserved1   : std_logic;
        status      : std_logic_vector(7 downto 0);   -- Status register
        error       : std_logic_vector(7 downto 0);   -- Error register
        lba_lo      : std_logic_vector(23 downto 0);
        device      : std_logic_vector(7 downto 0);
        lba_hi      : std_logic_vector(23 downto 0);
        reserved2   : std_logic_vector(7 downto 0);
        count       : std_logic_vector(15 downto 0);
        reserved3   : std_logic_vector(15 downto 0);
    end record fis_reg_d2h_t;

    constant FIS_REG_D2H_INIT : fis_reg_d2h_t := (
        fis_type    => FIS_TYPE_REG_D2H,
        pm_port     => (others => '0'),
        reserved0   => (others => '0'),
        i           => '0',
        reserved1   => '0',
        status      => (others => '0'),
        error       => (others => '0'),
        lba_lo      => (others => '0'),
        device      => (others => '0'),
        lba_hi      => (others => '0'),
        reserved2   => (others => '0'),
        count       => (others => '0'),
        reserved3   => (others => '0')
    );

    -- PIO Setup FIS (5 dwords = 20 bytes)
    type fis_pio_setup_t is record
        fis_type    : std_logic_vector(7 downto 0);   -- 0x5F
        pm_port     : std_logic_vector(3 downto 0);
        reserved0   : std_logic;
        d           : std_logic;                       -- Data transfer direction
        i           : std_logic;                       -- Interrupt bit
        reserved1   : std_logic;
        status      : std_logic_vector(7 downto 0);
        error       : std_logic_vector(7 downto 0);
        lba_lo      : std_logic_vector(23 downto 0);
        device      : std_logic_vector(7 downto 0);
        lba_hi      : std_logic_vector(23 downto 0);
        reserved2   : std_logic_vector(7 downto 0);
        count       : std_logic_vector(15 downto 0);
        reserved3   : std_logic_vector(7 downto 0);
        e_status    : std_logic_vector(7 downto 0);   -- Ending status
        transfer_cnt: std_logic_vector(15 downto 0);  -- Transfer count
    end record fis_pio_setup_t;

    constant FIS_PIO_SETUP_INIT : fis_pio_setup_t := (
        fis_type     => FIS_TYPE_PIO_SETUP,
        pm_port      => (others => '0'),
        reserved0    => '0',
        d            => '0',
        i            => '0',
        reserved1    => '0',
        status       => (others => '0'),
        error        => (others => '0'),
        lba_lo       => (others => '0'),
        device       => (others => '0'),
        lba_hi       => (others => '0'),
        reserved2    => (others => '0'),
        count        => (others => '0'),
        reserved3    => (others => '0'),
        e_status     => (others => '0'),
        transfer_cnt => (others => '0')
    );

    -- Set Device Bits FIS (2 dwords = 8 bytes)
    type fis_dev_bits_t is record
        fis_type    : std_logic_vector(7 downto 0);   -- 0xA1
        pm_port     : std_logic_vector(3 downto 0);
        reserved0   : std_logic_vector(1 downto 0);
        i           : std_logic;                       -- Interrupt bit
        n           : std_logic;                       -- Notification bit
        status_lo   : std_logic_vector(2 downto 0);   -- Status (2:0)
        reserved1   : std_logic;
        status_hi   : std_logic_vector(2 downto 0);   -- Status (6:4)
        reserved2   : std_logic;
        error       : std_logic_vector(7 downto 0);
        protocol    : std_logic_vector(31 downto 0);  -- Protocol specific
    end record fis_dev_bits_t;

    constant FIS_DEV_BITS_INIT : fis_dev_bits_t := (
        fis_type    => FIS_TYPE_DEV_BITS,
        pm_port     => (others => '0'),
        reserved0   => (others => '0'),
        i           => '0',
        n           => '0',
        status_lo   => (others => '0'),
        reserved1   => '0',
        status_hi   => (others => '0'),
        reserved2   => '0',
        error       => (others => '0'),
        protocol    => (others => '0')
    );

    -- BIST Activate FIS (3 dwords = 12 bytes)
    type fis_bist_activate_t is record
        fis_type    : std_logic_vector(7 downto 0);   -- 0x58
        pm_port     : std_logic_vector(3 downto 0);
        reserved0   : std_logic_vector(3 downto 0);
        pattern     : std_logic_vector(7 downto 0);   -- T,A,S,L,F,P,V,reserved
        reserved1   : std_logic_vector(7 downto 0);
        data        : std_logic_vector(63 downto 0);  -- Pattern data (dwords 1-2)
    end record fis_bist_activate_t;

    constant FIS_BIST_ACT_INIT : fis_bist_activate_t := (
        fis_type    => FIS_TYPE_BIST_ACT,
        pm_port     => (others => '0'),
        reserved0   => (others => '0'),
        pattern     => (others => '0'),
        reserved1   => (others => '0'),
        data        => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- PHY Interface Types
    ---------------------------------------------------------------------------
    type sata_phy_status_t is record
        phy_ready   : std_logic;
        rx_status   : std_logic_vector(2 downto 0);
        oob_done    : std_logic;
        comm_init   : std_logic;
        comm_wake   : std_logic;
    end record sata_phy_status_t;

    constant SATA_PHY_STATUS_INIT : sata_phy_status_t := (
        phy_ready   => '0',
        rx_status   => (others => '0'),
        oob_done    => '0',
        comm_init   => '0',
        comm_wake   => '0'
    );

    ---------------------------------------------------------------------------
    -- Function Declarations
    ---------------------------------------------------------------------------
    -- CRC-32 calculation (one dword at a time)
    function sata_crc32_dword(
        crc  : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0)
    ) return std_logic_vector;

    -- CRC-32 pipelined: first half (bits 0-15)
    function sata_crc32_half_lo(
        crc  : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0)
    ) return std_logic_vector;

    -- CRC-32 pipelined: second half (bits 16-31), takes result of half_lo
    function sata_crc32_half_hi(
        crc  : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0)
    ) return std_logic_vector;

    -- Scrambler advance (one dword)
    function sata_scramble_dword(
        lfsr : std_logic_vector(15 downto 0);
        data : std_logic_vector(31 downto 0)
    ) return std_logic_vector;

    -- Advance scrambler LFSR by 32 bits
    function sata_advance_scrambler(
        lfsr : std_logic_vector(15 downto 0)
    ) return std_logic_vector;

    -- Check if a 32-bit value is a known primitive
    function is_sata_primitive(
        data : std_logic_vector(31 downto 0)
    ) return boolean;

    -- Convert FIS record to dword array
    function fis_h2d_to_dwords(
        fis : fis_reg_h2d_t
    ) return std_logic_vector;

    -- Convert dword array to D2H FIS record
    function dwords_to_fis_d2h(
        data : std_logic_vector(159 downto 0)
    ) return fis_reg_d2h_t;

end package sata_pkg;

package body sata_pkg is

    ---------------------------------------------------------------------------
    -- CRC-32 calculation for one dword
    -- Uses bit-by-bit calculation for simplicity
    ---------------------------------------------------------------------------
    function sata_crc32_dword(
        crc  : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0)
    ) return std_logic_vector is
        variable c : std_logic_vector(31 downto 0) := crc;
        variable d : std_logic_vector(31 downto 0) := data;
        variable new_crc : std_logic_vector(31 downto 0);
    begin
        -- Process each bit (LSB first per SATA spec)
        for i in 0 to 31 loop
            if (c(31) xor d(i)) = '1' then
                c := (c(30 downto 0) & '0') xor SATA_CRC32_POLY;
            else
                c := c(30 downto 0) & '0';
            end if;
        end loop;
        return c;
    end function;

    ---------------------------------------------------------------------------
    -- CRC-32 pipelined: first half (processes bits 0-15)
    ---------------------------------------------------------------------------
    function sata_crc32_half_lo(
        crc  : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0)
    ) return std_logic_vector is
        variable c : std_logic_vector(31 downto 0) := crc;
        variable d : std_logic_vector(31 downto 0) := data;
    begin
        for i in 0 to 15 loop
            if (c(31) xor d(i)) = '1' then
                c := (c(30 downto 0) & '0') xor SATA_CRC32_POLY;
            else
                c := c(30 downto 0) & '0';
            end if;
        end loop;
        return c;
    end function;

    ---------------------------------------------------------------------------
    -- CRC-32 pipelined: second half (processes bits 16-31)
    ---------------------------------------------------------------------------
    function sata_crc32_half_hi(
        crc  : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0)
    ) return std_logic_vector is
        variable c : std_logic_vector(31 downto 0) := crc;
        variable d : std_logic_vector(31 downto 0) := data;
    begin
        for i in 16 to 31 loop
            if (c(31) xor d(i)) = '1' then
                c := (c(30 downto 0) & '0') xor SATA_CRC32_POLY;
            else
                c := c(30 downto 0) & '0';
            end if;
        end loop;
        return c;
    end function;

    ---------------------------------------------------------------------------
    -- Scramble one dword using LFSR
    ---------------------------------------------------------------------------
    function sata_scramble_dword(
        lfsr : std_logic_vector(15 downto 0);
        data : std_logic_vector(31 downto 0)
    ) return std_logic_vector is
        variable l : std_logic_vector(15 downto 0) := lfsr;
        variable result : std_logic_vector(31 downto 0);
        variable feedback : std_logic;
    begin
        for i in 0 to 31 loop
            -- LFSR polynomial: x^16 + x^15 + x^13 + x^4 + 1
            feedback := l(15) xor l(14) xor l(12) xor l(3);
            result(i) := data(i) xor l(15);
            l := l(14 downto 0) & feedback;
        end loop;
        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Advance scrambler LFSR by 32 bits (without data)
    ---------------------------------------------------------------------------
    function sata_advance_scrambler(
        lfsr : std_logic_vector(15 downto 0)
    ) return std_logic_vector is
        variable l : std_logic_vector(15 downto 0) := lfsr;
        variable feedback : std_logic;
    begin
        for i in 0 to 31 loop
            feedback := l(15) xor l(14) xor l(12) xor l(3);
            l := l(14 downto 0) & feedback;
        end loop;
        return l;
    end function;

    ---------------------------------------------------------------------------
    -- Check if value is a SATA primitive
    ---------------------------------------------------------------------------
    function is_sata_primitive(
        data : std_logic_vector(31 downto 0)
    ) return boolean is
    begin
        return data = SATA_PRIM_ALIGN or
               data = SATA_PRIM_CONT or
               data = SATA_PRIM_DMAT or
               data = SATA_PRIM_EOF or
               data = SATA_PRIM_HOLD or
               data = SATA_PRIM_HOLDA or
               data = SATA_PRIM_PMACK or
               data = SATA_PRIM_PMNAK or
               data = SATA_PRIM_PMREQ_P or
               data = SATA_PRIM_PMREQ_S or
               data = SATA_PRIM_R_ERR or
               data = SATA_PRIM_R_IP or
               data = SATA_PRIM_R_OK or
               data = SATA_PRIM_R_RDY or
               data = SATA_PRIM_SOF or
               data = SATA_PRIM_SYNC or
               data = SATA_PRIM_WTRM or
               data = SATA_PRIM_X_RDY;
    end function;

    ---------------------------------------------------------------------------
    -- Convert H2D FIS record to 160-bit vector (5 dwords)
    ---------------------------------------------------------------------------
    function fis_h2d_to_dwords(
        fis : fis_reg_h2d_t
    ) return std_logic_vector is
        variable result : std_logic_vector(159 downto 0);
    begin
        -- Dword 0: FIS type, PM port, C bit, Command, Features low
        result(7 downto 0)   := fis.fis_type;
        result(11 downto 8)  := fis.pm_port;
        result(14 downto 12) := fis.reserved0;
        result(15)           := fis.c;
        result(23 downto 16) := fis.command;
        result(31 downto 24) := fis.features_lo;

        -- Dword 1: LBA low (23:0), Device
        result(55 downto 32) := fis.lba_lo;
        result(63 downto 56) := fis.device;

        -- Dword 2: LBA high (47:24), Features high
        result(87 downto 64) := fis.lba_hi;
        result(95 downto 88) := fis.features_hi;

        -- Dword 3: Count, ICC, Control
        result(111 downto 96)  := fis.count;
        result(119 downto 112) := fis.icc;
        result(127 downto 120) := fis.control;

        -- Dword 4: Reserved
        result(159 downto 128) := (others => '0');

        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Convert 160-bit vector to D2H FIS record
    ---------------------------------------------------------------------------
    function dwords_to_fis_d2h(
        data : std_logic_vector(159 downto 0)
    ) return fis_reg_d2h_t is
        variable fis : fis_reg_d2h_t;
    begin
        -- Dword 0
        fis.fis_type   := data(7 downto 0);
        fis.pm_port    := data(11 downto 8);
        fis.reserved0  := data(13 downto 12);
        fis.i          := data(14);
        fis.reserved1  := data(15);
        fis.status     := data(23 downto 16);
        fis.error      := data(31 downto 24);

        -- Dword 1
        fis.lba_lo     := data(55 downto 32);
        fis.device     := data(63 downto 56);

        -- Dword 2
        fis.lba_hi     := data(87 downto 64);
        fis.reserved2  := data(95 downto 88);

        -- Dword 3
        fis.count      := data(111 downto 96);
        fis.reserved3  := data(127 downto 112);

        return fis;
    end function;

end package body sata_pkg;
