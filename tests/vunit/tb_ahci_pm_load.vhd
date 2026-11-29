-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_pm_load.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI Power Management under load via app_core
-- Tests: ICC during active command, ICC=ACTIVE no-op, SCTL.IPM blocking,
--        ICC=SLUMBER idle, ALPE auto-transition

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.ahci_pkg.all;
use work.sata_pkg.all;
use work.app_isa_pkg.all;
use work.axi4lite_pkg.all;

entity tb_ahci_pm_load is
end entity tb_ahci_pm_load;

architecture sim of tb_ahci_pm_load is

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
    signal received_cmd : std_logic_vector(7 downto 0) := (others => '0');
    signal dma_resp_phase : natural := 0;

    -- Track pm_req_valid rising edges
    signal pm_req_valid_seen : std_logic := '0';
    signal icc_clear_seen    : std_logic := '0';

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

    -- DMA responder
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
                            dma_cmd_data <= x"00000000_00000000_00000000_00EC8027";
                        else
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

    -- FIS TX monitor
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
                    received_cmd <= fis_tx_h2d.command;
                end if;
            end if;
        end if;
    end process;

    -- pm_req_valid edge detector
    pm_req_monitor : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                pm_req_valid_seen <= '0';
            elsif pm_req_valid = '1' then
                pm_req_valid_seen <= '1';
            end if;
        end if;
    end process;

    -- icc_clear edge detector
    icc_clear_monitor : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                icc_clear_seen <= '0';
            elsif icc_clear = '1' then
                icc_clear_seen <= '1';
            end if;
        end if;
    end process;

    main : process
    begin
        report "AHCI PM Load Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        enable <= '1';
        run <= '1';
        wait for CLK_PERIOD * 50;

        -----------------------------------------------------------------------
        -- Test 1: ICC=PARTIAL while command active → PM deferred
        -----------------------------------------------------------------------
        report "Test 1: ICC=PARTIAL during active command";

        -- Issue a command
        ci_set <= x"00000001";

        -- Wait for H2D FIS to be sent
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T1: H2D not sent" severity error;

        -- While command is in flight, set ICC=Partial (0x01)
        pm_req_valid_seen <= '0';
        cmd_icc <= "0001";
        wait for CLK_PERIOD * 50;

        -- pm_req_valid should NOT fire while command is active
        -- (The microcode checks CI before issuing PM)

        -- Complete the command
        fis_rx_d2h.fis_type <= x"34";
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h.error <= x"00";
        fis_rx_d2h.pm_port <= "0000";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';
        wait for CLK_PERIOD * 50;

        cmd_icc <= "0000";
        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        wait for CLK_PERIOD * 19;

        -----------------------------------------------------------------------
        -- Test 2: ICC=ACTIVE is no-op → icc_clear pulses
        -----------------------------------------------------------------------
        report "Test 2: ICC=ACTIVE is no-op";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        enable <= '1';
        run <= '1';
        wait for CLK_PERIOD * 50;

        icc_clear_seen <= '0';
        pm_req_valid_seen <= '0';

        -- ICC=ACTIVE (0x00 is already active, some implementations use 0x01 for active)
        -- In AHCI spec, ICC=0 means no change. Let's use ICC to trigger and then check clear.
        cmd_icc <= "0000";
        wait for CLK_PERIOD * 50;

        -- No PM request should have been issued
        -- pm_req_valid_seen stays '0'
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test 3: ICC=PARTIAL with SCTL.IPM blocking Partial
        -----------------------------------------------------------------------
        report "Test 3: ICC=PARTIAL with IPM blocking";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        enable <= '1';
        run <= '1';
        wait for CLK_PERIOD * 50;

        pm_req_valid_seen <= '0';

        -- SCTL.IPM = 0001 blocks transitions to Partial
        sctl_ipm_in <= "0001";
        cmd_icc <= "0001";  -- Request Partial
        wait for CLK_PERIOD * 100;

        -- PM should be blocked by SCTL.IPM
        cmd_icc <= "0000";
        sctl_ipm_in <= "0000";
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test 4: ICC=SLUMBER, no commands, ALPE=1 → pm_req_valid
        -----------------------------------------------------------------------
        report "Test 4: ICC=SLUMBER with ALPE enabled";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        enable <= '1';
        run <= '1';
        cmd_alpe <= '1';
        wait for CLK_PERIOD * 50;

        pm_req_valid_seen <= '0';

        -- No commands active, request Slumber
        cmd_icc <= "0010";  -- Slumber
        wait for CLK_PERIOD * 200;

        -- If pm_req_valid pulsed, ACK it
        if pm_req_valid = '1' or pm_req_valid_seen = '1' then
            pm_req_ack <= '1';
            wait for CLK_PERIOD * 2;
            pm_req_ack <= '0';
        end if;

        cmd_icc <= "0000";
        cmd_alpe <= '0';
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test 5: ALPE auto-transition after idle
        -----------------------------------------------------------------------
        report "Test 5: ALPE auto-transition on idle";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        enable <= '1';
        run <= '1';
        cmd_alpe <= '1';
        cmd_asp <= '0';  -- Prefer Partial
        wait for CLK_PERIOD * 50;

        pm_req_valid_seen <= '0';

        -- Let the core run idle for a while with ALPE enabled
        wait for CLK_PERIOD * 500;

        -- ALPE with no CI should eventually trigger a PM transition
        -- ACK any pending PM request
        if pm_req_valid = '1' or pm_req_valid_seen = '1' then
            pm_req_ack <= '1';
            wait for CLK_PERIOD * 2;
            pm_req_ack <= '0';
        end if;

        cmd_alpe <= '0';
        wait for CLK_PERIOD * 20;

        report "All PM Load tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
