-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_cmd_exec.vhd
-- Standard: VHDL-2008
-- Command execution FSM for SATA transport layer
-- Coordinates FIS TX/RX for command execution

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity sata_cmd_exec is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Link status
        link_ready      : in  std_logic;

        -- Command interface (from AHCI port engine)
        cmd_start       : in  std_logic;
        cmd_type        : in  std_logic_vector(7 downto 0);  -- ATA command
        cmd_lba         : in  std_logic_vector(47 downto 0);
        cmd_count       : in  std_logic_vector(15 downto 0);
        cmd_features    : in  std_logic_vector(15 downto 0);
        cmd_device      : in  std_logic_vector(7 downto 0);
        cmd_control     : in  std_logic_vector(7 downto 0);
        cmd_is_write    : in  std_logic;         -- Write direction
        cmd_busy        : out std_logic;
        cmd_done        : out std_logic;
        cmd_error       : out std_logic;

        -- FIS TX/RX interface
        fis_tx_cmd_valid: out std_logic;
        fis_tx_cmd_ready: in  std_logic;
        fis_tx_h2d      : out fis_reg_h2d_t;

        fis_rx_d2h_valid: in  std_logic;
        fis_rx_d2h      : in  fis_reg_d2h_t;

        fis_rx_pio_valid: in  std_logic;
        fis_rx_pio      : in  fis_pio_setup_t;

        fis_rx_dma_act  : in  std_logic;

        -- Data interface (bidirectional)
        data_tx_valid   : out std_logic;
        data_tx_data    : out std_logic_vector(31 downto 0);
        data_tx_last    : out std_logic;
        data_tx_ready   : in  std_logic;

        data_rx_valid   : in  std_logic;
        data_rx_data    : in  std_logic_vector(31 downto 0);
        data_rx_first   : in  std_logic;
        data_rx_last    : in  std_logic;
        data_rx_ready   : out std_logic;

        -- DMA interface (to AHCI DMA engine)
        dma_read_req    : out std_logic;         -- Request data from memory
        dma_read_data   : in  std_logic_vector(31 downto 0);
        dma_read_valid  : in  std_logic;
        dma_read_last   : in  std_logic;
        dma_read_ready  : out std_logic;

        dma_write_req   : out std_logic;         -- Request to write to memory
        dma_write_data  : out std_logic_vector(31 downto 0);
        dma_write_valid : out std_logic;
        dma_write_last  : out std_logic;
        dma_write_ready : in  std_logic;

        -- Status output
        status_reg      : out std_logic_vector(7 downto 0);
        error_reg       : out std_logic_vector(7 downto 0)
    );
end entity sata_cmd_exec;

architecture rtl of sata_cmd_exec is

    -- Command execution state machine
    type cmd_state_t is (
        CMD_IDLE,
        CMD_SEND_H2D,
        CMD_WAIT_ACK,
        CMD_WAIT_DMA_ACT,
        CMD_TX_DATA,
        CMD_RX_DATA,
        CMD_WAIT_D2H,
        CMD_PIO_TX_DATA,
        CMD_PIO_RX_DATA,
        CMD_COMPLETE,
        CMD_ST_ERROR
    );
    signal cmd_state : cmd_state_t := CMD_IDLE;

    -- H2D FIS registers
    signal h2d_fis_r : fis_reg_h2d_t := FIS_REG_H2D_INIT;

    -- Status registers
    signal status_r   : std_logic_vector(7 downto 0) := ATA_STATUS_INIT;
    signal error_r    : std_logic_vector(7 downto 0) := x"00";
    signal cmd_busy_r : std_logic := '0';
    signal cmd_done_r : std_logic := '0';
    signal cmd_error_r: std_logic := '0';

    -- Command classification
    signal is_dma_cmd    : std_logic := '0';
    signal is_pio_cmd    : std_logic := '0';
    signal is_no_data    : std_logic := '0';
    signal data_direction: std_logic := '0';  -- 0=read (device to host), 1=write

    -- Data transfer counters
    signal data_dword_cnt : unsigned(15 downto 0) := (others => '0');
    signal sector_cnt     : unsigned(16 downto 0) := (others => '0');  -- 17-bit to hold 65536
    signal dwords_per_sector : unsigned(15 downto 0) := to_unsigned(ATA_SECTOR_DWORDS, 16);

    -- TX FIS control
    signal fis_tx_cmd_valid_r : std_logic := '0';

    -- Data path registers
    signal data_tx_valid_r : std_logic := '0';
    signal data_tx_data_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal data_tx_last_r  : std_logic := '0';
    signal data_rx_ready_r : std_logic := '0';

    -- DMA control
    signal dma_read_req_r   : std_logic := '0';
    signal dma_read_ready_r : std_logic := '0';
    signal dma_write_req_r  : std_logic := '0';
    signal dma_write_valid_r: std_logic := '0';
    signal dma_write_data_r : std_logic_vector(31 downto 0) := (others => '0');
    signal dma_write_last_r : std_logic := '0';

begin

    -- Output assignments
    cmd_busy     <= cmd_busy_r;
    cmd_done     <= cmd_done_r;
    cmd_error    <= cmd_error_r;
    status_reg   <= status_r;
    error_reg    <= error_r;

    fis_tx_cmd_valid <= fis_tx_cmd_valid_r;
    fis_tx_h2d       <= h2d_fis_r;

    data_tx_valid    <= data_tx_valid_r;
    data_tx_data     <= data_tx_data_r;
    data_tx_last     <= data_tx_last_r;
    data_rx_ready    <= data_rx_ready_r;

    dma_read_req     <= dma_read_req_r;
    dma_read_ready   <= dma_read_ready_r;
    dma_write_req    <= dma_write_req_r;
    dma_write_valid  <= dma_write_valid_r;
    dma_write_data   <= dma_write_data_r;
    dma_write_last   <= dma_write_last_r;

    -- Command classification
    process(cmd_type)
    begin
        is_dma_cmd <= '0';
        is_pio_cmd <= '0';
        is_no_data <= '0';

        case cmd_type is
            when ATA_CMD_READ_DMA_EXT | ATA_CMD_WRITE_DMA_EXT =>
                is_dma_cmd <= '1';

            when ATA_CMD_IDENTIFY_DEVICE =>
                is_pio_cmd <= '1';

            when ATA_CMD_FLUSH_CACHE_EXT | ATA_CMD_SET_FEATURES =>
                is_no_data <= '1';

            when others =>
                is_no_data <= '1';
        end case;
    end process;

    -- Main state machine
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                cmd_state        <= CMD_IDLE;
                cmd_busy_r       <= '0';
                cmd_done_r       <= '0';
                cmd_error_r      <= '0';
                status_r         <= ATA_STATUS_INIT;
                error_r          <= x"00";
                fis_tx_cmd_valid_r <= '0';
                data_tx_valid_r  <= '0';
                data_tx_last_r   <= '0';
                data_rx_ready_r  <= '0';
                dma_read_req_r   <= '0';
                dma_read_ready_r <= '0';
                dma_write_req_r  <= '0';
                dma_write_valid_r<= '0';
                dma_write_last_r <= '0';
                data_dword_cnt   <= (others => '0');
                sector_cnt       <= (others => '0');
            elsif link_ready = '1' then

                -- Default: clear single-cycle signals
                cmd_done_r       <= '0';
                cmd_error_r      <= '0';
                dma_write_last_r <= '0';

                case cmd_state is
                    when CMD_IDLE =>
                        cmd_busy_r <= '0';
                        fis_tx_cmd_valid_r <= '0';

                        if cmd_start = '1' then
                            cmd_busy_r <= '1';
                            cmd_done_r <= '0';
                            cmd_error_r <= '0';

                            -- Build H2D Register FIS
                            h2d_fis_r.fis_type    <= FIS_TYPE_REG_H2D;
                            h2d_fis_r.pm_port     <= (others => '0');
                            h2d_fis_r.c           <= '1';  -- Command
                            h2d_fis_r.command     <= cmd_type;
                            h2d_fis_r.features_lo <= cmd_features(7 downto 0);
                            h2d_fis_r.features_hi <= cmd_features(15 downto 8);
                            h2d_fis_r.lba_lo      <= cmd_lba(23 downto 0);
                            h2d_fis_r.lba_hi      <= cmd_lba(47 downto 24);
                            h2d_fis_r.device      <= cmd_device;
                            h2d_fis_r.count       <= cmd_count;
                            h2d_fis_r.control     <= cmd_control;

                            -- Setup data direction and count
                            data_direction <= cmd_is_write;
                            sector_cnt <= resize(unsigned(cmd_count), 17);
                            if cmd_count = x"0000" then
                                sector_cnt <= to_unsigned(ATA_MAX_SECTOR_COUNT, 17);  -- 0 means max
                            end if;
                            data_dword_cnt <= (others => '0');

                            cmd_state <= CMD_SEND_H2D;
                        end if;

                    when CMD_SEND_H2D =>
                        -- Send Register H2D FIS
                        fis_tx_cmd_valid_r <= '1';
                        if fis_tx_cmd_ready = '1' then
                            fis_tx_cmd_valid_r <= '0';
                            cmd_state <= CMD_WAIT_ACK;
                        end if;

                    when CMD_WAIT_ACK =>
                        -- Wait for command acknowledgment
                        -- For DMA commands, wait for DMA Activate
                        -- For PIO commands, wait for PIO Setup or D2H
                        -- For non-data, wait for D2H

                        if fis_rx_d2h_valid = '1' then
                            -- Register D2H received - command complete or error
                            status_r <= fis_rx_d2h.status;
                            error_r  <= fis_rx_d2h.error;

                            if fis_rx_d2h.status(ATA_STATUS_ERR) = '1' then
                                cmd_error_r <= '1';
                                cmd_state <= CMD_ST_ERROR;
                            else
                                cmd_state <= CMD_COMPLETE;
                            end if;

                        elsif fis_rx_dma_act = '1' and is_dma_cmd = '1' then
                            -- DMA Activate received
                            if data_direction = '1' then
                                -- Write command - send data to device
                                dma_read_req_r <= '1';
                                cmd_state <= CMD_TX_DATA;
                            else
                                -- Read command - receive data from device
                                dma_write_req_r <= '1';
                                data_rx_ready_r <= '1';
                                cmd_state <= CMD_RX_DATA;
                            end if;

                        elsif fis_rx_pio_valid = '1' and is_pio_cmd = '1' then
                            -- PIO Setup received
                            status_r <= fis_rx_pio.status;
                            error_r  <= fis_rx_pio.error;

                            if fis_rx_pio.d = '1' then
                                -- Device to host - receive data
                                dma_write_req_r <= '1';
                                data_rx_ready_r <= '1';
                                cmd_state <= CMD_PIO_RX_DATA;
                            else
                                -- Host to device - send data
                                dma_read_req_r <= '1';
                                cmd_state <= CMD_PIO_TX_DATA;
                            end if;
                        end if;

                    when CMD_TX_DATA =>
                        -- Transmit data (DMA write to device)
                        dma_read_ready_r <= data_tx_ready;

                        if dma_read_valid = '1' and data_tx_ready = '1' then
                            data_tx_data_r  <= dma_read_data;
                            data_tx_valid_r <= '1';
                            data_dword_cnt  <= data_dword_cnt + 1;

                            if dma_read_last = '1' then
                                data_tx_last_r <= '1';
                                dma_read_req_r <= '0';
                                dma_read_ready_r <= '0';
                                cmd_state <= CMD_WAIT_D2H;
                            else
                                data_tx_last_r <= '0';
                            end if;
                        else
                            data_tx_valid_r <= '0';
                        end if;

                    when CMD_RX_DATA =>
                        -- Receive data (DMA read from device)
                        data_rx_ready_r <= dma_write_ready;

                        if data_rx_valid = '1' and dma_write_ready = '1' then
                            dma_write_data_r  <= data_rx_data;
                            dma_write_valid_r <= '1';
                            data_dword_cnt    <= data_dword_cnt + 1;

                            if data_rx_last = '1' then
                                dma_write_last_r <= '1';
                                dma_write_req_r  <= '0';
                                data_rx_ready_r  <= '0';
                                cmd_state <= CMD_WAIT_D2H;
                            else
                                dma_write_last_r <= '0';
                            end if;
                        else
                            dma_write_valid_r <= '0';
                        end if;

                    when CMD_PIO_TX_DATA =>
                        -- Transmit PIO data (IDENTIFY response, etc.)
                        dma_read_ready_r <= data_tx_ready;

                        if dma_read_valid = '1' and data_tx_ready = '1' then
                            data_tx_data_r  <= dma_read_data;
                            data_tx_valid_r <= '1';
                            data_dword_cnt  <= data_dword_cnt + 1;

                            if dma_read_last = '1' then
                                data_tx_last_r <= '1';
                                dma_read_req_r <= '0';
                                dma_read_ready_r <= '0';
                                cmd_state <= CMD_WAIT_D2H;
                            end if;
                        else
                            data_tx_valid_r <= '0';
                        end if;

                    when CMD_PIO_RX_DATA =>
                        -- Receive PIO data
                        data_rx_ready_r <= dma_write_ready;

                        if data_rx_valid = '1' and dma_write_ready = '1' then
                            dma_write_data_r  <= data_rx_data;
                            dma_write_valid_r <= '1';
                            data_dword_cnt    <= data_dword_cnt + 1;

                            if data_rx_last = '1' then
                                dma_write_last_r <= '1';
                                dma_write_req_r  <= '0';
                                data_rx_ready_r  <= '0';
                                cmd_state <= CMD_WAIT_D2H;
                            end if;
                        else
                            dma_write_valid_r <= '0';
                        end if;

                    when CMD_WAIT_D2H =>
                        -- Wait for final D2H Register FIS
                        data_tx_valid_r <= '0';
                        dma_write_valid_r <= '0';

                        if fis_rx_d2h_valid = '1' then
                            status_r <= fis_rx_d2h.status;
                            error_r  <= fis_rx_d2h.error;

                            if fis_rx_d2h.status(ATA_STATUS_ERR) = '1' then
                                cmd_error_r <= '1';
                                cmd_state <= CMD_ST_ERROR;
                            else
                                cmd_state <= CMD_COMPLETE;
                            end if;
                        end if;

                    when CMD_COMPLETE =>
                        -- Command completed successfully
                        cmd_done_r <= '1';
                        cmd_busy_r <= '0';
                        cmd_state <= CMD_IDLE;

                    when CMD_ST_ERROR =>
                        -- Command failed
                        cmd_done_r <= '1';
                        cmd_error_r <= '1';
                        cmd_busy_r <= '0';
                        cmd_state <= CMD_IDLE;

                    when others =>
                        cmd_state <= CMD_IDLE;
                end case;

            else
                -- Link not ready
                cmd_state <= CMD_IDLE;
                fis_tx_cmd_valid_r <= '0';
            end if;
        end if;
    end process;

end architecture rtl;
