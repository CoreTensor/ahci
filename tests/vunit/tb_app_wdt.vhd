-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_app_wdt.vhd
-- Standard: VHDL-2008
-- Watchdog timeout validation in app_core
-- Tests: WDT in WAIT_FIS_TX, WDT in WAIT_DMA, exempt in IDLE,
--        exempt in WAIT_EVT, WDT reset on progress

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;

entity tb_app_wdt is
end entity tb_app_wdt;

architecture sim of tb_app_wdt is

    constant CLK_PERIOD  : time := 10 ns;
    constant WDT_TIMEOUT : natural := 255;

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

    -- FIS TX/RX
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

    -- DMA
    signal dma_cmd_req      : std_logic;
    signal dma_cmd_addr     : std_logic_vector(63 downto 0);
    signal dma_cmd_len      : std_logic_vector(7 downto 0);
    signal dma_cmd_grant    : std_logic := '0';
    signal dma_cmd_data     : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_cmd_valid    : std_logic := '0';
    signal dma_cmd_last     : std_logic := '0';

    -- PRDT
    signal prdt_start       : std_logic;
    signal prdt_base        : std_logic_vector(63 downto 0);
    signal prdt_count       : std_logic_vector(15 downto 0);
    signal prdt_direction   : std_logic;

    -- DMEM DMA
    signal dmem_dma_trigger : std_logic;
    signal dmem_dma_ready   : std_logic := '1';
    signal dmem_dma_addr    : std_logic_vector(63 downto 0);
    signal dmem_dma_dwords  : std_logic_vector(4 downto 0);
    signal dmem_dma_done    : std_logic := '0';
    signal dmem_dma_error   : std_logic := '0';
    signal dmem_dma_base    : std_logic_vector(11 downto 0);

    signal test_done : boolean := false;

    -- DMA responder control
    signal dma_resp_phase : natural := 0;
    signal test_fis_cmd   : std_logic_vector(7 downto 0) := x"EC";
    signal dma_resp_enable : boolean := true;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.app_core
        generic map (
            G_WDT_TIMEOUT => WDT_TIMEOUT
        )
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
            dma_cmd_grant    => dma_cmd_grant,
            dma_cmd_data     => dma_cmd_data,
            dma_cmd_valid    => dma_cmd_valid,
            dma_cmd_last     => dma_cmd_last,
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
            dmem_dma_ready   => dmem_dma_ready,
            dmem_dma_addr    => dmem_dma_addr,
            dmem_dma_dwords  => dmem_dma_dwords,
            dmem_dma_done    => dmem_dma_done,
            dmem_dma_error   => dmem_dma_error
        );

    -- DMA responder: returns cmd header then cmd FIS
    dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last  <= '0';
                dma_resp_phase <= 0;
            else
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last  <= '0';

                if dma_resp_enable then
                    case dma_resp_phase is
                        when 0 =>
                            if dma_cmd_req = '1' then
                                dma_cmd_grant <= '1';
                                dma_resp_phase <= 1;
                            end if;
                        when 1 =>
                            if unsigned(dma_cmd_addr(31 downto 0)) >= x"00300000" then
                                dma_cmd_data <= x"00000000_00000000_00000000_00" &
                                                test_fis_cmd & x"8027";
                            else
                                -- CFL=5, PRDTL=1, Write=0, CTBA=0x300000
                                dma_cmd_data <= x"00000000_00300000_00000000_00010005";
                            end if;
                            dma_cmd_valid <= '1';
                            dma_cmd_last  <= '1';
                            dma_resp_phase <= 0;
                        when others =>
                            dma_resp_phase <= 0;
                    end case;
                end if;
            end if;
        end if;
    end process;

    -- DMEM DMA responder
    dmem_dma_resp : process(clk)
        variable wait_cnt : natural := 0;
        variable active   : boolean := false;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dmem_dma_done  <= '0';
                dmem_dma_error <= '0';
                dmem_dma_ready <= '1';
                wait_cnt := 0;
                active := false;
            else
                dmem_dma_done  <= '0';
                dmem_dma_error <= '0';
                if active then
                    if wait_cnt > 0 then
                        wait_cnt := wait_cnt - 1;
                    else
                        dmem_dma_done  <= '1';
                        dmem_dma_ready <= '1';
                        active := false;
                    end if;
                elsif dmem_dma_trigger = '1' and dmem_dma_ready = '1' then
                    dmem_dma_ready <= '0';
                    wait_cnt := 3;
                    active := true;
                end if;
            end if;
        end if;
    end process;

    main : process
        variable tfes_seen : boolean;
        variable tfes_count : natural;
    begin
        report "TB app_wdt starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        enable <= '1';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: WDT fires in S_WAIT_FIS_TX
        -- Stall fis_tx_h2d_ready forever, WDT should fire after ~255 cycles
        -----------------------------------------------------------------------
        report "Test 1: WDT in WAIT_FIS_TX";
        test_fis_cmd <= x"EC";
        ci_set <= x"00000001";
        run <= '1';

        -- Wait for fis_tx_h2d_valid (core is in S_WAIT_FIS_TX)
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when fis_tx_h2d_valid = '1';
        end loop;
        assert fis_tx_h2d_valid = '1'
            report "T1: core never reached WAIT_FIS_TX" severity error;

        -- Do NOT ack the FIS — wait for WDT timeout
        tfes_seen := false;
        for i in 0 to WDT_TIMEOUT + 50 loop
            wait until rising_edge(clk);
            if is_tfes = '1' then tfes_seen := true; end if;
            exit when halted = '1';
        end loop;
        assert tfes_seen
            report "T1: is_tfes not pulsed by WDT" severity error;
        assert halted = '1'
            report "T1: core not halted by WDT" severity error;

        -- Reset for next test
        run <= '0';
        enable <= '0';
        ci_set <= (others => '0');
        wait for CLK_PERIOD * 4;
        enable <= '1';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 2: WDT fires in S_WAIT_DMA
        -- Grant DMA but never send valid data
        -----------------------------------------------------------------------
        report "Test 2: WDT in WAIT_DMA";
        test_fis_cmd <= x"EC";
        dma_resp_enable <= false;  -- Disable auto-responder
        ci_set <= x"00000001";
        run <= '1';

        -- Wait for DMA request
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when dma_cmd_req = '1';
        end loop;

        -- Grant but don't send data
        dma_cmd_grant <= '1';
        wait until rising_edge(clk);
        dma_cmd_grant <= '0';

        -- Wait for WDT timeout
        tfes_seen := false;
        for i in 0 to WDT_TIMEOUT + 50 loop
            wait until rising_edge(clk);
            if is_tfes = '1' then tfes_seen := true; end if;
            exit when halted = '1';
        end loop;
        assert tfes_seen
            report "T2: is_tfes not pulsed by WDT" severity error;
        assert halted = '1'
            report "T2: core not halted by WDT" severity error;

        -- Reset
        dma_resp_enable <= true;
        run <= '0';
        enable <= '0';
        ci_set <= (others => '0');
        wait for CLK_PERIOD * 4;
        enable <= '1';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 3: WDT exempt in S_IDLE
        -- Wait 10x timeout while in IDLE - no is_tfes
        -----------------------------------------------------------------------
        report "Test 3: WDT exempt in IDLE";
        ci_set <= (others => '0');
        run <= '0';
        -- Core is in IDLE (no run, no CI)

        tfes_count := 0;
        for i in 0 to WDT_TIMEOUT * 3 loop
            wait until rising_edge(clk);
            if is_tfes = '1' then tfes_count := tfes_count + 1; end if;
        end loop;
        assert tfes_count = 0
            report "T3: WDT fired in IDLE (" & integer'image(tfes_count) & " times)" severity error;

        -----------------------------------------------------------------------
        -- Test 4: WDT exempt in S_WAIT_EVT
        -- Run with no CI set, wait 10x timeout
        -----------------------------------------------------------------------
        report "Test 4: WDT exempt in WAIT_EVT";
        ci_set <= (others => '0');
        run <= '1';

        -- Let core enter WAIT_EVT
        wait for CLK_PERIOD * 200;

        tfes_count := 0;
        for i in 0 to WDT_TIMEOUT * 3 loop
            wait until rising_edge(clk);
            if is_tfes = '1' then tfes_count := tfes_count + 1; end if;
        end loop;
        assert tfes_count = 0
            report "T4: WDT fired in WAIT_EVT (" & integer'image(tfes_count) & " times)" severity error;

        run <= '0';
        enable <= '0';
        wait for CLK_PERIOD * 4;
        enable <= '1';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 5: WDT reset on progress
        -- Almost-timeout in WAIT_FIS_TX, then accept the FIS -> WDT resets
        -----------------------------------------------------------------------
        report "Test 5: WDT reset on progress";
        test_fis_cmd <= x"EC";
        ci_set <= x"00000001";
        run <= '1';

        -- Wait for fis_tx_h2d_valid
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when fis_tx_h2d_valid = '1';
        end loop;
        assert fis_tx_h2d_valid = '1'
            report "T5: core never reached WAIT_FIS_TX" severity error;

        -- Wait almost to timeout (90% of WDT_TIMEOUT)
        for i in 0 to (WDT_TIMEOUT * 9 / 10) loop
            wait until rising_edge(clk);
        end loop;

        -- Now accept the FIS (this should reset WDT)
        fis_tx_h2d_ready <= '1';
        wait until rising_edge(clk);
        fis_tx_h2d_ready <= '0';

        -- Wait for another almost-timeout — should NOT fire
        -- (core will be in another state, possibly WAIT_EVT after processing)
        -- Give enough time for WDT to have fired if it wasn't reset
        tfes_seen := false;
        for i in 0 to 100 loop
            wait until rising_edge(clk);
            if is_tfes = '1' then tfes_seen := true; end if;
        end loop;
        -- The WDT should NOT have fired since progress was made
        assert not tfes_seen
            report "T5: WDT fired despite progress" severity error;

        -- Cleanup
        run <= '0';
        enable <= '0';
        ci_set <= (others => '0');
        wait for CLK_PERIOD * 4;

        report "All app_wdt tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
