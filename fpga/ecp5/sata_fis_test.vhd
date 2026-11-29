-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_fis_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: SATA FIS Round-Trip (Phase 2)
--
-- DUT: sata_phy_if -> sata_link_layer -> sata_fis_txrx
-- Mock: sata_fpga_mock (OOB resp + device link layer + FIS responder)
--
-- Tests (4):
--   1: OOB + link up
--   2: Send H2D FIS (IDENTIFY cmd 0xEC) via cmd_valid/cmd_h2d_fis
--   3: Receive D2H FIS response (rx_d2h_valid='1', status=0x50)
--   4: Send second H2D FIS (NOP cmd 0x00) -> receive D2H
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity sata_fis_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity sata_fis_test;

architecture rtl of sata_fis_test is

    -- Reset
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- Host SATA stack signals
    signal phy_ready    : std_logic;
    signal link_up      : std_logic;
    signal oob_complete : std_logic;
    signal oob_error    : std_logic;
    signal oob_state_dbg : oob_state_t;

    -- PHY ext interface
    signal ext_tx_data    : std_logic_vector(31 downto 0);
    signal ext_tx_charisk : std_logic_vector(3 downto 0);
    signal ext_tx_valid   : std_logic;
    signal ext_rx_data    : std_logic_vector(31 downto 0);
    signal ext_rx_charisk : std_logic_vector(3 downto 0);
    signal ext_rx_valid   : std_logic;

    -- OOB sideband
    signal oob_tx_comreset : std_logic;
    signal oob_tx_comwake  : std_logic;
    signal oob_rx_cominit  : std_logic;
    signal oob_rx_comwake  : std_logic;

    -- PHY <-> Link layer
    signal phy_tx_data    : std_logic_vector(31 downto 0);
    signal phy_tx_prim    : std_logic;
    signal phy_tx_valid   : std_logic;
    signal phy_tx_ready   : std_logic;
    signal phy_rx_data    : std_logic_vector(31 downto 0);
    signal phy_rx_prim    : std_logic;
    signal phy_rx_valid   : std_logic;

    -- Link <-> FIS TXRX
    signal link_tx_data   : std_logic_vector(31 downto 0);
    signal link_tx_valid  : std_logic;
    signal link_tx_first  : std_logic;
    signal link_tx_last   : std_logic;
    signal link_tx_ready  : std_logic;
    signal link_rx_data   : std_logic_vector(31 downto 0);
    signal link_rx_valid  : std_logic;
    signal link_rx_first  : std_logic;
    signal link_rx_last   : std_logic;
    signal link_rx_ready  : std_logic;

    -- FIS TXRX command interface
    signal cmd_valid    : std_logic := '0';
    signal cmd_ready    : std_logic;
    signal cmd_h2d_fis  : fis_reg_h2d_t := FIS_REG_H2D_INIT;

    -- FIS TXRX RX interface
    signal rx_d2h_valid : std_logic;
    signal rx_d2h_fis   : fis_reg_d2h_t;
    signal tx_busy      : std_logic;

    -- PHY control
    signal phy_reset_r  : std_logic := '1';
    signal phy_enable_r : std_logic := '0';

    -- Mock debug
    signal mock_d2h_sent   : std_logic;
    signal mock_fis_state  : std_logic_vector(3 downto 0);
    signal mock_dev_crc_err : std_logic;
    signal mock_dev_link_err: std_logic;

    -- Host link layer error/status signals
    signal host_crc_error   : std_logic;
    signal host_link_error  : std_logic;
    signal host_frame_error : std_logic;

    -- Sticky diagnostic latches (stay '1' once triggered)
    signal sticky_crc_err      : std_logic := '0';
    signal sticky_link_err     : std_logic := '0';
    signal sticky_frame_err    : std_logic := '0';
    signal sticky_rx_valid     : std_logic := '0';  -- host link rx_fis_valid
    signal sticky_d2h_valid    : std_logic := '0';  -- host fis_txrx rx_d2h_valid
    signal sticky_dev_crc_err  : std_logic := '0';  -- device link CRC error
    signal sticky_dev_link_err : std_logic := '0';  -- device link error

    -- Settle counter: let link layers exchange SYNC before FIS
    signal settle_cnt : unsigned(15 downto 0) := (others => '0');

    -- Test FSM
    type state_t is (
        ST_RESET_WAIT,
        ST_PHY_ENABLE,
        ST_PHY_DEASSERT_RST,
        ST_WAIT_LINKUP,
        ST_LINK_SETTLE,
        ST_WAIT_SIG_D2H,
        ST_SEND_IDENTIFY,
        ST_WAIT_IDENTIFY_READY,
        ST_WAIT_D2H_1,
        ST_SEND_NOP,
        ST_WAIT_NOP_READY,
        ST_WAIT_D2H_2,
        ST_PASS, ST_FAIL
    );
    signal state : state_t := ST_RESET_WAIT;

    signal rst_wait : unsigned(7 downto 0) := (others => '0');
    signal test_num : unsigned(6 downto 0) := (others => '0');

    -- Watchdog
    constant WDOG_MAX : natural := 1_440_000_000 - 1;
    signal wdog_cnt   : natural range 0 to WDOG_MAX := 0;

    -- Heartbeat / Knight rider
    signal hb_cnt : unsigned(24 downto 0) := (others => '0');
    signal kr_reg : std_logic_vector(6 downto 0) := "0000001";
    signal kr_cnt : unsigned(23 downto 0) := (others => '0');
    signal kr_dir : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Reset synchronizer
    ---------------------------------------------------------------------------
    process(sys_clk, pll_lock)
    begin
        if pll_lock = '0' then
            rst_sr <= (others => '1');
        elsif rising_edge(sys_clk) then
            rst_sr <= rst_sr(2 downto 0) & '0';
        end if;
    end process;
    rst <= rst_sr(3);

    ---------------------------------------------------------------------------
    -- Host SATA stack: PHY -> Link -> FIS TXRX
    ---------------------------------------------------------------------------
    u_phy : entity work.sata_phy_if
        generic map (
            -- Disable ALIGN insertion for same-clock crossover (no clock compensation needed)
            G_ALIGN_INSERT_INTERVAL => 2**16 - 1
        )
        port map (
            clk             => sys_clk,
            rst             => rst,
            phy_reset       => phy_reset_r,
            phy_enable      => phy_enable_r,
            phy_ready       => phy_ready,
            link_up         => link_up,
            oob_complete    => oob_complete,
            speed_neg       => open,
            oob_state       => oob_state_dbg,
            oob_error       => oob_error,
            tx_data         => phy_tx_data,
            tx_primitive    => phy_tx_prim,
            tx_valid        => phy_tx_valid,
            tx_ready        => phy_tx_ready,
            rx_data         => phy_rx_data,
            rx_primitive    => phy_rx_prim,
            rx_valid        => phy_rx_valid,
            rx_align        => open,
            ext_tx_data     => ext_tx_data,
            ext_tx_charisk  => ext_tx_charisk,
            ext_tx_valid    => ext_tx_valid,
            ext_rx_data     => ext_rx_data,
            ext_rx_charisk  => ext_rx_charisk,
            ext_rx_valid    => ext_rx_valid,
            oob_tx_comreset => oob_tx_comreset,
            oob_tx_comwake  => oob_tx_comwake,
            oob_rx_cominit  => oob_rx_cominit,
            oob_rx_comwake  => oob_rx_comwake
        );

    u_link : entity work.sata_link_layer
        port map (
            clk              => sys_clk,
            rst              => rst,
            phy_ready        => phy_ready,
            phy_tx_data      => phy_tx_data,
            phy_tx_primitive => phy_tx_prim,
            phy_tx_valid     => phy_tx_valid,
            phy_tx_ready     => phy_tx_ready,
            phy_rx_data      => phy_rx_data,
            phy_rx_primitive => phy_rx_prim,
            phy_rx_valid     => phy_rx_valid,
            tx_fis_data      => link_tx_data,
            tx_fis_valid     => link_tx_valid,
            tx_fis_first     => link_tx_first,
            tx_fis_last      => link_tx_last,
            tx_fis_ready     => link_tx_ready,
            rx_fis_data      => link_rx_data,
            rx_fis_valid     => link_rx_valid,
            rx_fis_first     => link_rx_first,
            rx_fis_last      => link_rx_last,
            rx_fis_ready     => link_rx_ready,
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
            link_error       => host_link_error,
            crc_error        => host_crc_error,
            frame_error      => host_frame_error
        );

    u_fis : entity work.sata_fis_txrx
        port map (
            clk             => sys_clk,
            rst             => rst,
            link_tx_data    => link_tx_data,
            link_tx_valid   => link_tx_valid,
            link_tx_first   => link_tx_first,
            link_tx_last    => link_tx_last,
            link_tx_ready   => link_tx_ready,
            link_rx_data    => link_rx_data,
            link_rx_valid   => link_rx_valid,
            link_rx_first   => link_rx_first,
            link_rx_last    => link_rx_last,
            link_rx_ready   => link_rx_ready,
            cmd_valid       => cmd_valid,
            cmd_ready       => cmd_ready,
            cmd_h2d_fis     => cmd_h2d_fis,
            data_tx_valid   => '0',
            data_tx_data    => (others => '0'),
            data_tx_last    => '0',
            data_tx_ready   => open,
            data_rx_valid   => open,
            data_rx_data    => open,
            data_rx_first   => open,
            data_rx_last    => open,
            data_rx_ready   => '1',
            rx_fis_type     => open,
            rx_fis_valid    => open,
            rx_d2h_valid    => rx_d2h_valid,
            rx_d2h_fis      => rx_d2h_fis,
            rx_pio_valid    => open,
            rx_pio_fis      => open,
            rx_sdb_valid    => open,
            rx_sdb_fis      => open,
            rx_dma_act      => open,
            tx_busy         => tx_busy,
            rx_busy         => open,
            fis_error       => open,
            raw_fis_data    => open,
            raw_fis_valid   => open,
            raw_fis_first   => open,
            raw_fis_last    => open
        );

    ---------------------------------------------------------------------------
    -- Mock: Full SATA device
    ---------------------------------------------------------------------------
    u_mock : entity work.sata_fpga_mock
        generic map (
            G_DISK_SECTORS => 1
        )
        port map (
            clk             => sys_clk,
            rst             => rst,
            host_tx_data    => ext_tx_data,
            host_tx_charisk => ext_tx_charisk,
            host_tx_valid   => ext_tx_valid,
            host_rx_data    => ext_rx_data,
            host_rx_charisk => ext_rx_charisk,
            host_rx_valid   => ext_rx_valid,
            oob_tx_comreset => oob_tx_comreset,
            oob_tx_comwake  => oob_tx_comwake,
            oob_rx_cominit  => oob_rx_cominit,
            oob_rx_comwake  => oob_rx_comwake,
            link_ready      => open,
            device_sig      => open,
            dbg_d2h_sent    => mock_d2h_sent,
            dbg_fis_state   => mock_fis_state,
            dbg_dev_crc_err => mock_dev_crc_err,
            dbg_dev_link_err=> mock_dev_link_err
        );

    ---------------------------------------------------------------------------
    -- Heartbeat / Watchdog
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                hb_cnt <= (others => '0');
            else
                hb_cnt <= hb_cnt + 1;
            end if;
        end if;
    end process;

    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                wdog_cnt <= 0;
            elsif state /= ST_PASS and state /= ST_FAIL then
                if wdog_cnt < WDOG_MAX then
                    wdog_cnt <= wdog_cnt + 1;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Test FSM
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                state       <= ST_RESET_WAIT;
                rst_wait    <= (others => '0');
                test_num    <= (others => '0');
                cmd_valid   <= '0';
                cmd_h2d_fis <= FIS_REG_H2D_INIT;
                phy_reset_r  <= '1';
                phy_enable_r <= '0';
            elsif wdog_cnt >= WDOG_MAX then
                state <= ST_FAIL;
            else
                -- Default: deassert cmd_valid after one cycle
                cmd_valid <= '0';

                case state is
                    when ST_RESET_WAIT =>
                        if rst_wait = x"FF" then
                            state <= ST_PHY_ENABLE;
                        else
                            rst_wait <= rst_wait + 1;
                        end if;

                    when ST_PHY_ENABLE =>
                        -- Enable PHY with phy_reset still asserted
                        test_num     <= "0000001";
                        phy_enable_r <= '1';
                        state        <= ST_PHY_DEASSERT_RST;

                    when ST_PHY_DEASSERT_RST =>
                        -- Deassert phy_reset so OOB sequence proceeds
                        phy_reset_r <= '0';
                        state       <= ST_WAIT_LINKUP;

                    when ST_WAIT_LINKUP =>
                        -- Test 1: OOB + link up
                        if link_up = '1' and phy_ready = '1' then
                            -- Let link layers settle (exchange SYNC) before FIS
                            settle_cnt <= (others => '0');
                            state <= ST_LINK_SETTLE;
                        end if;

                    when ST_LINK_SETTLE =>
                        -- Wait ~2700 cycles for link layers to stabilize
                        -- and device signature D2H to be sent/received
                        if settle_cnt = x"FFFF" then
                            test_num <= "0000010";
                            state <= ST_SEND_IDENTIFY;
                        else
                            settle_cnt <= settle_cnt + 1;
                        end if;

                    when ST_WAIT_SIG_D2H =>
                        -- (unused, kept for enum compatibility)
                        state <= ST_SEND_IDENTIFY;

                    when ST_SEND_IDENTIFY =>
                        -- Test 2: Send H2D FIS (IDENTIFY)
                        if cmd_ready = '1' then
                            cmd_h2d_fis.fis_type <= FIS_TYPE_REG_H2D;
                            cmd_h2d_fis.c        <= '1';
                            cmd_h2d_fis.command  <= ATA_CMD_IDENTIFY_DEVICE;
                            cmd_h2d_fis.device   <= x"E0";
                            cmd_valid <= '1';
                            state <= ST_WAIT_IDENTIFY_READY;
                        end if;

                    when ST_WAIT_IDENTIFY_READY =>
                        -- Wait for TX to complete
                        if tx_busy = '0' and cmd_valid = '0' then
                            test_num <= "0000011";
                            state <= ST_WAIT_D2H_1;
                        end if;

                    when ST_WAIT_D2H_1 =>
                        -- Test 3: Receive D2H response
                        if rx_d2h_valid = '1' then
                            if rx_d2h_fis.status = x"50" then
                                test_num <= "0000100";
                                state <= ST_SEND_NOP;
                            else
                                state <= ST_FAIL;
                            end if;
                        end if;

                    when ST_SEND_NOP =>
                        -- Test 4: Send second H2D (NOP cmd 0x00)
                        if cmd_ready = '1' then
                            cmd_h2d_fis.command <= x"00";
                            cmd_valid <= '1';
                            state <= ST_WAIT_NOP_READY;
                        end if;

                    when ST_WAIT_NOP_READY =>
                        if tx_busy = '0' and cmd_valid = '0' then
                            state <= ST_WAIT_D2H_2;
                        end if;

                    when ST_WAIT_D2H_2 =>
                        -- Verify second D2H response arrives
                        if rx_d2h_valid = '1' then
                            state <= ST_PASS;
                        end if;

                    when ST_PASS =>
                        null;

                    when ST_FAIL =>
                        null;

                    when others =>
                        state <= ST_FAIL;
                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Knight rider
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                kr_reg <= "0000001";
                kr_cnt <= (others => '0');
                kr_dir <= '0';
            elsif state = ST_PASS then
                kr_cnt <= kr_cnt + 1;
                if kr_cnt = 0 then
                    if kr_dir = '0' then
                        kr_reg <= kr_reg(5 downto 0) & '0';
                        if kr_reg(5) = '1' then kr_dir <= '1'; end if;
                    else
                        kr_reg <= '0' & kr_reg(6 downto 1);
                        if kr_reg(1) = '1' then kr_dir <= '0'; end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Sticky diagnostic latches (capture single-cycle pulses)
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                sticky_crc_err      <= '0';
                sticky_link_err     <= '0';
                sticky_frame_err    <= '0';
                sticky_rx_valid     <= '0';
                sticky_d2h_valid    <= '0';
                sticky_dev_crc_err  <= '0';
                sticky_dev_link_err <= '0';
            else
                if host_crc_error = '1' then sticky_crc_err <= '1'; end if;
                if host_link_error = '1' then sticky_link_err <= '1'; end if;
                if host_frame_error = '1' then sticky_frame_err <= '1'; end if;
                if link_rx_valid = '1' then sticky_rx_valid <= '1'; end if;
                if rx_d2h_valid = '1' then sticky_d2h_valid <= '1'; end if;
                if mock_dev_crc_err = '1' then sticky_dev_crc_err <= '1'; end if;
                if mock_dev_link_err = '1' then sticky_dev_link_err <= '1'; end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- LED output — diagnostic mode for ST_WAIT_D2H
    -- LED7=heartbeat, LED6=host_crc_err, LED5=host_link_err,
    -- LED4=dev_crc_err, LED3=dev_link_err, LED2=sticky_rx_valid,
    -- LED1=mock_d2h_sent, LED0=1 (marker)
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if state = ST_PASS then
                led_o <= not (hb_cnt(24) & kr_reg);
            elsif state = ST_FAIL then
                led_o <= not x"FF";
            elsif state = ST_WAIT_D2H_1 or state = ST_WAIT_D2H_2 then
                led_o <= not (hb_cnt(24) & sticky_crc_err & sticky_link_err &
                              sticky_dev_crc_err & sticky_dev_link_err &
                              sticky_rx_valid & mock_d2h_sent & '1');
            else
                led_o <= not (hb_cnt(24) & std_logic_vector(test_num));
            end if;
        end if;
    end process;

end architecture rtl;
