-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_hotplug.vhd
-- Standard: VHDL-2008
-- Testbench for hot plug interrupt generation (PCS, PRCS) in port FSM

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.ahci_pkg.all;

entity tb_ahci_hotplug is
end entity tb_ahci_hotplug;

architecture sim of tb_ahci_hotplug is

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

    -- State encoding
    constant STATE_IDLE           : std_logic_vector(3 downto 0) := "0001";
    constant STATE_RUNNING        : std_logic_vector(3 downto 0) := "0101";
    constant STATE_ERROR_RECOVERY : std_logic_vector(3 downto 0) := "0111";
    constant STATE_LINK_BRINGUP   : std_logic_vector(3 downto 0) := "0100";

    signal test_done : boolean := false;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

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

    main : process
    begin
        report "AHCI Hot Plug Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 3;

        -------------------------------------------------------------------
        -- Test 1: link_up rise -> PCS pulse
        -------------------------------------------------------------------
        report "Test 1: link_up rise -> PCS";
        link_up <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert pcs_set = '1'
            report "PCS should pulse on link_up rise" severity error;
        wait until rising_edge(clk);
        assert pcs_set = '0'
            report "PCS should be single-cycle" severity error;

        -------------------------------------------------------------------
        -- Test 2: phy_ready rise -> PRCS pulse
        -------------------------------------------------------------------
        report "Test 2: phy_ready rise -> PRCS";
        phy_ready <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert prcs_set = '1'
            report "PRCS should pulse on phy_ready rise" severity error;
        wait until rising_edge(clk);
        assert prcs_set = '0'
            report "PRCS should be single-cycle" severity error;

        -------------------------------------------------------------------
        -- Test 3: link_up fall -> PCS pulse again
        -------------------------------------------------------------------
        report "Test 3: link_up fall -> PCS";
        link_up <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert pcs_set = '1'
            report "PCS should pulse on link_up fall" severity error;
        wait until rising_edge(clk);
        assert pcs_set = '0'
            report "PCS should be single-cycle on fall" severity error;

        -------------------------------------------------------------------
        -- Test 4: phy_ready fall -> PRCS pulse again
        -------------------------------------------------------------------
        report "Test 4: phy_ready fall -> PRCS";
        phy_ready <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert prcs_set = '1'
            report "PRCS should pulse on phy_ready fall" severity error;
        wait until rising_edge(clk);
        assert prcs_set = '0'
            report "PRCS should be single-cycle on fall" severity error;

        -------------------------------------------------------------------
        -- Test 5: Running port -> link loss -> PCS + error recovery
        -------------------------------------------------------------------
        report "Test 5: Running port link loss";
        -- Bring to RUNNING: OOB -> FRE -> ST
        sctl_det <= SCTL_DET_INIT;
        wait for CLK_PERIOD * 3;
        oob_done <= '1';
        link_up <= '1';
        phy_ready <= '1';
        wait for CLK_PERIOD * 2;
        oob_done <= '0';
        wait for CLK_PERIOD * 3;

        cmd_fre <= '1';
        wait for CLK_PERIOD * 3;
        fis_rx_running <= '1';
        wait for CLK_PERIOD * 3;
        cmd_st <= '1';
        wait for CLK_PERIOD * 5;

        assert port_state = STATE_RUNNING
            report "Expected RUNNING before link loss test" severity error;

        -- Drop link
        link_up <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert pcs_set = '1'
            report "PCS should pulse on link loss in RUNNING" severity error;

        wait for CLK_PERIOD * 5;
        assert port_state = STATE_ERROR_RECOVERY
            report "Expected ERROR_RECOVERY after link loss" severity error;
        assert det_status = DET_NO_DEVICE
            report "DET should be NO_DEVICE after link loss" severity error;

        -------------------------------------------------------------------
        -- Test 6: Error recovery -> COMRESET -> link restored
        -------------------------------------------------------------------
        report "Test 6: COMRESET recovery after link loss";
        cmd_st <= '0';
        cmd_fre <= '0';
        fis_rx_running <= '0';
        wait for CLK_PERIOD * 3;

        -- Issue COMRESET
        sctl_det <= SCTL_DET_NONE;
        wait for CLK_PERIOD * 2;
        sctl_det <= SCTL_DET_INIT;
        wait for CLK_PERIOD * 5;
        assert port_state = STATE_LINK_BRINGUP
            report "Expected LINK_BRINGUP after COMRESET" severity error;

        -- Complete OOB with link restored
        link_up <= '1';
        phy_ready <= '1';
        oob_done <= '1';
        wait for CLK_PERIOD * 2;
        oob_done <= '0';
        wait for CLK_PERIOD * 3;

        assert det_status = DET_DEV_PHY_COMM
            report "DET should be DEV_PHY_COMM after recovery" severity error;

        -------------------------------------------------------------------
        -- Test 7: Cold attach (no link -> link rises)
        -------------------------------------------------------------------
        report "Test 7: Cold attach";
        -- Reset to clean state
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 3;

        -- No link initially, then link appears
        link_up <= '0';
        phy_ready <= '0';
        wait for CLK_PERIOD * 3;

        link_up <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        assert pcs_set = '1'
            report "PCS should pulse on cold attach" severity error;

        report "All hot plug tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
