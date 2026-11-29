-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_port_engine.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI port engine with microcode-driven command execution

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;

entity tb_ahci_port_engine is
end entity tb_ahci_port_engine;

architecture sim of tb_ahci_port_engine is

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

    -- Interrupt interface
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

    -- SATA interface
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

    -- Test control
    signal test_done : boolean := false;
    signal h2d_received : std_logic := '0';
    signal received_command : std_logic_vector(7 downto 0) := (others => '0');

    -- DMA responder state
    signal dma_resp_phase : natural := 0;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT
    u_dut : entity work.ahci_port_engine
        generic map (
            G_PORT_NUM => 0
        )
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
            pma              => '0',
            fbs_en           => '0',
            fbs_dev          => "0000",
            fbs_sde_set      => open,
            fbs_dwe_out      => open,
            is_ipms          => open,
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

    -- DMA responder: simulates memory subsystem
    -- Returns command header on first request, command FIS on second
    dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last <= '0';
                dma_resp_phase <= 0;
            else
                -- Default: deassert
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last <= '0';

                case dma_resp_phase is
                    when 0 =>
                        -- Waiting for request
                        if dma_cmd_req = '1' then
                            dma_cmd_grant <= '1';
                            dma_resp_phase <= 1;
                        end if;

                    when 1 =>
                        -- Determine response based on address
                        if unsigned(dma_cmd_addr(31 downto 0)) >= x"00300000" then
                            -- Command FIS fetch: return H2D FIS
                            -- DW0: type=0x27, C=1(bit15), cmd=0xEC(IDENTIFY), features_lo=0
                            -- DW1: lba_lo=0, device=0
                            -- DW2: lba_hi=0, features_hi=0
                            -- DW3: count=0, icc=0, control=0
                            dma_cmd_data <= x"00000000_00000000_00000000_00EC8027";
                        else
                            -- Command header fetch: return header
                            -- DW0: CFL=5 (5 dwords), PRDTL=0 (no PRDT)
                            -- DW1: PRDBC=0
                            -- DW2: CTBA_LO=0x00300000
                            -- DW3: CTBA_HI=0x00000000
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

    -- FIS TX monitor: accepts H2D FIS after 1-cycle delay
    fis_tx_monitor : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fis_tx_h2d_ready <= '0';
                h2d_received <= '0';
            else
                fis_tx_h2d_ready <= '0';
                if fis_tx_h2d_valid = '1' and fis_tx_h2d_ready = '0' then
                    fis_tx_h2d_ready <= '1';
                    h2d_received <= '1';
                    received_command <= fis_tx_h2d.command;
                end if;
            end if;
        end if;
    end process;

    main : process
    begin
        report "AHCI Port Engine Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Test 1: Idle state
        report "Test 1: Idle state after reset";
        assert busy = '0'
            report "Engine should not be busy after reset" severity error;
        assert tfd_sts = x"50"
            report "TFD.STS should be DRDY after reset" severity error;

        -- Test 2: Enable engine
        report "Test 2: Enable engine";
        enable <= '1';
        wait for CLK_PERIOD * 2;

        -- Test 3: Issue command via CI (keep CI set - simulating HW register behavior)
        report "Test 3: Issue command (slot 0)";
        ci_set <= x"00000001";  -- Set CI bit 0

        -- Wait for H2D FIS transmission (microcode needs many cycles to:
        -- read CI, scan slots, DMA fetch header, DMA fetch FIS, build FIS, send)
        report "Test 4: Wait for H2D FIS";
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "H2D FIS not transmitted within 1000 cycles" severity error;
        assert received_command = x"EC"
            report "Wrong command (expected IDENTIFY 0xEC, got " &
                   integer'image(to_integer(unsigned(received_command))) & ")"
            severity error;

        -- Test 5: Simulate D2H response (success)
        report "Test 5: Simulate D2H response";
        fis_rx_d2h.fis_type <= x"34";
        fis_rx_d2h.status <= x"50";  -- DRDY, no error
        fis_rx_d2h.error <= x"00";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Wait for microcode to process D2H and complete
        for i in 0 to 600 loop
            wait until rising_edge(clk);
            exit when ci_clear /= x"00000000";
        end loop;

        -- Test 6: CI should clear on completion
        report "Test 6: CI clear and TFD update";
        assert ci_clear(0) = '1'
            report "CI bit 0 should be cleared" severity error;
        assert tfd_sts = x"50"
            report "TFD.STS should reflect D2H status" severity error;
        assert tfd_err = x"00"
            report "TFD.ERR should be 0" severity error;

        -- Clear CI (simulating register logic)
        ci_set <= x"00000000";
        wait for CLK_PERIOD * 10;

        -- Test 7: Async D2H FIS in idle state
        report "Test 7: Async D2H in idle";
        fis_rx_d2h.fis_type <= x"34";
        fis_rx_d2h.status <= x"51";  -- ERR bit set
        fis_rx_d2h.error <= x"04";   -- ABRT error
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';
        wait for CLK_PERIOD * 5;
        assert tfd_sts = x"51"
            report "TFD.STS should reflect async D2H" severity error;
        assert tfd_err = x"04"
            report "TFD.ERR should reflect async D2H" severity error;

        -- Test 8: SDB FIS interrupt
        report "Test 8: SDB interrupt";
        fis_rx_sdb.fis_type <= x"A1";
        fis_rx_sdb.status_hi <= "101";
        fis_rx_sdb.status_lo <= "001";
        fis_rx_sdb_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_sdb_valid <= '0';
        wait for CLK_PERIOD * 3;

        report "All port engine tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
