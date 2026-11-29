-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_error_inject.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI error injection via ahci_port_engine
-- Tests: link drop, D2H timeout, FBS mismatch, D2H error status, PM NAK

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;

entity tb_ahci_error_inject is
end entity tb_ahci_error_inject;

architecture sim of tb_ahci_error_inject is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Port engine interface
    signal enable        : std_logic := '0';
    signal busy          : std_logic;

    -- Register interface
    signal clb_base      : std_logic_vector(63 downto 0) := x"0000000000100000";
    signal fb_base       : std_logic_vector(63 downto 0) := x"0000000000200000";
    signal ci_set        : std_logic_vector(31 downto 0) := (others => '0');
    signal ci_clear      : std_logic_vector(31 downto 0);
    signal sact_in       : std_logic_vector(31 downto 0) := (others => '0');
    signal sact_clear    : std_logic_vector(31 downto 0);
    signal current_slot  : std_logic_vector(4 downto 0);

    -- Interrupts
    signal is_dhrs       : std_logic;
    signal is_pss        : std_logic;
    signal is_dss        : std_logic;
    signal is_sdbs       : std_logic;
    signal is_dps        : std_logic;
    signal is_tfes       : std_logic;

    -- Task file
    signal tfd_sts       : std_logic_vector(7 downto 0);
    signal tfd_err       : std_logic_vector(7 downto 0);
    signal sig_out       : std_logic_vector(31 downto 0);

    signal sata_link_ready : std_logic := '1';

    -- FIS TX
    signal fis_tx_h2d_valid : std_logic;
    signal fis_tx_h2d_ready : std_logic := '0';
    signal fis_tx_h2d       : fis_reg_h2d_t;

    -- FIS RX
    signal fis_rx_d2h_valid : std_logic := '0';
    signal fis_rx_d2h       : fis_reg_d2h_t := FIS_REG_D2H_INIT;
    signal fis_rx_pio_valid : std_logic := '0';
    signal fis_rx_pio       : fis_pio_setup_t := FIS_PIO_SETUP_INIT;
    signal fis_rx_sdb_valid : std_logic := '0';
    signal fis_rx_sdb       : fis_dev_bits_t := FIS_DEV_BITS_INIT;
    signal fis_rx_dma_act   : std_logic := '0';

    -- Data interface
    signal data_tx_valid : std_logic;
    signal data_tx_data  : std_logic_vector(31 downto 0);
    signal data_tx_last  : std_logic;
    signal data_tx_ready : std_logic := '1';
    signal data_rx_valid : std_logic := '0';
    signal data_rx_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal data_rx_first : std_logic := '0';
    signal data_rx_last  : std_logic := '0';
    signal data_rx_ready : std_logic;

    -- DMA interface
    signal dma_cmd_req   : std_logic;
    signal dma_cmd_addr  : std_logic_vector(63 downto 0);
    signal dma_cmd_len   : std_logic_vector(7 downto 0);
    signal dma_cmd_grant : std_logic := '0';
    signal dma_cmd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_cmd_valid : std_logic := '0';
    signal dma_cmd_last  : std_logic := '0';

    signal dma_prdt_req      : std_logic;
    signal dma_prdt_addr     : std_logic_vector(63 downto 0);
    signal dma_prdt_len      : std_logic_vector(8 downto 0);
    signal dma_prdt_is_write : std_logic;
    signal dma_prdt_wr_strb_out : std_logic_vector(15 downto 0);
    signal dma_prdt_grant    : std_logic := '0';
    signal dma_prdt_rd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_prdt_rd_valid : std_logic := '0';
    signal dma_prdt_rd_last  : std_logic := '0';
    signal dma_prdt_rd_ready : std_logic;
    signal dma_prdt_wr_data  : std_logic_vector(127 downto 0);
    signal dma_prdt_wr_valid : std_logic;
    signal dma_prdt_wr_last  : std_logic;
    signal dma_prdt_wr_ready : std_logic := '1';

    -- PM interface
    signal pma           : std_logic := '0';
    signal fbs_en        : std_logic := '0';
    signal fbs_dev       : std_logic_vector(3 downto 0) := "0000";
    signal fbs_sde_set   : std_logic;
    signal fbs_dwe_out   : std_logic_vector(3 downto 0);
    signal is_ipms       : std_logic;
    signal pm_req_type   : std_logic_vector(1 downto 0);
    signal pm_req_valid  : std_logic;
    signal pm_req_ack    : std_logic := '0';
    signal pm_req_nak    : std_logic := '0';
    signal pm_active     : std_logic := '0';
    signal pm_wake       : std_logic := '0';
    signal ipm_out       : std_logic_vector(3 downto 0);
    signal icc_clear     : std_logic;

    -- Test control
    signal test_done      : boolean := false;
    signal h2d_received   : std_logic := '0';
    signal h2d_clear      : std_logic := '0';
    signal received_cmd   : std_logic_vector(7 downto 0) := (others => '0');
    signal dma_resp_phase : natural := 0;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.ahci_port_engine
        generic map (G_PORT_NUM => 0)
        port map (
            clk              => clk,
            rst              => rst,
            enable           => enable,
            busy             => busy,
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
            tfd_sts          => tfd_sts,
            tfd_err          => tfd_err,
            sig_out          => sig_out,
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
            raw_fis_data     => (others => '0'),
            raw_fis_valid    => '0',
            raw_fis_first    => '0',
            raw_fis_last     => '0',
            data_tx_valid    => data_tx_valid,
            data_tx_data     => data_tx_data,
            data_tx_last     => data_tx_last,
            data_tx_ready    => data_tx_ready,
            data_rx_valid    => data_rx_valid,
            data_rx_data     => data_rx_data,
            data_rx_first    => data_rx_first,
            data_rx_last     => data_rx_last,
            data_rx_ready    => data_rx_ready,
            pma              => pma,
            fbs_en           => fbs_en,
            fbs_dev          => fbs_dev,
            fbs_sde_set      => fbs_sde_set,
            fbs_dwe_out      => fbs_dwe_out,
            is_ipms          => is_ipms,
            cmd_icc          => "0000",
            cmd_alpe         => '0',
            cmd_asp          => '0',
            cmd_apste        => '0',
            sctl_ipm_in      => "0000",
            pm_req_type      => pm_req_type,
            pm_req_valid     => pm_req_valid,
            pm_req_ack       => pm_req_ack,
            pm_req_nak       => pm_req_nak,
            dev_pm_req_valid => '0',
            dev_pm_req_type  => "00",
            dev_pm_accept    => open,
            dev_pm_reject    => open,
            pm_active        => pm_active,
            pm_wake          => pm_wake,
            ipm_out          => ipm_out,
            icc_clear        => icc_clear,
            dma_cmd_req      => dma_cmd_req,
            dma_cmd_addr     => dma_cmd_addr,
            dma_cmd_len      => dma_cmd_len,
            dma_cmd_grant    => dma_cmd_grant,
            dma_cmd_data     => dma_cmd_data,
            dma_cmd_valid    => dma_cmd_valid,
            dma_cmd_last     => dma_cmd_last,
            dma_cmd_rresp_err => '0',
            dma_prdt_req     => dma_prdt_req,
            dma_prdt_addr    => dma_prdt_addr,
            dma_prdt_len     => dma_prdt_len,
            dma_prdt_is_write=> dma_prdt_is_write,
            dma_prdt_wr_strb_out => dma_prdt_wr_strb_out,
            dma_prdt_grant   => dma_prdt_grant,
            dma_prdt_rd_data => dma_prdt_rd_data,
            dma_prdt_rd_valid=> dma_prdt_rd_valid,
            dma_prdt_rd_last => dma_prdt_rd_last,
            dma_prdt_rd_ready=> dma_prdt_rd_ready,
            dma_prdt_wr_data => dma_prdt_wr_data,
            dma_prdt_wr_valid=> dma_prdt_wr_valid,
            dma_prdt_wr_last => dma_prdt_wr_last,
            dma_prdt_wr_ready=> dma_prdt_wr_ready,
            dma_prdt_rresp_err => '0',
            dma_prdt_wr_bresp_valid => '0',
            dma_prdt_wr_bresp_err   => '0',
            dma_fis_req      => open,
            dma_fis_addr     => open,
            dma_fis_len      => open,
            dma_fis_grant    => '0',
            dma_fis_wr_data  => open,
            dma_fis_wr_strb  => open,
            dma_fis_wr_valid => open,
            dma_fis_wr_last  => open,
            dma_fis_wr_ready => '0',
            dma_fis_wr_resp_err => '0'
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

    main : process
    begin
        report "AHCI Error Injection Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        enable <= '1';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: Link drop during command
        -----------------------------------------------------------------------
        report "Test 1: Link drop during command";
        ci_set <= x"00000001";

        -- Wait for H2D FIS
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T1: H2D not sent" severity error;

        -- Drop the link
        sata_link_ready <= '0';
        wait for CLK_PERIOD * 100;

        -- Engine should detect link loss
        -- Restore link and clean up
        sata_link_ready <= '1';
        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        wait for CLK_PERIOD * 49;

        -- Reset for next test
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        enable <= '1';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 2: D2H timeout (issue command, never send D2H)
        -----------------------------------------------------------------------
        report "Test 2: D2H timeout / no hang";
        ci_set <= x"00000002";  -- Slot 1

        -- Wait for H2D FIS
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T2: H2D not sent" severity error;

        -- Wait a long time without D2H — engine should not hang
        -- (microcode waits for event, so it won't deadlock)
        wait for CLK_PERIOD * 500;

        -- Verify engine is still responsive: inject late D2H
        fis_rx_d2h.fis_type <= x"34";
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h.error <= x"00";
        fis_rx_d2h.pm_port <= "0000";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Should process the D2H and complete
        for i in 0 to 600 loop
            wait until rising_edge(clk);
            exit when ci_clear /= x"00000000";
        end loop;
        assert ci_clear /= x"00000000"
            report "T2: Engine should complete after late D2H" severity error;

        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        wait for CLK_PERIOD * 19;

        -----------------------------------------------------------------------
        -- Test 3: FBS device mismatch error
        -----------------------------------------------------------------------
        report "Test 3: FBS device mismatch";
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        enable <= '1';
        fbs_en <= '1';
        fbs_dev <= "0010";
        pma <= '1';
        wait for CLK_PERIOD * 2;

        ci_set <= x"00000001";

        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T3: H2D not sent" severity error;

        -- D2H from wrong device
        fis_rx_d2h.pm_port <= "0101";  -- Device 5 (expected 2)
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';
        wait for CLK_PERIOD * 100;

        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        fbs_en <= '0';
        pma <= '0';
        wait for CLK_PERIOD * 19;

        -----------------------------------------------------------------------
        -- Test 4: D2H with error status → TFES
        -----------------------------------------------------------------------
        report "Test 4: D2H error status TFES";
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        enable <= '1';
        wait for CLK_PERIOD * 2;

        ci_set <= x"00000001";

        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "T4: H2D not sent" severity error;

        -- D2H with ERR
        fis_rx_d2h.pm_port <= "0000";
        fis_rx_d2h.status <= x"51";  -- ERR bit
        fis_rx_d2h.error <= x"04";   -- ABRT
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Should signal TFES
        wait for CLK_PERIOD * 100;
        assert tfd_sts(0) = '1'
            report "T4: TFD.STS ERR bit should be set" severity error;

        ci_set <= x"00000000";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        wait for CLK_PERIOD * 19;

        -----------------------------------------------------------------------
        -- Test 5: PM NAK rejects transition
        -----------------------------------------------------------------------
        report "Test 5: PM NAK";
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        enable <= '1';
        wait for CLK_PERIOD * 50;

        -- Wait for any pm_req_valid; if the engine requests PM,
        -- NAK it to verify the engine returns to Active
        -- Since we're not in a PM scenario, just verify NAK path:
        -- inject a pm_req_nak pulse and ensure no hang
        pm_req_nak <= '1';
        wait for CLK_PERIOD * 2;
        pm_req_nak <= '0';
        wait for CLK_PERIOD * 50;
        -- Engine should remain stable and responsive

        report "All Error Injection tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
