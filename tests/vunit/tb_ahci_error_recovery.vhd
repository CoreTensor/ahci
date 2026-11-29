-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_error_recovery.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI error recovery path (port FSM + error latch)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.ahci_pkg.all;

entity tb_ahci_error_recovery is
end entity tb_ahci_error_recovery;

architecture sim of tb_ahci_error_recovery is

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

    -- Error signals (simulated error sources)
    signal engine_is_tfes  : std_logic := '0';
    signal link_error      : std_logic := '0';
    signal frame_error     : std_logic := '0';
    signal fis_error       : std_logic := '0';
    signal fis_write_error : std_logic := '0';

    -- Error latch
    signal error_latch     : std_logic := '0';
    signal error_active    : std_logic;
    signal error_clear     : std_logic;

    -- State
    signal port_state : std_logic_vector(3 downto 0);

    -- State encoding constants (from port FSM)
    constant STATE_RESET          : std_logic_vector(3 downto 0) := "0000";
    constant STATE_IDLE           : std_logic_vector(3 downto 0) := "0001";
    constant STATE_FIS_RX_ENABLE  : std_logic_vector(3 downto 0) := "0011";
    constant STATE_LINK_BRINGUP   : std_logic_vector(3 downto 0) := "0100";
    constant STATE_RUNNING        : std_logic_vector(3 downto 0) := "0101";
    constant STATE_ERROR_RECOVERY : std_logic_vector(3 downto 0) := "0111";

    -- Test control
    signal test_done : boolean := false;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- Error latch (mirrors the logic in ahci_top.vhd)
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or error_clear = '1' then
                error_latch <= '0';
            elsif engine_is_tfes = '1' or
                  link_error = '1' or
                  frame_error = '1' or
                  fis_error = '1' or
                  fis_write_error = '1' then
                error_latch <= '1';
            end if;
        end if;
    end process;
    error_active <= error_latch;

    -- DUT: Port FSM
    u_dut : entity work.ahci_port_fsm
        generic map (
            G_PORT_NUM => 0
        )
        port map (
            clk             => clk,
            rst             => rst,
            cmd_st          => cmd_st,
            cmd_fre         => cmd_fre,
            cmd_clo         => cmd_clo,
            sctl_det        => sctl_det,
            cmd_cr          => cmd_cr,
            cmd_fr          => cmd_fr,
            phy_ready       => phy_ready,
            link_up         => link_up,
            oob_start       => oob_start,
            oob_done        => oob_done,
            det_status      => det_status,
            fis_rx_enable   => fis_rx_enable,
            fis_rx_running  => fis_rx_running,
            cmd_engine_en   => cmd_engine_en,
            cmd_engine_busy => cmd_engine_busy,
            pm_active       => '0',
            pm_wake         => '0',
            error_active    => error_active,
            error_clear     => error_clear,
            pcs_set         => open,
            prcs_set        => open,
            clo_clear_bsy   => open,
            port_state      => port_state
        );

    main : process
    begin
        report "AHCI Error Recovery Testbench Starting";

        -----------------------------------------------------------------------
        -- Setup: reset
        -----------------------------------------------------------------------
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 3;

        assert error_latch = '0'
            report "Error latch should be clear after reset" severity error;

        -----------------------------------------------------------------------
        -- Bring port to RUNNING state via OOB -> FRE -> ST
        -----------------------------------------------------------------------
        report "Bringing port to RUNNING state";

        -- Start OOB
        sctl_det <= SCTL_DET_INIT;
        wait for CLK_PERIOD * 3;
        assert port_state = STATE_LINK_BRINGUP
            report "Expected LINK_BRINGUP after SCTL_DET_INIT" severity error;

        -- Complete OOB
        oob_done <= '1';
        link_up  <= '1';
        phy_ready <= '1';
        wait for CLK_PERIOD * 2;
        oob_done <= '0';
        wait for CLK_PERIOD * 3;

        -- Enable FIS receive
        cmd_fre <= '1';
        wait for CLK_PERIOD * 3;
        fis_rx_running <= '1';
        wait for CLK_PERIOD * 3;

        assert fis_rx_enable = '1'
            report "FIS RX should be enabled" severity error;

        -- Set ST -> RUNNING
        cmd_st <= '1';
        wait for CLK_PERIOD * 5;

        assert port_state = STATE_RUNNING
            report "Expected RUNNING state" severity error;
        assert cmd_cr = '1'
            report "CR should be 1 in RUNNING" severity error;
        assert cmd_engine_en = '1'
            report "Engine should be enabled in RUNNING" severity error;

        -----------------------------------------------------------------------
        -- Test 1: Assert TFES error -> PORT_ERROR_RECOVERY
        -----------------------------------------------------------------------
        report "Test 1: TFES error triggers error recovery";
        engine_is_tfes <= '1';
        wait for CLK_PERIOD * 2;
        engine_is_tfes <= '0';

        -- Error latch should be set
        assert error_latch = '1'
            report "Error latch should be set after TFES" severity error;

        -- Wait for FSM to enter ERROR_RECOVERY
        wait for CLK_PERIOD * 5;
        assert port_state = STATE_ERROR_RECOVERY
            report "Expected ERROR_RECOVERY after error" severity error;

        -----------------------------------------------------------------------
        -- Test 2: Clear ST -> PORT_IDLE + error_clear pulse
        -----------------------------------------------------------------------
        report "Test 2: ST clear triggers recovery";
        cmd_st <= '0';
        -- Also clear FRE to ensure we reach IDLE (not FIS_RX_ENABLE)
        cmd_fre <= '0';
        fis_rx_running <= '0';
        wait for CLK_PERIOD * 5;

        -- error_clear should have pulsed, clearing the latch
        assert error_latch = '0'
            report "Error latch should be cleared after error_clear" severity error;

        assert port_state = STATE_IDLE
            report "Expected IDLE after ST cleared in error recovery" severity error;

        -----------------------------------------------------------------------
        -- Bring port back to RUNNING for next test
        -----------------------------------------------------------------------
        report "Re-entering RUNNING state";
        cmd_fre <= '1';
        wait for CLK_PERIOD * 3;
        fis_rx_running <= '1';
        wait for CLK_PERIOD * 3;

        cmd_st <= '1';
        wait for CLK_PERIOD * 5;

        assert port_state = STATE_RUNNING
            report "Expected RUNNING state again" severity error;

        -----------------------------------------------------------------------
        -- Test 3: Link loss -> PORT_ERROR_RECOVERY
        -----------------------------------------------------------------------
        report "Test 3: Link loss triggers error recovery";
        link_up <= '0';
        wait for CLK_PERIOD * 5;

        assert port_state = STATE_ERROR_RECOVERY
            report "Expected ERROR_RECOVERY after link loss" severity error;
        assert det_status = DET_NO_DEVICE
            report "DET should be NO_DEVICE after link loss" severity error;

        -----------------------------------------------------------------------
        -- Test 4: COMRESET recovery from error state
        -----------------------------------------------------------------------
        report "Test 4: COMRESET recovery";
        sctl_det <= SCTL_DET_NONE;
        wait for CLK_PERIOD * 2;
        sctl_det <= SCTL_DET_INIT;
        wait for CLK_PERIOD * 5;

        assert port_state = STATE_LINK_BRINGUP
            report "Expected LINK_BRINGUP after COMRESET in error recovery" severity error;

        -- Complete OOB
        cmd_fre <= '1';
        link_up <= '1';
        oob_done <= '1';
        wait for CLK_PERIOD * 2;
        oob_done <= '0';
        wait for CLK_PERIOD * 3;
        fis_rx_running <= '1';
        wait for CLK_PERIOD * 3;

        -- Verify we can get back to FIS_RX_ENABLE
        assert fis_rx_enable = '1'
            report "FIS RX should be enabled after COMRESET recovery" severity error;

        -----------------------------------------------------------------------
        -- Test 5: Multiple error sources latch correctly
        -----------------------------------------------------------------------
        report "Test 5: Multiple error sources";
        -- Get back to RUNNING
        cmd_st <= '1';
        wait for CLK_PERIOD * 5;
        assert port_state = STATE_RUNNING
            report "Expected RUNNING for multi-error test" severity error;

        -- Fire link_error
        link_error <= '1';
        wait for CLK_PERIOD * 2;
        link_error <= '0';
        assert error_latch = '1'
            report "Error latch should set on link_error" severity error;

        -- FSM enters error recovery
        wait for CLK_PERIOD * 5;
        assert port_state = STATE_ERROR_RECOVERY
            report "Expected ERROR_RECOVERY after link_error" severity error;

        -- Clear via ST
        cmd_st <= '0';
        cmd_fre <= '0';
        fis_rx_running <= '0';
        wait for CLK_PERIOD * 5;
        assert error_latch = '0'
            report "Error latch should clear after ST clear" severity error;

        report "All error recovery tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
