-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- mock_sata_device.vhd
-- Standard: VHDL-2008
-- Simulation SATA device for testing AHCI HBA
-- Supports IDENTIFY DEVICE, READ DMA EXT, WRITE DMA EXT

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity mock_sata_device is
    generic (
        -- Device parameters
        G_SECTOR_SIZE     : natural := 512;      -- Bytes per sector
        G_TOTAL_SECTORS   : natural := 2048;     -- Total sectors (1MB storage)
        G_MODEL_STRING    : string  := "MOCK SATA DEVICE      ";  -- 40 chars
        G_SERIAL_STRING   : string  := "12345678901234567890";    -- 20 chars
        G_FIRMWARE_REV    : string  := "1.0     "                 -- 8 chars
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Device control
        device_enable   : in  std_logic;
        device_present  : out std_logic;        -- Device is present

        -- FIS interface from PHY
        rx_fis_data     : in  std_logic_vector(31 downto 0);
        rx_fis_valid    : in  std_logic;
        rx_fis_sof      : in  std_logic;        -- Start of FIS
        rx_fis_eof      : in  std_logic;        -- End of FIS
        rx_fis_ready    : out std_logic;

        -- FIS interface to PHY
        tx_fis_data     : out std_logic_vector(31 downto 0);
        tx_fis_valid    : out std_logic;
        tx_fis_sof      : out std_logic;
        tx_fis_eof      : out std_logic;
        tx_fis_ready    : in  std_logic;

        -- Primitive interface (direct to PHY)
        tx_primitive    : out std_logic_vector(31 downto 0);
        tx_prim_valid   : out std_logic;
        rx_primitive    : in  std_logic_vector(31 downto 0);
        rx_prim_valid   : in  std_logic
    );
end entity mock_sata_device;

architecture sim of mock_sata_device is

    -- Device state machine
    type dev_state_t is (
        DEV_IDLE,
        DEV_RX_FIS,
        DEV_PARSE_CMD,
        DEV_IDENTIFY,
        DEV_READ_DMA,
        DEV_WRITE_DMA,
        DEV_SEND_D2H,
        DEV_SEND_DATA,
        DEV_RECV_DATA,
        DEV_COMPLETE
    );
    signal dev_state : dev_state_t := DEV_IDLE;

    -- FIS receive buffer (max 5 dwords for Register H2D)
    type fis_buffer_t is array (0 to 6) of std_logic_vector(31 downto 0);
    signal fis_rx_buf : fis_buffer_t := (others => (others => '0'));
    signal fis_rx_cnt : natural range 0 to 7 := 0;

    -- Command parameters extracted from H2D FIS
    signal cmd_command   : std_logic_vector(7 downto 0) := (others => '0');
    signal cmd_lba       : std_logic_vector(47 downto 0) := (others => '0');
    signal cmd_count     : std_logic_vector(15 downto 0) := (others => '0');
    signal cmd_features  : std_logic_vector(15 downto 0) := (others => '0');
    signal cmd_device    : std_logic_vector(7 downto 0) := (others => '0');

    -- Data transfer state
    signal xfer_sector_cnt : natural := 0;
    signal xfer_dword_cnt  : natural := 0;
    signal current_lba     : unsigned(47 downto 0) := (others => '0');

    -- Simulated storage (simplified - just track writes for read-back)
    type storage_t is array (0 to G_TOTAL_SECTORS - 1) of
                      std_logic_vector(G_SECTOR_SIZE * 8 - 1 downto 0);
    signal storage : storage_t := (others => (others => '0'));

    -- TX FIS construction
    signal tx_fis_buf    : fis_buffer_t := (others => (others => '0'));
    signal tx_fis_cnt    : natural range 0 to 7 := 0;
    signal tx_fis_len    : natural range 0 to 7 := 0;

    -- Data TX
    signal tx_data_buf   : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_data_valid : std_logic := '0';
    signal data_fis_cnt  : natural := 0;

    -- Status register
    signal status_reg    : std_logic_vector(7 downto 0) := x"50";  -- DRDY
    signal error_reg     : std_logic_vector(7 downto 0) := x"00";

    -- Identify data (512 bytes = 256 words)
    type identify_t is array (0 to 255) of std_logic_vector(15 downto 0);
    signal identify_data : identify_t;

    -- Helper function to convert string to identify word
    function str_to_word(s : string; idx : natural) return std_logic_vector is
        variable result : std_logic_vector(15 downto 0);
        variable c1, c2 : character;
    begin
        if idx * 2 + 1 <= s'length then
            c1 := s(idx * 2 + 1);
        else
            c1 := ' ';
        end if;
        if idx * 2 + 2 <= s'length then
            c2 := s(idx * 2 + 2);
        else
            c2 := ' ';
        end if;
        -- SATA strings are byte-swapped
        result := std_logic_vector(to_unsigned(character'pos(c2), 8)) &
                  std_logic_vector(to_unsigned(character'pos(c1), 8));
        return result;
    end function;

begin

    device_present <= device_enable;

    -- Build IDENTIFY data
    process(all)
    begin
        -- Initialize to zeros
        identify_data <= (others => (others => '0'));

        -- Word 0: General configuration
        identify_data(0) <= x"0040";  -- Fixed device, ATA device

        -- Words 10-19: Serial number (20 chars)
        for i in 0 to 9 loop
            identify_data(10 + i) <= str_to_word(G_SERIAL_STRING, i);
        end loop;

        -- Words 23-26: Firmware revision (8 chars)
        for i in 0 to 3 loop
            identify_data(23 + i) <= str_to_word(G_FIRMWARE_REV, i);
        end loop;

        -- Words 27-46: Model number (40 chars)
        for i in 0 to 19 loop
            identify_data(27 + i) <= str_to_word(G_MODEL_STRING, i);
        end loop;

        -- Word 47: Max sectors per DRQ (read/write multiple)
        identify_data(47) <= x"8010";  -- 16 sectors max

        -- Word 49: Capabilities
        identify_data(49) <= x"0F00";  -- LBA supported, DMA supported

        -- Word 53: Field validity
        identify_data(53) <= x"0006";  -- Words 64-70 and 88 valid

        -- Word 60-61: Total sectors (28-bit LBA)
        identify_data(60) <= std_logic_vector(to_unsigned(G_TOTAL_SECTORS mod 65536, 16));
        identify_data(61) <= std_logic_vector(to_unsigned(G_TOTAL_SECTORS / 65536, 16));

        -- Word 63: Multiword DMA modes
        identify_data(63) <= x"0007";  -- MWDMA 0-2 supported

        -- Word 64: PIO modes supported
        identify_data(64) <= x"0003";  -- PIO modes 3,4 supported

        -- Word 80: Major version
        identify_data(80) <= x"01F0";  -- ATA/ATAPI-7,6,5,4

        -- Word 83: Command set supported
        identify_data(83) <= x"7400";  -- 48-bit LBA, FLUSH CACHE EXT

        -- Word 84: Command set supported (cont)
        identify_data(84) <= x"4000";  -- Valid

        -- Word 86: Command set enabled
        identify_data(86) <= x"7400";

        -- Word 88: Ultra DMA modes
        identify_data(88) <= x"007F";  -- UDMA 0-6 supported

        -- Words 100-103: 48-bit total sectors
        identify_data(100) <= std_logic_vector(to_unsigned(G_TOTAL_SECTORS mod 65536, 16));
        identify_data(101) <= std_logic_vector(to_unsigned((G_TOTAL_SECTORS / 65536) mod 65536, 16));
        identify_data(102) <= (others => '0');
        identify_data(103) <= (others => '0');

        -- Word 106: Physical/Logical sector size
        identify_data(106) <= x"6000";  -- 512-byte logical sectors

        -- Word 217: Nominal media rotation rate
        identify_data(217) <= x"0001";  -- Non-rotating (SSD)
    end process;

    -- Main device state machine
    process(clk)
        variable lba_low  : std_logic_vector(23 downto 0);
        variable lba_high : std_logic_vector(23 downto 0);
        variable sector_data : std_logic_vector(G_SECTOR_SIZE * 8 - 1 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dev_state      <= DEV_IDLE;
                fis_rx_cnt     <= 0;
                tx_fis_valid   <= '0';
                tx_fis_sof     <= '0';
                tx_fis_eof     <= '0';
                tx_prim_valid  <= '0';
                rx_fis_ready   <= '0';
                status_reg     <= x"50";  -- DRDY
                error_reg      <= x"00";
            elsif device_enable = '1' then

                -- Default signal states
                tx_fis_valid  <= '0';
                tx_fis_sof    <= '0';
                tx_fis_eof    <= '0';
                tx_prim_valid <= '0';
                rx_fis_ready  <= '0';

                case dev_state is
                    when DEV_IDLE =>
                        rx_fis_ready <= '1';
                        fis_rx_cnt   <= 0;
                        status_reg   <= x"50";  -- DRDY, not BSY
                        if rx_fis_valid = '1' and rx_fis_sof = '1' then
                            fis_rx_buf(0) <= rx_fis_data;
                            fis_rx_cnt    <= 1;
                            dev_state     <= DEV_RX_FIS;
                        end if;

                    when DEV_RX_FIS =>
                        rx_fis_ready <= '1';
                        if rx_fis_valid = '1' then
                            if fis_rx_cnt < 7 then
                                fis_rx_buf(fis_rx_cnt) <= rx_fis_data;
                                fis_rx_cnt <= fis_rx_cnt + 1;
                            end if;
                            if rx_fis_eof = '1' then
                                dev_state <= DEV_PARSE_CMD;
                            end if;
                        end if;

                    when DEV_PARSE_CMD =>
                        -- Parse Register H2D FIS
                        if fis_rx_buf(0)(7 downto 0) = FIS_TYPE_REG_H2D then
                            -- Extract command parameters
                            cmd_command  <= fis_rx_buf(0)(23 downto 16);
                            cmd_features <= fis_rx_buf(2)(31 downto 24) & fis_rx_buf(0)(31 downto 24);
                            cmd_device   <= fis_rx_buf(1)(31 downto 24);

                            -- Extract LBA (48-bit)
                            lba_low  := fis_rx_buf(1)(23 downto 0);
                            lba_high := fis_rx_buf(2)(23 downto 0);
                            cmd_lba <= lba_high & lba_low;
                            current_lba <= unsigned(std_logic_vector'(lba_high & lba_low));

                            -- Extract sector count
                            cmd_count <= fis_rx_buf(3)(15 downto 0);

                            -- Dispatch based on command
                            status_reg <= x"D0";  -- BSY + DRDY
                            case fis_rx_buf(0)(23 downto 16) is
                                when ATA_CMD_IDENTIFY_DEVICE =>
                                    dev_state <= DEV_IDENTIFY;

                                when ATA_CMD_READ_DMA_EXT =>
                                    xfer_sector_cnt <= to_integer(unsigned(fis_rx_buf(3)(15 downto 0)));
                                    if fis_rx_buf(3)(15 downto 0) = x"0000" then
                                        xfer_sector_cnt <= 65536;  -- 0 means 65536
                                    end if;
                                    dev_state <= DEV_READ_DMA;

                                when ATA_CMD_WRITE_DMA_EXT =>
                                    xfer_sector_cnt <= to_integer(unsigned(fis_rx_buf(3)(15 downto 0)));
                                    if fis_rx_buf(3)(15 downto 0) = x"0000" then
                                        xfer_sector_cnt <= 65536;
                                    end if;
                                    dev_state <= DEV_WRITE_DMA;

                                when others =>
                                    -- Unsupported command - abort
                                    error_reg  <= x"04";  -- ABRT
                                    status_reg <= x"51";  -- DRDY + ERR
                                    dev_state  <= DEV_SEND_D2H;
                            end case;
                        else
                            -- Unknown FIS type
                            dev_state <= DEV_IDLE;
                        end if;

                    when DEV_IDENTIFY =>
                        -- Send PIO Setup FIS (in real device) then Data FIS
                        -- Simplified: just send Data FIS with 256 words (512 bytes)
                        xfer_dword_cnt <= 0;
                        data_fis_cnt   <= 128;  -- 512 bytes = 128 dwords
                        dev_state      <= DEV_SEND_DATA;

                    when DEV_READ_DMA =>
                        -- Send DMA Activate (in real device), then Data FIS
                        -- Simplified: directly send data
                        if xfer_sector_cnt > 0 then
                            xfer_dword_cnt <= 0;
                            data_fis_cnt   <= G_SECTOR_SIZE / 4;  -- Dwords per sector
                            dev_state      <= DEV_SEND_DATA;
                        else
                            status_reg <= x"50";  -- DRDY
                            dev_state  <= DEV_SEND_D2H;
                        end if;

                    when DEV_WRITE_DMA =>
                        -- Wait for data from host
                        -- Send R_RDY primitive
                        tx_primitive  <= SATA_PRIM_R_RDY;
                        tx_prim_valid <= '1';
                        rx_fis_ready  <= '1';
                        xfer_dword_cnt <= 0;
                        data_fis_cnt  <= G_SECTOR_SIZE / 4;
                        dev_state     <= DEV_RECV_DATA;

                    when DEV_SEND_DATA =>
                        -- Send Data FIS
                        if tx_fis_ready = '1' then
                            if xfer_dword_cnt = 0 then
                                -- First dword: FIS type
                                tx_fis_data  <= x"000000" & FIS_TYPE_DATA;
                                tx_fis_valid <= '1';
                                tx_fis_sof   <= '1';
                                xfer_dword_cnt <= 1;
                            elsif xfer_dword_cnt <= data_fis_cnt then
                                -- Data dwords
                                if cmd_command = ATA_CMD_IDENTIFY_DEVICE then
                                    -- IDENTIFY data (two words per dword)
                                    tx_fis_data <= identify_data((xfer_dword_cnt - 1) * 2 + 1) &
                                                   identify_data((xfer_dword_cnt - 1) * 2);
                                else
                                    -- Read data from storage (simplified pattern)
                                    tx_fis_data <= std_logic_vector(to_unsigned(
                                        to_integer(current_lba) * 128 + xfer_dword_cnt - 1, 32));
                                end if;
                                tx_fis_valid <= '1';

                                if xfer_dword_cnt = data_fis_cnt then
                                    tx_fis_eof <= '1';
                                    -- For READ_DMA, continue with next sector or complete
                                    if cmd_command = ATA_CMD_READ_DMA_EXT then
                                        xfer_sector_cnt <= xfer_sector_cnt - 1;
                                        current_lba     <= current_lba + 1;
                                        xfer_dword_cnt  <= 0;
                                        if xfer_sector_cnt <= 1 then
                                            status_reg <= x"50";
                                            dev_state  <= DEV_SEND_D2H;
                                        end if;
                                    else
                                        -- IDENTIFY complete
                                        status_reg <= x"50";
                                        dev_state  <= DEV_SEND_D2H;
                                    end if;
                                else
                                    xfer_dword_cnt <= xfer_dword_cnt + 1;
                                end if;
                            end if;
                        end if;

                    when DEV_RECV_DATA =>
                        -- Receive Data FIS from host
                        rx_fis_ready <= '1';
                        if rx_fis_valid = '1' then
                            if rx_fis_sof = '1' then
                                -- First dword should be Data FIS type
                                xfer_dword_cnt <= 1;
                            else
                                -- Store data (simplified - just count)
                                xfer_dword_cnt <= xfer_dword_cnt + 1;

                                if rx_fis_eof = '1' then
                                    -- Sector received
                                    xfer_sector_cnt <= xfer_sector_cnt - 1;
                                    current_lba     <= current_lba + 1;

                                    if xfer_sector_cnt <= 1 then
                                        -- All sectors received
                                        tx_primitive  <= SATA_PRIM_R_OK;
                                        tx_prim_valid <= '1';
                                        status_reg    <= x"50";
                                        dev_state     <= DEV_SEND_D2H;
                                    else
                                        -- Ready for next sector
                                        tx_primitive  <= SATA_PRIM_R_OK;
                                        tx_prim_valid <= '1';
                                        xfer_dword_cnt <= 0;
                                    end if;
                                end if;
                            end if;
                        end if;

                    when DEV_SEND_D2H =>
                        -- Send Register D2H FIS (completion)
                        if tx_fis_ready = '1' then
                            case tx_fis_cnt is
                                when 0 =>
                                    -- Dword 0: Type, PM, Int, Status, Error
                                    tx_fis_data <= error_reg & status_reg &
                                                   x"40" & FIS_TYPE_REG_D2H;  -- Int=1
                                    tx_fis_sof <= '1';
                                    tx_fis_valid <= '1';
                                    tx_fis_cnt <= 1;

                                when 1 =>
                                    -- Dword 1: LBA low, Device
                                    tx_fis_data <= cmd_device & std_logic_vector(current_lba(23 downto 0));
                                    tx_fis_valid <= '1';
                                    tx_fis_cnt <= 2;

                                when 2 =>
                                    -- Dword 2: LBA high, Reserved
                                    tx_fis_data <= x"00" & std_logic_vector(current_lba(47 downto 24));
                                    tx_fis_valid <= '1';
                                    tx_fis_cnt <= 3;

                                when 3 =>
                                    -- Dword 3: Count, Reserved
                                    tx_fis_data <= x"0000" & cmd_count;
                                    tx_fis_valid <= '1';
                                    tx_fis_cnt <= 4;

                                when 4 =>
                                    -- Dword 4: Reserved
                                    tx_fis_data <= (others => '0');
                                    tx_fis_valid <= '1';
                                    tx_fis_eof <= '1';
                                    tx_fis_cnt <= 0;
                                    dev_state <= DEV_COMPLETE;

                                when others =>
                                    tx_fis_cnt <= 0;
                            end case;
                        end if;

                    when DEV_COMPLETE =>
                        -- Command complete, return to idle
                        dev_state <= DEV_IDLE;

                    when others =>
                        dev_state <= DEV_IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture sim;
