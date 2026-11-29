-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_data_width_cvt.vhd
-- Standard: VHDL-2008
-- Bidirectional data width converter for AHCI port engine
-- Converts between 128-bit DMA data bus and 32-bit SATA data bus
-- TX path: 128-bit from PRDT -> 32-bit dwords to SATA (serialize)
-- RX path: 32-bit dwords from SATA -> 128-bit to PRDT (pack)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ahci_data_width_cvt is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- 128-bit side (to/from PRDT DMA engine)
        wide_tx_data    : in  std_logic_vector(127 downto 0);
        wide_tx_valid   : in  std_logic;
        wide_tx_last    : in  std_logic;
        wide_tx_ready   : out std_logic;

        wide_rx_data    : out std_logic_vector(127 downto 0);
        wide_rx_valid   : out std_logic;
        wide_rx_last    : out std_logic;
        wide_rx_ready   : in  std_logic;

        -- 32-bit side (to/from SATA FIS layer)
        narrow_tx_data  : out std_logic_vector(31 downto 0);
        narrow_tx_valid : out std_logic;
        narrow_tx_last  : out std_logic;
        narrow_tx_ready : in  std_logic;

        narrow_rx_data  : in  std_logic_vector(31 downto 0);
        narrow_rx_valid : in  std_logic;
        narrow_rx_first : in  std_logic;
        narrow_rx_last  : in  std_logic;
        narrow_rx_ready : out std_logic
    );
end entity ahci_data_width_cvt;

architecture rtl of ahci_data_width_cvt is

    constant NARROW_WIDTH : natural := 32;

    -- TX path: 128-bit to 32-bit serializer
    signal tx_buf       : std_logic_vector(127 downto 0) := (others => '0');
    signal tx_beat_cnt  : unsigned(1 downto 0) := (others => '0');
    signal tx_active    : std_logic := '0';
    signal tx_is_last   : std_logic := '0';
    signal tx_ready_r   : std_logic := '0';
    signal tx_data_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_valid_r   : std_logic := '0';
    signal tx_last_r    : std_logic := '0';

    -- RX path: 32-bit to 128-bit packer
    signal rx_buf       : std_logic_vector(127 downto 0) := (others => '0');
    signal rx_beat_cnt  : unsigned(1 downto 0) := (others => '0');
    signal rx_valid_r   : std_logic := '0';
    signal rx_last_r    : std_logic := '0';
    signal rx_ready_r   : std_logic := '0';

begin

    -- TX outputs
    narrow_tx_data  <= tx_data_r;
    narrow_tx_valid <= tx_valid_r;
    narrow_tx_last  <= tx_last_r;
    wide_tx_ready   <= tx_ready_r;

    -- RX outputs
    wide_rx_data    <= rx_buf;
    wide_rx_valid   <= rx_valid_r;
    wide_rx_last    <= rx_last_r;
    narrow_rx_ready <= rx_ready_r;

    -- TX path: serialize 128-bit words into 4 x 32-bit dwords
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                tx_buf       <= (others => '0');
                tx_beat_cnt  <= (others => '0');
                tx_active    <= '0';
                tx_is_last   <= '0';
                tx_ready_r   <= '0';
                tx_data_r    <= (others => '0');
                tx_valid_r   <= '0';
                tx_last_r    <= '0';
            else
                -- Default
                tx_ready_r <= '0';
                tx_last_r  <= '0';

                if tx_active = '0' then
                    -- Ready to accept new 128-bit word
                    tx_ready_r <= '1';
                    tx_valid_r <= '0';

                    if wide_tx_valid = '1' then
                        tx_buf      <= wide_tx_data;
                        tx_is_last  <= wide_tx_last;
                        tx_active   <= '1';
                        tx_beat_cnt <= (others => '0');
                        tx_ready_r  <= '0';
                        -- Output first dword immediately
                        tx_data_r   <= wide_tx_data(NARROW_WIDTH-1 downto 0);
                        tx_valid_r  <= '1';
                    end if;
                else
                    -- Serializing: output next 32-bit dword when ready
                    if narrow_tx_ready = '1' and tx_valid_r = '1' then
                        if tx_beat_cnt = 3 then
                            -- Last dword of this 128-bit word
                            tx_active  <= '0';
                            tx_valid_r <= '0';
                            if tx_is_last = '1' then
                                tx_last_r <= '1';
                            end if;
                        else
                            tx_beat_cnt <= tx_beat_cnt + 1;
                            case tx_beat_cnt is
                                when "00" =>
                                    tx_data_r <= tx_buf(2*NARROW_WIDTH-1 downto NARROW_WIDTH);
                                when "01" =>
                                    tx_data_r <= tx_buf(3*NARROW_WIDTH-1 downto 2*NARROW_WIDTH);
                                when "10" =>
                                    tx_data_r <= tx_buf(4*NARROW_WIDTH-1 downto 3*NARROW_WIDTH);
                                    if tx_is_last = '1' then
                                        tx_last_r <= '1';
                                    end if;
                                when others =>
                                    null;
                            end case;
                            tx_valid_r <= '1';
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- RX path: pack 4 x 32-bit dwords into 128-bit word
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rx_buf       <= (others => '0');
                rx_beat_cnt  <= (others => '0');
                rx_valid_r   <= '0';
                rx_last_r    <= '0';
                rx_ready_r   <= '0';
            else
                -- Default: clear single-cycle outputs
                if wide_rx_ready = '1' and rx_valid_r = '1' then
                    rx_valid_r <= '0';
                    rx_last_r  <= '0';
                end if;

                -- Accept 32-bit dwords when not outputting
                rx_ready_r <= not rx_valid_r;

                if narrow_rx_valid = '1' and rx_ready_r = '1' then
                    if narrow_rx_first = '1' then
                        -- First dword of new transfer: reset and pack slot 0
                        rx_buf <= (others => '0');
                        rx_buf(NARROW_WIDTH-1 downto 0) <= narrow_rx_data;
                        if narrow_rx_last = '1' then
                            -- Single-dword transfer
                            rx_valid_r  <= '1';
                            rx_last_r   <= '1';
                            rx_beat_cnt <= (others => '0');
                        else
                            rx_beat_cnt <= "01";
                        end if;
                    else
                        -- Normal packing
                        case rx_beat_cnt is
                            when "00" =>
                                rx_buf(NARROW_WIDTH-1 downto 0) <= narrow_rx_data;
                            when "01" =>
                                rx_buf(2*NARROW_WIDTH-1 downto NARROW_WIDTH) <= narrow_rx_data;
                            when "10" =>
                                rx_buf(3*NARROW_WIDTH-1 downto 2*NARROW_WIDTH) <= narrow_rx_data;
                            when "11" =>
                                rx_buf(4*NARROW_WIDTH-1 downto 3*NARROW_WIDTH) <= narrow_rx_data;
                            when others =>
                                null;
                        end case;

                        if narrow_rx_last = '1' or rx_beat_cnt = 3 then
                            -- Output packed word
                            rx_valid_r  <= '1';
                            rx_last_r   <= narrow_rx_last;
                            rx_beat_cnt <= (others => '0');
                        else
                            rx_beat_cnt <= rx_beat_cnt + 1;
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
