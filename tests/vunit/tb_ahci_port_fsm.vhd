-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_port_fsm.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI port FSM state transitions

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.ahci_pkg.all;

entity tb_ahci_port_fsm is
end entity tb_ahci_port_fsm;

architecture sim of tb_ahci_port_fsm is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Register inputs
    signal cmd_st   : std_logic := '0';
    signal cmd_fre  : std_logic := '0';
    signal cmd_clo  : std_logic := '0';
    signal sctl_det : std_logic_vector(3 downto 0) := "0000";

    -- Register outputs
    signal cmd_cr : std_logic;
    signal cmd_fr : std_logic;

    -- PHY/Link status
    signal phy_ready : std_logic := '0';
    signal link_up   : std_logic := '0';

    -- OOB control
    signal oob_start : std_logic;
    signal oob_done  : std_logic := '0';

    -- Device detection
    signal det_status : std_logic_vector(3 downto 0);

    -- FIS receive
    signal fis_rx_enable  : std_logic;
    signal fis_rx_running : std_logic := '0';

    -- Command engine
    signal cmd_engine_en   : std_logic;
    signal cmd_engine_busy : std_logic := '0';

    -- Error
    signal error_active : std_logic := '0';
    signal error_clear  : std_logic;

    -- Hot plug / CLO
    signal pcs_set       : std_logic;
    signal prcs_set      : std_logic;
    signal clo_clear_bsy : std_logic;

    -- State
    signal port_state : std_logic_vector(3 downto 0);

    -- Test control
    signal test_done : boolean := false;

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT
    u_dut : entity work.ahci_port_fsm
        generic map (
            G_PORT_NUM => 0
        )
        port map (
            clk            => clk,
            rst            => rst,
            cmd_st         => cmd_st,
            cmd_fre        => cmd_fre,
            cmd_clo        => cmd_clo,
            sctl_det       => sctl_det,
            cmd_cr         => cmd_cr,
            cmd_fr         => cmd_fr,
            phy_ready      => phy_ready,
            link_up        => link_up,
            oob_start      => oob_start,
            oob_done       => oob_done,
            det_status     => det_status,
            fis_rx_enable  => fis_rx_enable,
            fis_rx_running => fis_rx_running,
            cmd_engine_en  => cmd_engine_en,
            cmd_engine_busy=> cmd_engine_busy,
            pm_active      => '0',
            pm_wake        => '0',
            error_active   => error_active,
            error_clear    => error_clear,
            pcs_set        => pcs_set,
            prcs_set       => prcs_set,
            clo_clear_bsy  => clo_clear_bsy,
            port_state     => port_state
        );

    -- Test process
    main : process
    begin
        report "AHCI Port FSM Testbench Starting";

        -- Test reset state
        rst <= '1';
        wait for CLK_PERIOD * 5;

        assert cmd_cr = '0' report "CR should be 0 in reset" severity error;
        assert cmd_fr = '0' report "FR should be 0 in reset" severity error;
        assert cmd_engine_en = '0' report "Engine should be disabled in reset" severity error;

        rst <= '0';
        wait for CLK_PERIOD * 5;

        -- Test OOB sequence
        report "Testing OOB sequence";
        sctl_det <= SCTL_DET_INIT;
        wait for CLK_PERIOD * 2;

        -- Wait for OOB to start
        wait for CLK_PERIOD * 10;

        -- Simulate OOB completion
        oob_done <= '1';
        link_up <= '1';
        phy_ready <= '1';
        wait for CLK_PERIOD * 2;
        oob_done <= '0';
        wait for CLK_PERIOD * 5;

        -- Test FRE before ST
        report "Testing FRE/ST sequence";
        cmd_fre <= '1';
        wait for CLK_PERIOD * 5;

        fis_rx_running <= '1';
        wait for CLK_PERIOD * 5;

        assert fis_rx_enable = '1' report "FIS RX should be enabled" severity error;

        -- Set ST
        cmd_st <= '1';
        wait for CLK_PERIOD * 10;

        assert cmd_engine_en = '1' report "Engine should be enabled" severity error;

        -- Test CLO: assert CLO while RUNNING -> clo_clear_bsy pulse
        report "Testing CLO (Command List Override)";
        cmd_clo <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert clo_clear_bsy = '1'
            report "clo_clear_bsy should pulse on CLO" severity error;
        cmd_clo <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert clo_clear_bsy = '0'
            report "clo_clear_bsy should deassert after CLO cleared" severity error;

        -- Test PCS: link_up toggle -> pcs_set pulse
        report "Testing PCS (port connect change)";
        link_up <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert pcs_set = '1'
            report "pcs_set should pulse on link_up fall" severity error;
        wait until rising_edge(clk);
        assert pcs_set = '0'
            report "pcs_set should be single-cycle" severity error;

        -- Test PRCS: phy_ready toggle -> prcs_set pulse
        report "Testing PRCS (PhyRdy change)";
        phy_ready <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert prcs_set = '1'
            report "prcs_set should pulse on phy_ready fall" severity error;
        wait until rising_edge(clk);
        assert prcs_set = '0'
            report "prcs_set should be single-cycle" severity error;

        report "All tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
