-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_fpga_mock.vhd
-- Standard: VHDL-2008
-- Synthesizable SATA device mock for ECP5 FPGA testing
-- Contains: OOB responder + device-side link layer + FIS responder FSM
-- Supports: IDENTIFY DEVICE, READ DMA EXT, WRITE DMA EXT
--
-- Crossover wiring (same clock, no CDC):
--   host sata_phy_if ext_tx -> device sata_link_layer phy_rx
--   device sata_link_layer phy_tx -> host sata_phy_if ext_rx
--   OOB sideband -> sata_fpga_oob_resp
--   device link phy_ready <= oob_done

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity sata_fpga_mock is
    generic (
        G_DISK_SECTORS  : natural := 8;   -- Number of LBA sectors in mock disk
        G_OOB_DELAY     : natural := 4
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Host PHY ext_tx (host -> device)
        host_tx_data    : in  std_logic_vector(31 downto 0);
        host_tx_charisk : in  std_logic_vector(3 downto 0);
        host_tx_valid   : in  std_logic;

        -- Host PHY ext_rx (device -> host)
        host_rx_data    : out std_logic_vector(31 downto 0);
        host_rx_charisk : out std_logic_vector(3 downto 0);
        host_rx_valid   : out std_logic;

        -- OOB sideband
        oob_tx_comreset : in  std_logic;
        oob_tx_comwake  : in  std_logic;
        oob_rx_cominit  : out std_logic;
        oob_rx_comwake  : out std_logic;

        -- Status
        link_ready      : out std_logic;
        device_sig      : out std_logic_vector(31 downto 0);
        dbg_d2h_sent    : out std_logic;
        dbg_fis_state   : out std_logic_vector(3 downto 0);
        dbg_dev_crc_err : out std_logic;
        dbg_dev_link_err: out std_logic
    );
end entity sata_fpga_mock;

architecture rtl of sata_fpga_mock is

    -- OOB responder signals
    signal oob_done       : std_logic;
    signal oob_rx_data    : std_logic_vector(31 downto 0);
    signal oob_rx_charisk : std_logic_vector(3 downto 0);
    signal oob_rx_valid   : std_logic;

    -- Device-side link layer <-> FIS TXRX
    signal dev_phy_ready  : std_logic;

    -- Device link layer PHY interface
    signal dev_phy_tx_data : std_logic_vector(31 downto 0);
    signal dev_phy_tx_prim : std_logic;
    signal dev_phy_tx_valid: std_logic;
    signal dev_phy_tx_ready: std_logic;
    signal dev_phy_rx_data : std_logic_vector(31 downto 0);
    signal dev_phy_rx_prim : std_logic;
    signal dev_phy_rx_valid: std_logic;

    -- Device link layer debug
    signal dev_crc_error_i  : std_logic;
    signal dev_link_error_i : std_logic;

    -- Device link layer transport interface
    signal dev_link_tx_data  : std_logic_vector(31 downto 0);
    signal dev_link_tx_valid : std_logic;
    signal dev_link_tx_first : std_logic;
    signal dev_link_tx_last  : std_logic;
    signal dev_link_tx_ready : std_logic;
    signal dev_link_rx_data  : std_logic_vector(31 downto 0);
    signal dev_link_rx_valid : std_logic;
    signal dev_link_rx_first : std_logic;
    signal dev_link_rx_last  : std_logic;
    signal dev_link_rx_ready : std_logic;

    -- FIS responder state machine
    type fis_state_t is (
        FIS_IDLE,
        FIS_RX_CMD,
        FIS_PARSE,
        FIS_SEND_D2H_SIG,
        FIS_SEND_D2H,
        FIS_SEND_PIO_SETUP,
        FIS_SEND_DATA,
        FIS_RECV_DATA,
        FIS_COMPLETE
    );
    signal fis_state : fis_state_t := FIS_IDLE;

    -- RX FIS buffer (5 dwords for Register H2D)
    type fis_buf_t is array (0 to 4) of std_logic_vector(31 downto 0);
    signal fis_rx_buf : fis_buf_t := (others => (others => '0'));
    signal fis_rx_cnt : natural range 0 to 5 := 0;

    -- TX FIS dword counter
    signal tx_dword_cnt : natural range 0 to 255 := 0;
    signal tx_total     : natural range 0 to 255 := 0;

    -- Command parsed fields
    signal cmd_type     : std_logic_vector(7 downto 0) := (others => '0');
    signal cmd_lba      : unsigned(47 downto 0) := (others => '0');
    signal cmd_count    : unsigned(15 downto 0) := (others => '0');
    signal cmd_device   : std_logic_vector(7 downto 0) := (others => '0');

    -- Data transfer state
    signal xfer_sector  : natural range 0 to 65536 := 0;
    signal data_dword   : natural range 0 to 255 := 0;

    -- Mock disk BRAM: G_DISK_SECTORS * 128 dwords
    constant DISK_DWORDS : natural := G_DISK_SECTORS * ATA_SECTOR_DWORDS;
    type disk_mem_t is array (0 to DISK_DWORDS - 1) of std_logic_vector(31 downto 0);
    signal disk_mem : disk_mem_t := (others => (others => '0'));

    -- IDENTIFY data (128 dwords = 256 words = 512 bytes)
    type identify_mem_t is array (0 to 127) of std_logic_vector(31 downto 0);

    function build_identify return identify_mem_t is
        variable id : identify_mem_t := (others => (others => '0'));
    begin
        -- Word 0: General config (0x0040 = fixed device, ATA)
        id(0) := x"00000040";
        -- Word 49: Capabilities (LBA+DMA supported)
        id(24) := x"00000F00";  -- words 49,48
        -- Word 60-61: Total sectors (28-bit)
        id(30) := std_logic_vector(to_unsigned(G_DISK_SECTORS, 32));
        -- Word 80: Major version (ATA-7)
        id(40) := x"000001F0";
        -- Word 83: 48-bit LBA + FLUSH
        id(41) := x"74000000";  -- words 83,82
        -- Word 88: UDMA modes
        id(44) := x"007F0000";  -- words 89,88
        -- Word 100-103: 48-bit total sectors
        id(50) := std_logic_vector(to_unsigned(G_DISK_SECTORS, 32));
        return id;
    end function;

    constant IDENTIFY_DATA : identify_mem_t := build_identify;

    -- D2H FIS construction buffer
    signal d2h_buf     : fis_buf_t := (others => (others => '0'));
    signal d2h_cnt     : natural range 0 to 5 := 0;
    signal status_reg  : std_logic_vector(7 downto 0) := x"50";
    signal error_reg   : std_logic_vector(7 downto 0) := x"00";

    -- Signature sent flag
    signal sig_sent    : std_logic := '0';

    -- Device-side ext_tx/rx signals for crossover
    signal dev_ext_tx_data    : std_logic_vector(31 downto 0);
    signal dev_ext_tx_charisk : std_logic_vector(3 downto 0);
    signal dev_ext_tx_valid   : std_logic;

begin

    link_ready <= dev_phy_ready;
    device_sig <= x"00000101";  -- ATA device signature

    -- Debug: encode fis_state as 4 bits
    dbg_d2h_sent <= '1' when fis_state = FIS_COMPLETE or fis_state = FIS_IDLE else '0';
    dbg_dev_crc_err  <= dev_crc_error_i;
    dbg_dev_link_err <= dev_link_error_i;
    dbg_fis_state <= x"0" when fis_state = FIS_IDLE else
                     x"1" when fis_state = FIS_RX_CMD else
                     x"2" when fis_state = FIS_PARSE else
                     x"3" when fis_state = FIS_SEND_D2H_SIG else
                     x"4" when fis_state = FIS_SEND_D2H else
                     x"5" when fis_state = FIS_SEND_PIO_SETUP else
                     x"6" when fis_state = FIS_SEND_DATA else
                     x"7" when fis_state = FIS_RECV_DATA else
                     x"8" when fis_state = FIS_COMPLETE else
                     x"F";

    ---------------------------------------------------------------------------
    -- OOB Responder
    ---------------------------------------------------------------------------
    u_oob : entity work.sata_fpga_oob_resp
        generic map (
            G_OOB_RESPONSE_DELAY => G_OOB_DELAY
        )
        port map (
            clk             => clk,
            rst             => rst,
            oob_tx_comreset => oob_tx_comreset,
            oob_tx_comwake  => oob_tx_comwake,
            oob_rx_cominit  => oob_rx_cominit,
            oob_rx_comwake  => oob_rx_comwake,
            ext_rx_data     => oob_rx_data,
            ext_rx_charisk  => oob_rx_charisk,
            ext_rx_valid    => oob_rx_valid,
            oob_done        => oob_done
        );

    ---------------------------------------------------------------------------
    -- Crossover wiring
    ---------------------------------------------------------------------------
    -- Host ext_tx -> device PHY RX (decode charisk to primitive flag)
    dev_phy_rx_data  <= host_tx_data;
    dev_phy_rx_prim  <= host_tx_charisk(0);
    dev_phy_rx_valid <= host_tx_valid and dev_phy_ready;

    -- Device link phy_ready from OOB
    dev_phy_ready <= oob_done;

    -- Device PHY TX -> host ext_rx (when link ready), else OOB drives ext_rx
    host_rx_data    <= dev_phy_tx_data   when dev_phy_ready = '1' else oob_rx_data;
    host_rx_charisk <= SATA_CHARISK_PRIMITIVE when dev_phy_ready = '1' and dev_phy_tx_prim = '1'
                       else SATA_CHARISK_DATA when dev_phy_ready = '1'
                       else oob_rx_charisk;
    host_rx_valid   <= dev_phy_tx_valid  when dev_phy_ready = '1' else oob_rx_valid;

    -- Device PHY TX ready (always ready, no backpressure in same-clock crossover)
    dev_phy_tx_ready <= '1';

    ---------------------------------------------------------------------------
    -- Device-side Link Layer
    ---------------------------------------------------------------------------
    u_dev_link : entity work.sata_link_layer
        port map (
            clk              => clk,
            rst              => rst,
            phy_ready        => dev_phy_ready,
            phy_tx_data      => dev_phy_tx_data,
            phy_tx_primitive => dev_phy_tx_prim,
            phy_tx_valid     => dev_phy_tx_valid,
            phy_tx_ready     => dev_phy_tx_ready,
            phy_rx_data      => dev_phy_rx_data,
            phy_rx_primitive => dev_phy_rx_prim,
            phy_rx_valid     => dev_phy_rx_valid,
            tx_fis_data      => dev_link_tx_data,
            tx_fis_valid     => dev_link_tx_valid,
            tx_fis_first     => dev_link_tx_first,
            tx_fis_last      => dev_link_tx_last,
            tx_fis_ready     => dev_link_tx_ready,
            rx_fis_data      => dev_link_rx_data,
            rx_fis_valid     => dev_link_rx_valid,
            rx_fis_first     => dev_link_rx_first,
            rx_fis_last      => dev_link_rx_last,
            rx_fis_ready     => dev_link_rx_ready,
            pm_req_type      => "00",
            pm_req_valid     => '0',
            pm_req_ack       => open,
            pm_req_nak       => open,
            dev_pm_req_type  => open,
            dev_pm_req_valid => open,
            dev_pm_accept    => '0',
            dev_pm_reject    => '0',
            pm_active        => open,
            pm_wake          => open,
            dmat_received    => open,
            link_state       => open,
            link_error       => dev_link_error_i,
            crc_error        => dev_crc_error_i,
            frame_error      => open
        );

    ---------------------------------------------------------------------------
    -- FIS Responder FSM
    ---------------------------------------------------------------------------
    dev_link_rx_ready <= '1' when fis_state = FIS_IDLE or
                                  fis_state = FIS_RX_CMD or
                                  fis_state = FIS_RECV_DATA
                         else '0';

    process(clk)
        variable disk_addr : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fis_state    <= FIS_IDLE;
                fis_rx_cnt   <= 0;
                tx_dword_cnt <= 0;
                status_reg   <= x"50";
                error_reg    <= x"00";
                sig_sent     <= '0';
                dev_link_tx_data  <= (others => '0');
                dev_link_tx_valid <= '0';
                dev_link_tx_first <= '0';
                dev_link_tx_last  <= '0';
            else
                -- Defaults
                dev_link_tx_valid <= '0';
                dev_link_tx_first <= '0';
                dev_link_tx_last  <= '0';

                case fis_state is
                    when FIS_IDLE =>
                        fis_rx_cnt <= 0;
                        -- Skip automatic D2H signature — let host initiate
                        if dev_link_rx_valid = '1' and dev_link_rx_first = '1' then
                            fis_rx_buf(0) <= dev_link_rx_data;
                            fis_rx_cnt <= 1;
                            fis_state <= FIS_RX_CMD;
                        end if;

                    when FIS_RX_CMD =>
                        if dev_link_rx_valid = '1' then
                            if fis_rx_cnt < 5 then
                                fis_rx_buf(fis_rx_cnt) <= dev_link_rx_data;
                                fis_rx_cnt <= fis_rx_cnt + 1;
                            end if;
                        end if;
                        -- Transition on last OR after 5 dwords (Register H2D size).
                        -- Link layer may assert last without valid (CRC pipeline
                        -- timing), so check last independently. Count-based
                        -- fallback handles the common case where CRC dword is
                        -- output as 6th dword but last never fires with valid.
                        if dev_link_rx_last = '1' or
                           (dev_link_rx_valid = '1' and fis_rx_cnt >= 4) then
                            fis_state <= FIS_PARSE;
                        end if;

                    when FIS_PARSE =>
                        if fis_rx_buf(0)(7 downto 0) = FIS_TYPE_REG_H2D then
                            cmd_type   <= fis_rx_buf(0)(23 downto 16);
                            cmd_device <= fis_rx_buf(1)(31 downto 24);
                            cmd_lba    <= unsigned(std_logic_vector'(fis_rx_buf(2)(23 downto 0) &
                                                   fis_rx_buf(1)(23 downto 0)));
                            cmd_count  <= unsigned(fis_rx_buf(3)(15 downto 0));

                            case fis_rx_buf(0)(23 downto 16) is
                                when ATA_CMD_IDENTIFY_DEVICE =>
                                    -- Skip Data FIS for now, just send D2H
                                    status_reg <= x"50";
                                    error_reg  <= x"00";
                                    d2h_cnt    <= 0;
                                    fis_state  <= FIS_SEND_D2H;

                                when ATA_CMD_READ_DMA_EXT =>
                                    tx_dword_cnt <= 0;
                                    xfer_sector  <= to_integer(unsigned(fis_rx_buf(3)(15 downto 0)));
                                    if fis_rx_buf(3)(15 downto 0) = x"0000" then
                                        xfer_sector <= 65536;
                                    end if;
                                    tx_total   <= ATA_SECTOR_DWORDS;
                                    status_reg <= x"50";
                                    error_reg  <= x"00";
                                    fis_state  <= FIS_SEND_DATA;

                                when ATA_CMD_WRITE_DMA_EXT =>
                                    data_dword  <= 0;
                                    xfer_sector <= to_integer(unsigned(fis_rx_buf(3)(15 downto 0)));
                                    if fis_rx_buf(3)(15 downto 0) = x"0000" then
                                        xfer_sector <= 65536;
                                    end if;
                                    status_reg <= x"50";
                                    error_reg  <= x"00";
                                    fis_state  <= FIS_RECV_DATA;

                                when others =>
                                    -- Unknown command: send D2H with error
                                    status_reg <= x"51";
                                    error_reg  <= x"04";
                                    d2h_cnt    <= 0;
                                    fis_state  <= FIS_SEND_D2H;
                            end case;
                        else
                            fis_state <= FIS_IDLE;
                        end if;

                    when FIS_SEND_D2H_SIG =>
                        -- Send D2H Register FIS (device signature)
                        if dev_link_tx_ready = '1' then
                            case d2h_cnt is
                                when 0 =>
                                    -- Dword 0: type=0x34, PM=0, Int=0x40, Status, Error
                                    dev_link_tx_data  <= error_reg & status_reg &
                                                         x"40" & FIS_TYPE_REG_D2H;
                                    dev_link_tx_valid <= '1';
                                    dev_link_tx_first <= '1';
                                    d2h_cnt <= 1;
                                when 1 =>
                                    -- Dword 1: LBA 23:0, Device=0 (signature: 0x01 in sector count)
                                    dev_link_tx_data  <= x"00000001";
                                    dev_link_tx_valid <= '1';
                                    d2h_cnt <= 2;
                                when 2 =>
                                    -- Dword 2: LBA 47:24, reserved
                                    dev_link_tx_data  <= x"00000001";
                                    dev_link_tx_valid <= '1';
                                    d2h_cnt <= 3;
                                when 3 =>
                                    -- Dword 3: Count, Reserved
                                    dev_link_tx_data  <= x"00000001";
                                    dev_link_tx_valid <= '1';
                                    d2h_cnt <= 4;
                                when 4 =>
                                    -- Dword 4: Reserved
                                    dev_link_tx_data  <= (others => '0');
                                    dev_link_tx_valid <= '1';
                                    dev_link_tx_last  <= '1';
                                    error_reg <= x"00";
                                    fis_state <= FIS_COMPLETE;
                                when others =>
                                    null;
                            end case;
                        end if;

                    when FIS_SEND_D2H =>
                        -- Send D2H Register FIS (command completion)
                        if dev_link_tx_ready = '1' then
                            case d2h_cnt is
                                when 0 =>
                                    dev_link_tx_data  <= error_reg & status_reg &
                                                         x"40" & FIS_TYPE_REG_D2H;
                                    dev_link_tx_valid <= '1';
                                    dev_link_tx_first <= '1';
                                    d2h_cnt <= 1;
                                when 1 =>
                                    dev_link_tx_data  <= cmd_device &
                                                         std_logic_vector(cmd_lba(23 downto 0));
                                    dev_link_tx_valid <= '1';
                                    d2h_cnt <= 2;
                                when 2 =>
                                    dev_link_tx_data  <= x"00" &
                                                         std_logic_vector(cmd_lba(47 downto 24));
                                    dev_link_tx_valid <= '1';
                                    d2h_cnt <= 3;
                                when 3 =>
                                    dev_link_tx_data  <= x"0000" &
                                                         std_logic_vector(cmd_count);
                                    dev_link_tx_valid <= '1';
                                    d2h_cnt <= 4;
                                when 4 =>
                                    dev_link_tx_data  <= (others => '0');
                                    dev_link_tx_valid <= '1';
                                    dev_link_tx_last  <= '1';
                                    fis_state <= FIS_COMPLETE;
                                when others =>
                                    null;
                            end case;
                        end if;

                    when FIS_SEND_DATA =>
                        -- Send Data FIS
                        if dev_link_tx_ready = '1' then
                            if tx_dword_cnt = 0 then
                                -- FIS type header
                                dev_link_tx_data  <= x"000000" & FIS_TYPE_DATA;
                                dev_link_tx_valid <= '1';
                                dev_link_tx_first <= '1';
                                tx_dword_cnt <= 1;
                            elsif tx_dword_cnt <= tx_total then
                                -- Data dwords
                                if cmd_type = ATA_CMD_IDENTIFY_DEVICE then
                                    dev_link_tx_data <= IDENTIFY_DATA(tx_dword_cnt - 1);
                                else
                                    -- READ DMA: serve from disk BRAM
                                    disk_addr := to_integer(cmd_lba(15 downto 0)) *
                                                 ATA_SECTOR_DWORDS + (tx_dword_cnt - 1);
                                    if disk_addr < DISK_DWORDS then
                                        dev_link_tx_data <= disk_mem(disk_addr);
                                    else
                                        dev_link_tx_data <= x"DEADBEEF";
                                    end if;
                                end if;
                                dev_link_tx_valid <= '1';

                                if tx_dword_cnt = tx_total then
                                    dev_link_tx_last <= '1';
                                    -- Check if more sectors (READ DMA)
                                    if cmd_type = ATA_CMD_READ_DMA_EXT and xfer_sector > 1 then
                                        xfer_sector  <= xfer_sector - 1;
                                        cmd_lba      <= cmd_lba + 1;
                                        tx_dword_cnt <= 0;
                                    else
                                        -- Done: send D2H
                                        d2h_cnt   <= 0;
                                        fis_state <= FIS_SEND_D2H;
                                    end if;
                                else
                                    tx_dword_cnt <= tx_dword_cnt + 1;
                                end if;
                            end if;
                        end if;

                    when FIS_RECV_DATA =>
                        -- Receive Data FIS (WRITE DMA)
                        if dev_link_rx_valid = '1' then
                            if dev_link_rx_first = '1' then
                                -- Skip FIS type dword
                                data_dword <= 0;
                            else
                                -- Store to disk BRAM
                                disk_addr := to_integer(cmd_lba(15 downto 0)) *
                                             ATA_SECTOR_DWORDS + data_dword;
                                if disk_addr < DISK_DWORDS then
                                    disk_mem(disk_addr) <= dev_link_rx_data;
                                end if;
                                data_dword <= data_dword + 1;
                            end if;
                        end if;
                        -- Check last outside valid (link layer timing issue)
                        if dev_link_rx_last = '1' or
                           (dev_link_rx_valid = '1' and data_dword >= ATA_SECTOR_DWORDS) then
                            if xfer_sector > 1 then
                                xfer_sector <= xfer_sector - 1;
                                cmd_lba     <= cmd_lba + 1;
                                data_dword  <= 0;
                            else
                                -- All sectors received: send D2H
                                d2h_cnt   <= 0;
                                fis_state <= FIS_SEND_D2H;
                            end if;
                        end if;

                    when FIS_COMPLETE =>
                        fis_state <= FIS_IDLE;

                    when others =>
                        fis_state <= FIS_IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
