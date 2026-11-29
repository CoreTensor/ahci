-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_fis_txrx.vhd
-- Standard: VHDL-2008
-- FIS encoder/decoder for SATA transport layer
-- Handles Register H2D/D2H, PIO Setup, Data, DMA Setup, Set Device Bits

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity sata_fis_txrx is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Link layer TX interface
        link_tx_data    : out std_logic_vector(31 downto 0);
        link_tx_valid   : out std_logic;
        link_tx_first   : out std_logic;
        link_tx_last    : out std_logic;
        link_tx_ready   : in  std_logic;

        -- Link layer RX interface
        link_rx_data    : in  std_logic_vector(31 downto 0);
        link_rx_valid   : in  std_logic;
        link_rx_first   : in  std_logic;
        link_rx_last    : in  std_logic;
        link_rx_ready   : out std_logic;

        -- Command interface (for Register H2D FIS TX)
        cmd_valid       : in  std_logic;
        cmd_ready       : out std_logic;
        cmd_h2d_fis     : in  fis_reg_h2d_t;

        -- Data TX interface
        data_tx_valid   : in  std_logic;
        data_tx_data    : in  std_logic_vector(31 downto 0);
        data_tx_last    : in  std_logic;
        data_tx_ready   : out std_logic;

        -- Data RX interface
        data_rx_valid   : out std_logic;
        data_rx_data    : out std_logic_vector(31 downto 0);
        data_rx_first   : out std_logic;
        data_rx_last    : out std_logic;
        data_rx_ready   : in  std_logic;

        -- Received FIS notifications
        rx_fis_type     : out std_logic_vector(7 downto 0);
        rx_fis_valid    : out std_logic;

        -- Register D2H FIS received
        rx_d2h_valid    : out std_logic;
        rx_d2h_fis      : out fis_reg_d2h_t;

        -- PIO Setup FIS received
        rx_pio_valid    : out std_logic;
        rx_pio_fis      : out fis_pio_setup_t;

        -- Set Device Bits FIS received
        rx_sdb_valid    : out std_logic;
        rx_sdb_fis      : out fis_dev_bits_t;

        -- DMA Activate received
        rx_dma_act      : out std_logic;

        -- Status
        tx_busy         : out std_logic;
        rx_busy         : out std_logic;
        fis_error       : out std_logic;

        -- Raw FIS output (non-data FIS dwords for FIS writer)
        raw_fis_data    : out std_logic_vector(31 downto 0);
        raw_fis_valid   : out std_logic;
        raw_fis_first   : out std_logic;
        raw_fis_last    : out std_logic
    );
end entity sata_fis_txrx;

architecture rtl of sata_fis_txrx is

    -- TX state machine
    type tx_state_t is (
        TX_IDLE,
        TX_H2D_CMD,
        TX_DATA_FIS,
        TX_WAIT_DONE
    );
    signal tx_state : tx_state_t := TX_IDLE;

    -- RX state machine
    type rx_state_t is (
        RX_ST_IDLE,
        RX_ST_FIS_TYPE,
        RX_ST_D2H,
        RX_ST_D2H_PARSE,     -- Parse D2H after all dwords stored
        RX_ST_PIO,
        RX_ST_PIO_PARSE,     -- Parse PIO after all dwords stored
        RX_ST_SDB,
        RX_ST_SDB_PARSE,     -- Parse SDB after all dwords stored
        RX_ST_DATA,
        RX_ST_DMA_ACT,
        RX_ST_DMA_SETUP,
        RX_ST_BIST,
        RX_ST_UNKNOWN
    );
    signal rx_state : rx_state_t := RX_ST_IDLE;

    -- TX registers
    signal tx_dword_cnt : natural range 0 to 7 := 0;
    signal tx_h2d_buf   : std_logic_vector(159 downto 0) := (others => '0');
    signal cmd_ready_r  : std_logic := '0';
    signal data_tx_ready_r : std_logic := '0';

    -- TX output registers
    signal link_tx_data_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal link_tx_valid_r : std_logic := '0';
    signal link_tx_first_r : std_logic := '0';
    signal link_tx_last_r  : std_logic := '0';

    -- RX registers
    signal rx_dword_cnt : natural range 0 to 2047 := 0;
    signal rx_fis_buf   : std_logic_vector(159 downto 0) := (others => '0');
    signal rx_fis_type_r: std_logic_vector(7 downto 0) := (others => '0');
    signal link_rx_ready_r : std_logic := '0';

    -- RX output registers
    signal rx_d2h_valid_r  : std_logic := '0';
    signal rx_d2h_fis_r    : fis_reg_d2h_t := FIS_REG_D2H_INIT;
    signal rx_pio_valid_r  : std_logic := '0';
    signal rx_pio_fis_r    : fis_pio_setup_t := FIS_PIO_SETUP_INIT;
    signal rx_sdb_valid_r  : std_logic := '0';
    signal rx_sdb_fis_r    : fis_dev_bits_t := FIS_DEV_BITS_INIT;
    signal rx_dma_act_r    : std_logic := '0';
    signal rx_fis_valid_r  : std_logic := '0';
    signal fis_error_r     : std_logic := '0';

    -- Data RX registers
    signal data_rx_valid_r : std_logic := '0';
    signal data_rx_data_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal data_rx_first_r : std_logic := '0';
    signal data_rx_last_r  : std_logic := '0';

    -- Raw FIS output registers (non-data FIS for FIS writer)
    signal raw_fis_data_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal raw_fis_valid_r : std_logic := '0';
    signal raw_fis_first_r : std_logic := '0';
    signal raw_fis_last_r  : std_logic := '0';
    signal is_data_fis     : std_logic := '0';

begin

    -- Output assignments
    cmd_ready      <= cmd_ready_r;
    data_tx_ready  <= data_tx_ready_r;

    link_tx_data   <= link_tx_data_r;
    link_tx_valid  <= link_tx_valid_r;
    link_tx_first  <= link_tx_first_r;
    link_tx_last   <= link_tx_last_r;

    link_rx_ready  <= link_rx_ready_r;

    rx_fis_type    <= rx_fis_type_r;
    rx_fis_valid   <= rx_fis_valid_r;
    rx_d2h_valid   <= rx_d2h_valid_r;
    rx_d2h_fis     <= rx_d2h_fis_r;
    rx_pio_valid   <= rx_pio_valid_r;
    rx_pio_fis     <= rx_pio_fis_r;
    rx_sdb_valid   <= rx_sdb_valid_r;
    rx_sdb_fis     <= rx_sdb_fis_r;
    rx_dma_act     <= rx_dma_act_r;

    data_rx_valid  <= data_rx_valid_r;
    data_rx_data   <= data_rx_data_r;
    data_rx_first  <= data_rx_first_r;
    data_rx_last   <= data_rx_last_r;

    tx_busy        <= '1' when tx_state /= TX_IDLE else '0';
    rx_busy        <= '1' when rx_state /= RX_ST_IDLE else '0';
    fis_error      <= fis_error_r;

    raw_fis_data   <= raw_fis_data_r;
    raw_fis_valid  <= raw_fis_valid_r;
    raw_fis_first  <= raw_fis_first_r;
    raw_fis_last   <= raw_fis_last_r;

    -- TX state machine
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                tx_state       <= TX_IDLE;
                tx_dword_cnt   <= 0;
                cmd_ready_r    <= '0';
                data_tx_ready_r<= '0';
                link_tx_valid_r<= '0';
                link_tx_first_r<= '0';
                link_tx_last_r <= '0';
            else
                -- Default: clear single-cycle signals
                link_tx_first_r <= '0';
                link_tx_last_r  <= '0';

                case tx_state is
                    when TX_IDLE =>
                        cmd_ready_r     <= '1';
                        data_tx_ready_r <= '0';
                        link_tx_valid_r <= '0';

                        if cmd_valid = '1' then
                            -- Start Register H2D FIS transmission
                            cmd_ready_r <= '0';
                            tx_h2d_buf  <= fis_h2d_to_dwords(cmd_h2d_fis);
                            tx_dword_cnt <= 0;
                            tx_state    <= TX_H2D_CMD;
                        elsif data_tx_valid = '1' then
                            -- Start Data FIS transmission
                            data_tx_ready_r <= '0';
                            tx_dword_cnt <= 0;
                            tx_state    <= TX_DATA_FIS;
                        end if;

                    when TX_H2D_CMD =>
                        -- Send Register H2D FIS (5 dwords)
                        if link_tx_ready = '1' then
                            case tx_dword_cnt is
                                when 0 =>
                                    link_tx_data_r <= tx_h2d_buf(31 downto 0);
                                    link_tx_first_r <= '1';
                                    link_tx_valid_r <= '1';
                                    tx_dword_cnt <= 1;

                                when 1 =>
                                    link_tx_data_r <= tx_h2d_buf(63 downto 32);
                                    link_tx_valid_r <= '1';
                                    tx_dword_cnt <= 2;

                                when 2 =>
                                    link_tx_data_r <= tx_h2d_buf(95 downto 64);
                                    link_tx_valid_r <= '1';
                                    tx_dword_cnt <= 3;

                                when 3 =>
                                    link_tx_data_r <= tx_h2d_buf(127 downto 96);
                                    link_tx_valid_r <= '1';
                                    tx_dword_cnt <= 4;

                                when 4 =>
                                    link_tx_data_r <= tx_h2d_buf(159 downto 128);
                                    link_tx_last_r <= '1';
                                    link_tx_valid_r <= '1';
                                    tx_dword_cnt <= 0;
                                    tx_state <= TX_WAIT_DONE;

                                when others =>
                                    tx_dword_cnt <= 0;
                            end case;
                        end if;

                    when TX_DATA_FIS =>
                        -- Send Data FIS (type + data dwords)
                        if link_tx_ready = '1' then
                            if tx_dword_cnt = 0 then
                                -- First dword: FIS type
                                link_tx_data_r <= x"000000" & FIS_TYPE_DATA;
                                link_tx_first_r <= '1';
                                link_tx_valid_r <= '1';
                                tx_dword_cnt <= 1;
                                data_tx_ready_r <= '1';
                            elsif data_tx_valid = '1' then
                                -- Data dwords
                                link_tx_data_r <= data_tx_data;
                                link_tx_valid_r <= '1';
                                tx_dword_cnt <= tx_dword_cnt + 1;

                                if data_tx_last = '1' then
                                    link_tx_last_r <= '1';
                                    data_tx_ready_r <= '0';
                                    tx_state <= TX_WAIT_DONE;
                                end if;
                            else
                                -- No data available, hold
                                link_tx_valid_r <= '0';
                            end if;
                        end if;

                    when TX_WAIT_DONE =>
                        -- Wait for link layer to complete
                        link_tx_valid_r <= '0';
                        tx_state <= TX_IDLE;

                    when others =>
                        tx_state <= TX_IDLE;
                end case;
            end if;
        end if;
    end process;

    -- RX state machine
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rx_state        <= RX_ST_IDLE;
                rx_dword_cnt    <= 0;
                link_rx_ready_r <= '0';
                rx_d2h_valid_r  <= '0';
                rx_pio_valid_r  <= '0';
                rx_sdb_valid_r  <= '0';
                rx_dma_act_r    <= '0';
                rx_fis_valid_r  <= '0';
                fis_error_r     <= '0';
                data_rx_valid_r <= '0';
                data_rx_first_r <= '0';
                data_rx_last_r  <= '0';
                raw_fis_valid_r <= '0';
                raw_fis_first_r <= '0';
                raw_fis_last_r  <= '0';
                is_data_fis     <= '0';
            else
                -- Default: clear single-cycle signals
                rx_d2h_valid_r  <= '0';
                rx_pio_valid_r  <= '0';
                rx_sdb_valid_r  <= '0';
                rx_dma_act_r    <= '0';
                rx_fis_valid_r  <= '0';
                fis_error_r     <= '0';
                data_rx_valid_r <= '0';
                data_rx_first_r <= '0';
                data_rx_last_r  <= '0';
                raw_fis_valid_r <= '0';
                raw_fis_first_r <= '0';
                raw_fis_last_r  <= '0';

                case rx_state is
                    when RX_ST_IDLE =>
                        link_rx_ready_r <= '1';
                        rx_dword_cnt <= 0;
                        is_data_fis <= '0';

                        if link_rx_valid = '1' and link_rx_first = '1' then
                            -- First dword contains FIS type
                            rx_fis_type_r <= link_rx_data(7 downto 0);
                            rx_fis_buf(31 downto 0) <= link_rx_data;
                            rx_dword_cnt <= 1;
                            rx_fis_valid_r <= '1';

                            -- Forward non-data FIS to raw FIS output
                            if link_rx_data(7 downto 0) /= FIS_TYPE_DATA then
                                raw_fis_data_r  <= link_rx_data;
                                raw_fis_valid_r <= '1';
                                raw_fis_first_r <= '1';
                                is_data_fis <= '0';
                            else
                                is_data_fis <= '1';
                            end if;

                            case link_rx_data(7 downto 0) is
                                when FIS_TYPE_REG_D2H =>
                                    rx_state <= RX_ST_D2H;

                                when FIS_TYPE_PIO_SETUP =>
                                    rx_state <= RX_ST_PIO;

                                when FIS_TYPE_DEV_BITS =>
                                    rx_state <= RX_ST_SDB;

                                when FIS_TYPE_DATA =>
                                    rx_state <= RX_ST_DATA;

                                when FIS_TYPE_DMA_ACT =>
                                    -- DMA Activate is 1 dword: first+last
                                    raw_fis_last_r <= '1';
                                    rx_state <= RX_ST_DMA_ACT;

                                when FIS_TYPE_DMA_SETUP =>
                                    rx_state <= RX_ST_DMA_SETUP;

                                when FIS_TYPE_BIST_ACT =>
                                    rx_state <= RX_ST_BIST;

                                when others =>
                                    rx_state <= RX_ST_UNKNOWN;
                            end case;
                        end if;

                    when RX_ST_D2H =>
                        -- Receive Register D2H FIS (5 dwords total)
                        link_rx_ready_r <= '1';
                        if link_rx_valid = '1' then
                            rx_fis_buf(rx_dword_cnt * 32 + 31 downto rx_dword_cnt * 32) <= link_rx_data;
                            rx_dword_cnt <= rx_dword_cnt + 1;

                            -- Forward to raw FIS output
                            raw_fis_data_r  <= link_rx_data;
                            raw_fis_valid_r <= '1';

                            if link_rx_last = '1' or rx_dword_cnt >= FIS_SIZE_REG_D2H - 1 then
                                raw_fis_last_r <= '1';
                                -- Transition to parse state (allows buffer update to take effect)
                                rx_state <= RX_ST_D2H_PARSE;
                            end if;
                        end if;

                    when RX_ST_D2H_PARSE =>
                        -- Parse complete D2H FIS (buffer now stable)
                        rx_d2h_fis_r <= dwords_to_fis_d2h(rx_fis_buf(159 downto 0));
                        rx_d2h_valid_r <= '1';
                        rx_state <= RX_ST_IDLE;

                    when RX_ST_PIO =>
                        -- Receive PIO Setup FIS (5 dwords)
                        link_rx_ready_r <= '1';
                        if link_rx_valid = '1' then
                            rx_fis_buf(rx_dword_cnt * 32 + 31 downto rx_dword_cnt * 32) <= link_rx_data;
                            rx_dword_cnt <= rx_dword_cnt + 1;

                            -- Forward to raw FIS output
                            raw_fis_data_r  <= link_rx_data;
                            raw_fis_valid_r <= '1';

                            if link_rx_last = '1' or rx_dword_cnt >= FIS_SIZE_PIO_SETUP - 1 then
                                raw_fis_last_r <= '1';
                                -- Transition to parse state
                                rx_state <= RX_ST_PIO_PARSE;
                            end if;
                        end if;

                    when RX_ST_PIO_PARSE =>
                        -- Parse PIO Setup FIS (buffer now stable)
                        rx_pio_fis_r.fis_type <= rx_fis_buf(7 downto 0);
                        rx_pio_fis_r.pm_port  <= rx_fis_buf(11 downto 8);
                        rx_pio_fis_r.d        <= rx_fis_buf(13);
                        rx_pio_fis_r.i        <= rx_fis_buf(14);
                        rx_pio_fis_r.status   <= rx_fis_buf(23 downto 16);
                        rx_pio_fis_r.error    <= rx_fis_buf(31 downto 24);
                        rx_pio_fis_r.lba_lo   <= rx_fis_buf(55 downto 32);
                        rx_pio_fis_r.device   <= rx_fis_buf(63 downto 56);
                        rx_pio_fis_r.lba_hi   <= rx_fis_buf(87 downto 64);
                        rx_pio_fis_r.count    <= rx_fis_buf(111 downto 96);
                        rx_pio_fis_r.e_status <= rx_fis_buf(127 downto 120);
                        rx_pio_fis_r.transfer_cnt <= rx_fis_buf(143 downto 128);
                        rx_pio_valid_r <= '1';
                        rx_state <= RX_ST_IDLE;

                    when RX_ST_SDB =>
                        -- Receive Set Device Bits FIS (2 dwords)
                        link_rx_ready_r <= '1';
                        if link_rx_valid = '1' then
                            rx_fis_buf(rx_dword_cnt * 32 + 31 downto rx_dword_cnt * 32) <= link_rx_data;
                            rx_dword_cnt <= rx_dword_cnt + 1;

                            -- Forward to raw FIS output
                            raw_fis_data_r  <= link_rx_data;
                            raw_fis_valid_r <= '1';

                            if link_rx_last = '1' or rx_dword_cnt >= FIS_SIZE_DEV_BITS - 1 then
                                raw_fis_last_r <= '1';
                                -- Transition to parse state
                                rx_state <= RX_ST_SDB_PARSE;
                            end if;
                        end if;

                    when RX_ST_SDB_PARSE =>
                        -- Parse SDB FIS (buffer now stable)
                        rx_sdb_fis_r.fis_type  <= rx_fis_buf(7 downto 0);
                        rx_sdb_fis_r.pm_port   <= rx_fis_buf(11 downto 8);
                        rx_sdb_fis_r.i         <= rx_fis_buf(14);
                        rx_sdb_fis_r.n         <= rx_fis_buf(15);
                        rx_sdb_fis_r.status_lo <= rx_fis_buf(18 downto 16);
                        rx_sdb_fis_r.status_hi <= rx_fis_buf(22 downto 20);
                        rx_sdb_fis_r.error     <= rx_fis_buf(31 downto 24);
                        rx_sdb_fis_r.protocol  <= rx_fis_buf(63 downto 32);
                        rx_sdb_valid_r <= '1';
                        rx_state <= RX_ST_IDLE;

                    when RX_ST_DATA =>
                        -- Receive Data FIS (variable length)
                        link_rx_ready_r <= data_rx_ready;
                        if link_rx_valid = '1' and data_rx_ready = '1' then
                            data_rx_data_r  <= link_rx_data;
                            data_rx_valid_r <= '1';
                            data_rx_first_r <= '1' when rx_dword_cnt = 1 else '0';
                            rx_dword_cnt <= rx_dword_cnt + 1;

                            if link_rx_last = '1' then
                                data_rx_last_r <= '1';
                                rx_state <= RX_ST_IDLE;
                            end if;
                        end if;

                    when RX_ST_DMA_ACT =>
                        -- DMA Activate FIS (1 dword)
                        rx_dma_act_r <= '1';
                        rx_state <= RX_ST_IDLE;

                    when RX_ST_DMA_SETUP =>
                        -- DMA Setup FIS (7 dwords) - consume and forward
                        link_rx_ready_r <= '1';
                        if link_rx_valid = '1' then
                            rx_dword_cnt <= rx_dword_cnt + 1;

                            -- Forward to raw FIS output
                            raw_fis_data_r  <= link_rx_data;
                            raw_fis_valid_r <= '1';

                            if link_rx_last = '1' or rx_dword_cnt >= FIS_SIZE_DMA_SETUP - 1 then
                                raw_fis_last_r <= '1';
                                rx_state <= RX_ST_IDLE;
                            end if;
                        end if;

                    when RX_ST_BIST =>
                        -- BIST Activate FIS (3 dwords) - consume and forward
                        link_rx_ready_r <= '1';
                        if link_rx_valid = '1' then
                            rx_dword_cnt <= rx_dword_cnt + 1;

                            -- Forward to raw FIS output
                            raw_fis_data_r  <= link_rx_data;
                            raw_fis_valid_r <= '1';

                            if link_rx_last = '1' or rx_dword_cnt >= FIS_SIZE_BIST_ACT - 1 then
                                raw_fis_last_r <= '1';
                                rx_state <= RX_ST_IDLE;
                            end if;
                        end if;

                    when RX_ST_UNKNOWN =>
                        -- Unknown FIS type - consume, forward, and report error
                        link_rx_ready_r <= '1';
                        if link_rx_valid = '1' then
                            -- Forward to raw FIS output
                            raw_fis_data_r  <= link_rx_data;
                            raw_fis_valid_r <= '1';

                            if link_rx_last = '1' then
                                raw_fis_last_r <= '1';
                                fis_error_r <= '1';
                                rx_state <= RX_ST_IDLE;
                            end if;
                        end if;

                    when others =>
                        rx_state <= RX_ST_IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
