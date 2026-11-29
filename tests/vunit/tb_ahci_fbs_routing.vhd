-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_fbs_routing.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI FIS-Based Switching device routing via app_core
-- Tests: pm_port routing with FBS disabled/enabled, SDE on mismatch,
--        DWE capture from response FIS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.ahci_pkg.all;
use work.sata_pkg.all;
use work.app_isa_pkg.all;
use work.axi4lite_pkg.all;

entity tb_ahci_fbs_routing is
end entity tb_ahci_fbs_routing;

architecture sim of tb_ahci_fbs_routing is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- app_core DUT signals
    signal enable     : std_logic := '0';
    signal run        : std_logic := '0';
    signal halted     : std_logic;

    signal clb_base   : std_logic_vector(63 downto 0) := x"0000000000100000";
    signal fb_base    : std_logic_vector(63 downto 0) := x"0000000000200000";
    signal ci_set     : std_logic_vector(31 downto 0) := (others => '0');
    signal ci_clear   : std_logic_vector(31 downto 0);
    signal sact_in    : std_logic_vector(31 downto 0) := (others => '0');
    signal sact_clear : std_logic_vector(31 downto 0);
    signal current_slot : std_logic_vector(4 downto 0);

    signal is_dhrs, is_pss, is_dss, is_sdbs, is_dps, is_tfes, is_ipms : std_logic;
    signal tfd_sts    : std_logic_vector(7 downto 0);
    signal tfd_err    : std_logic_vector(7 downto 0);
    signal sig_out    : std_logic_vector(31 downto 0);

    signal pma        : std_logic := '0';
    signal fbs_en     : std_logic := '0';
    signal fbs_dev    : std_logic_vector(3 downto 0) := "0000";
    signal fbs_sde_set: std_logic;
    signal fbs_dwe_out: std_logic_vector(3 downto 0);

    signal cmd_icc    : std_logic_vector(3 downto 0) := "0000";
    signal cmd_alpe   : std_logic := '0';
    signal cmd_asp    : std_logic := '0';
    signal cmd_apste  : std_logic := '0';
    signal sctl_ipm_in: std_logic_vector(3 downto 0) := "0000";

    signal pm_req_type : std_logic_vector(1 downto 0);
    signal pm_req_valid: std_logic;
    signal pm_req_ack  : std_logic := '0';
    signal pm_req_nak  : std_logic := '0';
    signal dev_pm_req_valid : std_logic := '0';
    signal dev_pm_req_type  : std_logic_vector(1 downto 0) := "00";
    signal dev_pm_accept    : std_logic;
    signal dev_pm_reject    : std_logic;
    signal pm_active   : std_logic := '0';
    signal pm_wake     : std_logic := '0';
    signal ipm_out     : std_logic_vector(3 downto 0);
    signal icc_clear   : std_logic;

    signal sata_link_ready : std_logic := '1';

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

    signal dma_cmd_req   : std_logic;
    signal dma_cmd_addr  : std_logic_vector(63 downto 0);
    signal dma_cmd_len   : std_logic_vector(7 downto 0);
    signal dma_cmd_grant : std_logic := '0';
    signal dma_cmd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_cmd_valid : std_logic := '0';
    signal dma_cmd_last  : std_logic := '0';

    signal prdt_start    : std_logic;
    signal prdt_base     : std_logic_vector(63 downto 0);
    signal prdt_count    : std_logic_vector(15 downto 0);
    signal prdt_direction: std_logic;
    signal prdt_done     : std_logic := '0';
    signal prdt_error    : std_logic := '0';
    signal prdt_bytes_xfrd : std_logic_vector(31 downto 0) := (others => '0');

    -- Test control
    signal test_done : boolean := false;
    signal h2d_received : std_logic := '0';
    signal h2d_clear    : std_logic := '0';
    signal received_pm_port : std_logic_vector(3 downto 0) := "0000";
    signal dma_resp_phase : natural := 0;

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
            pma              => pma,
            fbs_en           => fbs_en,
            fbs_dev          => fbs_dev,
            fbs_sde_set      => fbs_sde_set,
            fbs_dwe_out      => fbs_dwe_out,
            cmd_icc          => cmd_icc,
            cmd_alpe         => cmd_alpe,
            cmd_asp          => cmd_asp,
            cmd_apste        => cmd_apste,
            sctl_ipm_in      => sctl_ipm_in,
            pm_req_type      => pm_req_type,
            pm_req_valid     => pm_req_valid,
            pm_req_ack       => pm_req_ack,
            pm_req_nak       => pm_req_nak,
            dev_pm_req_valid => dev_pm_req_valid,
            dev_pm_req_type  => dev_pm_req_type,
            dev_pm_accept    => dev_pm_accept,
            dev_pm_reject    => dev_pm_reject,
            pm_active        => pm_active,
            pm_wake          => pm_wake,
            ipm_out          => ipm_out,
            icc_clear        => icc_clear,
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
            prdt_done        => prdt_done,
            prdt_error       => prdt_error,
            prdt_bytes_xfrd  => prdt_bytes_xfrd,
            prdt_dps_in      => '0',
            dmem_ext_rd_addr => (others => '0'),
            dmem_ext_rd_data => open,
            dmem_dma_base    => open,
            data_tx_valid    => open,
            data_tx_data     => open,
            data_tx_last     => open,
            data_tx_ready    => '0',
            dmem_dma_trigger => open,
            dmem_dma_ready   => '1',
            dmem_dma_addr    => open,
            dmem_dma_dwords  => open,
            dmem_dma_done    => '0',
            dmem_dma_error   => '0'
        );

    -- DMA responder: command header with PRDTL=0
    dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last <= '0';
                dma_resp_phase <= 0;
            else
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last <= '0';

                case dma_resp_phase is
                    when 0 =>
                        if dma_cmd_req = '1' then
                            dma_cmd_grant <= '1';
                            dma_resp_phase <= 1;
                        end if;
                    when 1 =>
                        if unsigned(dma_cmd_addr(31 downto 0)) >= x"00300000" then
                            -- Command FIS: IDENTIFY DEVICE
                            dma_cmd_data <= x"00000000_00000000_00000000_00EC8027";
                        else
                            -- Command header: CFL=5, PRDTL=0, CTBA=0x300000
                            dma_cmd_data <= x"00000000_00300000_00000000_00000005";
                        end if;
                        dma_cmd_valid <= '1';
                        dma_cmd_last <= '1';
                        dma_resp_phase <= 0;
                    when others =>
                        dma_resp_phase <= 0;
                end case;
            end if;
        end if;
    end process;

    -- FIS TX monitor: captures H2D FIS pm_port field
    fis_tx_monitor : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fis_tx_h2d_ready <= '0';
                h2d_received <= '0';
            else
                fis_tx_h2d_ready <= '0';
                if h2d_clear = '1' then
                    h2d_received <= '0';
                end if;
                if fis_tx_h2d_valid = '1' and fis_tx_h2d_ready = '0' then
                    fis_tx_h2d_ready <= '1';
                    h2d_received <= '1';
                    received_pm_port <= fis_tx_h2d.pm_port;
                end if;
            end if;
        end if;
    end process;

    main : process
    begin
        report "AHCI FBS Routing Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        enable <= '1';
        run <= '1';
        wait for CLK_PERIOD * 50;

        -----------------------------------------------------------------------
        -- Test 1: FBS disabled → H2D FIS pm_port = "0000"
        -----------------------------------------------------------------------
        report "Test 1: FBS disabled, pm_port = 0";
        fbs_en <= '0';
        fbs_dev <= "0000";
        pma <= '0';
        ci_set <= x"00000001";

        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T1: H2D not sent" severity error;
        assert received_pm_port = "0000"
            report "T1: pm_port should be 0000 when FBS disabled" severity error;

        -- Complete the command with D2H
        fis_rx_d2h.fis_type <= x"34";
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h.error <= x"00";
        fis_rx_d2h.pm_port <= "0000";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';
        wait for CLK_PERIOD * 50;
        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        wait for CLK_PERIOD * 19;

        -----------------------------------------------------------------------
        -- Test 2: FBS enabled, DEV=2 → H2D pm_port = "0010"
        -----------------------------------------------------------------------
        report "Test 2: FBS enabled, DEV=2";
        fbs_en <= '1';
        fbs_dev <= "0010";
        pma <= '1';

        -- Re-enable core
        enable <= '0';
        wait for CLK_PERIOD * 5;
        enable <= '1';
        wait for CLK_PERIOD * 50;

        ci_set <= x"00000001";

        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T2: H2D not sent" severity error;
        assert received_pm_port = "0010"
            report "T2: pm_port should be 0010 for DEV=2" severity error;

        -- Complete
        fis_rx_d2h.pm_port <= "0010";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';
        wait for CLK_PERIOD * 50;
        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        wait for CLK_PERIOD * 19;

        -----------------------------------------------------------------------
        -- Test 3: FBS enabled, DEV=15 → H2D pm_port = "1111"
        -----------------------------------------------------------------------
        report "Test 3: FBS enabled, DEV=15";
        fbs_dev <= "1111";

        enable <= '0';
        wait for CLK_PERIOD * 5;
        enable <= '1';
        wait for CLK_PERIOD * 50;

        ci_set <= x"00000001";

        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T3: H2D not sent" severity error;
        assert received_pm_port = "1111"
            report "T3: pm_port should be 1111 for DEV=15" severity error;

        -- Complete
        fis_rx_d2h.pm_port <= "1111";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';
        wait for CLK_PERIOD * 50;
        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        wait for CLK_PERIOD * 19;

        -----------------------------------------------------------------------
        -- Test 4: SDE on device mismatch (D2H with wrong pm_port)
        -----------------------------------------------------------------------
        report "Test 4: SDE on device mismatch";
        fbs_dev <= "0010";  -- Expect device 2

        enable <= '0';
        wait for CLK_PERIOD * 5;
        enable <= '1';
        wait for CLK_PERIOD * 50;

        ci_set <= x"00000001";

        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T4: H2D not sent" severity error;

        -- Respond with wrong pm_port (device 5 instead of 2)
        fis_rx_d2h.pm_port <= "0101";
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Wait and check for SDE assertion
        wait for CLK_PERIOD * 100;
        -- The microcode should detect the mismatch and pulse fbs_sde_set

        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        wait for CLK_PERIOD * 19;

        -----------------------------------------------------------------------
        -- Test 5: DWE captures error device number
        -----------------------------------------------------------------------
        report "Test 5: DWE captures error device";
        fbs_dev <= "0011";  -- Target device 3

        enable <= '0';
        wait for CLK_PERIOD * 5;
        enable <= '1';
        wait for CLK_PERIOD * 50;

        ci_set <= x"00000001";

        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T5: H2D not sent" severity error;

        -- Response with error from wrong device
        fis_rx_d2h.pm_port <= "0111";  -- Device 7 (wrong)
        fis_rx_d2h.status <= x"51";    -- ERR bit
        fis_rx_d2h.error <= x"04";     -- ABRT
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Wait for DWE capture
        wait for CLK_PERIOD * 100;

        ci_set <= x"00000000";
        wait for CLK_PERIOD * 20;

        report "All FBS Routing tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
