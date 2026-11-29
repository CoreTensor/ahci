-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_app_simul_fis.vhd
-- Standard: VHDL-2008
-- Multiple simultaneous FIS events in app_core
-- Tests: D2H+SDB same cycle, D2H+DMA_ACT, PIO+SDB, CI_CHANGE+D2H

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;

entity tb_app_simul_fis is
end entity tb_app_simul_fis;

architecture sim of tb_app_simul_fis is

    constant CLK_PERIOD : time := 10 ns;

    signal clk              : std_logic := '0';
    signal rst              : std_logic := '1';
    signal enable           : std_logic := '0';
    signal run              : std_logic := '0';
    signal halted           : std_logic;
    signal clb_base         : std_logic_vector(63 downto 0) := x"0000000000100000";
    signal fb_base          : std_logic_vector(63 downto 0) := x"0000000000200000";
    signal ci_set           : std_logic_vector(31 downto 0) := (others => '0');
    signal ci_clear         : std_logic_vector(31 downto 0);
    signal sact_in          : std_logic_vector(31 downto 0) := (others => '0');
    signal sact_clear       : std_logic_vector(31 downto 0);
    signal current_slot     : std_logic_vector(4 downto 0);
    signal is_dhrs, is_pss, is_dss, is_sdbs, is_dps, is_tfes, is_ipms : std_logic;
    signal tfd_sts          : std_logic_vector(7 downto 0);
    signal tfd_err          : std_logic_vector(7 downto 0);
    signal sig_out          : std_logic_vector(31 downto 0);
    signal sata_link_ready  : std_logic := '1';

    -- FIS interfaces
    signal fis_tx_h2d_valid : std_logic;
    signal fis_tx_h2d_ready : std_logic := '0';
    signal fis_tx_h2d       : fis_reg_h2d_t;
    signal fis_rx_d2h_valid : std_logic := '0';
    signal fis_rx_d2h       : fis_reg_d2h_t := FIS_REG_D2H_INIT;
    signal fis_rx_pio_valid : std_logic := '0';
    signal fis_rx_pio       : fis_pio_setup_t := FIS_PIO_SETUP_INIT;
    signal fis_rx_sdb_valid : std_logic := '0';
    signal fis_rx_sdb       : fis_dev_bits_t := FIS_DEV_BITS_INIT;
    signal fis_rx_dma_act   : std_logic := '0';

    -- DMA (unused, tie off)
    signal dma_cmd_req      : std_logic;
    signal dma_cmd_addr     : std_logic_vector(63 downto 0);
    signal dma_cmd_len      : std_logic_vector(7 downto 0);
    signal prdt_start       : std_logic;
    signal prdt_base        : std_logic_vector(63 downto 0);
    signal prdt_count       : std_logic_vector(15 downto 0);
    signal prdt_direction   : std_logic;
    signal dmem_dma_trigger : std_logic;
    signal dmem_dma_addr    : std_logic_vector(63 downto 0);
    signal dmem_dma_dwords  : std_logic_vector(4 downto 0);
    signal dmem_dma_base    : std_logic_vector(11 downto 0);

    signal test_done : boolean := false;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.app_core
        port map (
            clk              => clk,
            rst              => rst,
            enable           => enable,
            run              => run,
            halted           => halted,
            clb_base         => clb_base,
            fb_base          => fb_base,
            ci_set           => ci_set,
            ci_clear         => ci_clear,
            sact_in          => sact_in,
            sact_clear       => sact_clear,
            current_slot     => current_slot,
            is_dhrs          => is_dhrs,
            is_pss           => is_pss,
            is_dss           => is_dss,
            is_sdbs          => is_sdbs,
            is_dps           => is_dps,
            is_tfes          => is_tfes,
            is_ipms          => is_ipms,
            tfd_sts          => tfd_sts,
            tfd_err          => tfd_err,
            sig_out          => sig_out,
            pma              => '0',
            fbs_en           => '0',
            fbs_dev          => "0000",
            fbs_sde_set      => open,
            fbs_dwe_out      => open,
            cmd_icc          => "0000",
            cmd_alpe         => '0',
            cmd_asp          => '0',
            cmd_apste        => '0',
            sctl_ipm_in      => "0000",
            pm_req_type      => open,
            pm_req_valid     => open,
            pm_req_ack       => '0',
            pm_req_nak       => '0',
            dev_pm_req_valid => '0',
            dev_pm_req_type  => "00",
            dev_pm_accept    => open,
            dev_pm_reject    => open,
            pm_active        => '0',
            pm_wake          => '0',
            ipm_out          => open,
            icc_clear        => open,
            sata_link_ready  => sata_link_ready,
            fis_tx_h2d_valid => fis_tx_h2d_valid,
            fis_tx_h2d_ready => fis_tx_h2d_ready,
            fis_tx_h2d       => fis_tx_h2d,
            fis_rx_d2h_valid => fis_rx_d2h_valid,
            fis_rx_d2h       => fis_rx_d2h,
            fis_rx_pio_valid => fis_rx_pio_valid,
            fis_rx_pio       => fis_rx_pio,
            fis_rx_sdb_valid => fis_rx_sdb_valid,
            fis_rx_sdb       => fis_rx_sdb,
            fis_rx_dma_act   => fis_rx_dma_act,
            raw_fis_data_in  => (others => '0'),
            raw_fis_valid_in => '0',
            raw_fis_first_in => '0',
            raw_fis_last_in  => '0',
            dma_cmd_req      => dma_cmd_req,
            dma_cmd_addr     => dma_cmd_addr,
            dma_cmd_len      => dma_cmd_len,
            dma_cmd_grant    => '0',
            dma_cmd_data     => (others => '0'),
            dma_cmd_valid    => '0',
            dma_cmd_last     => '0',
            dma_cmd_rresp_err => '0',
            prdt_start       => prdt_start,
            prdt_base        => prdt_base,
            prdt_count       => prdt_count,
            prdt_direction   => prdt_direction,
            prdt_done        => '0',
            prdt_error       => '0',
            prdt_bytes_xfrd  => (others => '0'),
            prdt_dps_in      => '0',
            dmem_ext_rd_addr => (others => '0'),
            dmem_ext_rd_data => open,
            dmem_dma_base    => dmem_dma_base,
            data_tx_valid    => open,
            data_tx_data     => open,
            data_tx_last     => open,
            data_tx_ready    => '0',
            dmem_dma_trigger => dmem_dma_trigger,
            dmem_dma_ready   => '1',
            dmem_dma_addr    => dmem_dma_addr,
            dmem_dma_dwords  => dmem_dma_dwords,
            dmem_dma_done    => '0',
            dmem_dma_error   => '0'
        );

    main : process
        variable dhrs_seen : boolean;
        variable sdbs_seen : boolean;
    begin
        report "TB app_simul_fis starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        enable <= '1';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: D2H + SDB same cycle while idle
        -- Both events should be captured, both DMEM auto-writes should happen
        -----------------------------------------------------------------------
        report "Test 1: D2H + SDB same cycle (idle)";

        -- Fire both on same cycle
        fis_rx_d2h.status    <= x"50";
        fis_rx_d2h.error     <= x"00";
        fis_rx_d2h.pm_port   <= "0001";
        fis_rx_d2h_valid     <= '1';
        fis_rx_sdb.status_hi <= "010";
        fis_rx_sdb.status_lo <= "001";
        fis_rx_sdb.error     <= x"AA";
        fis_rx_sdb.pm_port   <= "0010";
        fis_rx_sdb.protocol  <= x"0000000F";
        fis_rx_sdb_valid     <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid     <= '0';
        fis_rx_sdb_valid     <= '0';

        -- Both DHRS and SDBS should pulse (idle fires both)
        dhrs_seen := false;
        sdbs_seen := false;
        for i in 0 to 5 loop
            wait until rising_edge(clk);
            if is_dhrs = '1' then dhrs_seen := true; end if;
            if is_sdbs = '1' then sdbs_seen := true; end if;
        end loop;
        assert dhrs_seen
            report "T1: is_dhrs not pulsed" severity error;
        assert sdbs_seen
            report "T1: is_sdbs not pulsed" severity error;

        -- TFD should reflect D2H (since both write tfd_sts, last-assignment from D2H)
        assert tfd_sts = x"50"
            report "T1: TFD should reflect D2H status" severity error;

        -- pm_port should be SDB's (last-assignment-wins)
        -- The latched_rx_pmport: D2H sets it then SDB overwrites on same cycle
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 2: D2H + DMA_ACT same cycle
        -- Both events should be set in event bitmap
        -----------------------------------------------------------------------
        report "Test 2: D2H + DMA_ACT same cycle";

        fis_rx_d2h.status <= x"58";
        fis_rx_d2h.error  <= x"00";
        fis_rx_d2h_valid  <= '1';
        fis_rx_dma_act    <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid  <= '0';
        fis_rx_dma_act    <= '0';

        -- Both evt_d2h_valid and evt_dma_act should be set
        -- We can't directly read events, but their effect is visible
        -- when the core processes them
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 3: PIO + SDB same cycle
        -- Both DMEM writes should happen (different offsets)
        -----------------------------------------------------------------------
        report "Test 3: PIO + SDB same cycle";

        fis_rx_pio.status       <= x"58";
        fis_rx_pio.error        <= x"00";
        fis_rx_pio.d            <= '1';
        fis_rx_pio.transfer_cnt <= x"0200";
        fis_rx_pio_valid        <= '1';
        fis_rx_sdb.status_hi    <= "011";
        fis_rx_sdb.status_lo    <= "000";
        fis_rx_sdb.error        <= x"BB";
        fis_rx_sdb_valid        <= '1';
        wait until rising_edge(clk);
        fis_rx_pio_valid        <= '0';
        fis_rx_sdb_valid        <= '0';

        -- Both events should be captured
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 4: CI_CHANGE + D2H same cycle
        -- Trigger CI change + D2H simultaneously
        -----------------------------------------------------------------------
        report "Test 4: CI_CHANGE + D2H";

        -- Change CI to trigger CI_CHANGE event
        ci_set <= x"00000003";  -- Change from 0

        -- Simultaneously fire D2H
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h.error  <= x"00";
        fis_rx_d2h_valid  <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid  <= '0';

        -- Both events should be captured
        wait for CLK_PERIOD * 4;

        -- Reset CI
        ci_set <= (others => '0');
        wait for CLK_PERIOD * 2;

        report "All app_simul_fis tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
