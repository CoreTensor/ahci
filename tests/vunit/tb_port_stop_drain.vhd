-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_port_stop_drain.vhd
-- Standard: VHDL-2008
-- Port stop drain and timeout in ahci_port_fsm
-- Tests: normal drain, reversed drain, timeout, FRE clear during STOPPING

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.ahci_pkg.all;

entity tb_port_stop_drain is
end entity tb_port_stop_drain;

architecture sim of tb_port_stop_drain is

    constant CLK_PERIOD   : time := 10 ns;
    constant TIMEOUT_VAL  : unsigned(25 downto 0) := to_unsigned(100, 26);

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- From registers
    signal cmd_st          : std_logic := '0';
    signal cmd_fre         : std_logic := '0';
    signal cmd_clo         : std_logic := '0';
    signal sctl_det        : std_logic_vector(3 downto 0) := (others => '0');

    -- To registers
    signal cmd_cr          : std_logic;
    signal cmd_fr          : std_logic;

    -- PHY/Link
    signal phy_ready       : std_logic := '0';
    signal link_up         : std_logic := '0';

    -- OOB
    signal oob_start       : std_logic;
    signal oob_done        : std_logic := '0';

    -- Status
    signal det_status      : std_logic_vector(3 downto 0);
    signal port_state      : std_logic_vector(3 downto 0);

    -- FIS receive
    signal fis_rx_enable   : std_logic;
    signal fis_rx_running  : std_logic := '0';

    -- Command engine
    signal cmd_engine_en   : std_logic;
    signal cmd_engine_busy : std_logic := '0';

    -- PM
    signal pm_active       : std_logic := '0';
    signal pm_wake         : std_logic := '0';

    -- Error
    signal error_active    : std_logic := '0';
    signal error_clear     : std_logic;

    -- Hot plug
    signal pcs_set         : std_logic;
    signal prcs_set        : std_logic;

    -- CLO
    signal clo_clear_bsy   : std_logic;

    signal test_done : boolean := false;

    -- State encoding constants (match ahci_port_fsm internals)
    constant STATE_IDLE     : std_logic_vector(3 downto 0) := "0001";
    constant STATE_RUNNING  : std_logic_vector(3 downto 0) := "0101";
    constant STATE_STOPPING : std_logic_vector(3 downto 0) := "0110";

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.ahci_port_fsm
        generic map (
            G_PORT_NUM    => 0,
            G_TIMEOUT_VAL => TIMEOUT_VAL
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
            pm_active       => pm_active,
            pm_wake         => pm_wake,
            error_active    => error_active,
            error_clear     => error_clear,
            pcs_set         => pcs_set,
            prcs_set        => prcs_set,
            clo_clear_bsy   => clo_clear_bsy,
            port_state      => port_state
        );

    main : process
    begin
        report "TB port_stop_drain starting";

        -----------------------------------------------------------------------
        -- Test 1: Normal drain (engine clears first, then FIS RX)
        -- CR should clear first, then FR, then -> IDLE
        -----------------------------------------------------------------------
        report "Test 1: Normal drain (engine first)";

        -- Bring to RUNNING: reset -> link up -> FRE -> FIS RX running -> ST -> busy
        rst <= '1';
        cmd_st <= '0'; cmd_fre <= '0'; link_up <= '0'; phy_ready <= '0';
        fis_rx_running <= '0'; cmd_engine_busy <= '0';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        link_up <= '1'; phy_ready <= '1';
        wait for CLK_PERIOD * 2;
        cmd_fre <= '1';
        wait for CLK_PERIOD * 2;
        fis_rx_running <= '1';
        wait for CLK_PERIOD * 2;
        cmd_st <= '1';
        wait for CLK_PERIOD * 2;
        cmd_engine_busy <= '1';
        wait for CLK_PERIOD * 2;

        -- Verify we're in RUNNING
        wait for CLK_PERIOD * 2;
        assert port_state = STATE_RUNNING
            report "T1: not in RUNNING state" severity error;
        assert cmd_cr = '1'
            report "T1: cmd_cr should be 1" severity error;

        -- Clear ST -> enter STOPPING
        cmd_st <= '0';
        wait for CLK_PERIOD * 4;
        assert port_state = STATE_STOPPING
            report "T1: not in STOPPING state" severity error;

        -- Command engine finishes first
        cmd_engine_busy <= '0';
        wait for CLK_PERIOD * 3;
        assert cmd_cr = '0'
            report "T1: cmd_cr should be 0 after engine idle" severity error;

        -- FIS RX finishes
        fis_rx_running <= '0';
        wait for CLK_PERIOD * 3;

        -- Should be in IDLE now
        assert port_state = STATE_IDLE
            report "T1: not in IDLE after drain" severity error;
        assert cmd_fr = '0'
            report "T1: cmd_fr should be 0" severity error;

        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 2: Reversed drain (FIS RX clears first)
        -----------------------------------------------------------------------
        report "Test 2: Reversed drain (FIS RX first)";

        -- Bring to RUNNING
        rst <= '1';
        cmd_st <= '0'; cmd_fre <= '0'; link_up <= '0'; phy_ready <= '0';
        fis_rx_running <= '0'; cmd_engine_busy <= '0';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        link_up <= '1'; phy_ready <= '1';
        wait for CLK_PERIOD * 2;
        cmd_fre <= '1';
        wait for CLK_PERIOD * 2;
        fis_rx_running <= '1';
        wait for CLK_PERIOD * 2;
        cmd_st <= '1';
        wait for CLK_PERIOD * 2;
        cmd_engine_busy <= '1';
        wait for CLK_PERIOD * 2;

        wait for CLK_PERIOD * 2;
        assert port_state = STATE_RUNNING
            report "T2: not in RUNNING state" severity error;

        -- Clear ST -> STOPPING
        cmd_st <= '0';
        wait for CLK_PERIOD * 4;

        -- FIS RX finishes first
        fis_rx_running <= '0';
        wait for CLK_PERIOD * 3;
        assert cmd_fr = '0'
            report "T2: cmd_fr should be 0 after FIS RX idle" severity error;

        -- Then command engine finishes
        cmd_engine_busy <= '0';
        wait for CLK_PERIOD * 3;

        assert port_state = STATE_IDLE
            report "T2: not in IDLE after drain" severity error;
        assert cmd_cr = '0'
            report "T2: cmd_cr should be 0" severity error;

        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 3: Timeout (both stay busy forever)
        -- After ~100 cycles, CR/FR forced to 0, -> IDLE
        -----------------------------------------------------------------------
        report "Test 3: Drain timeout";

        -- Bring to RUNNING
        rst <= '1';
        cmd_st <= '0'; cmd_fre <= '0'; link_up <= '0'; phy_ready <= '0';
        fis_rx_running <= '0'; cmd_engine_busy <= '0';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        link_up <= '1'; phy_ready <= '1';
        wait for CLK_PERIOD * 2;
        cmd_fre <= '1';
        wait for CLK_PERIOD * 2;
        fis_rx_running <= '1';
        wait for CLK_PERIOD * 2;
        cmd_st <= '1';
        wait for CLK_PERIOD * 2;
        cmd_engine_busy <= '1';
        wait for CLK_PERIOD * 2;

        wait for CLK_PERIOD * 2;
        assert port_state = STATE_RUNNING
            report "T3: not in RUNNING state" severity error;

        -- Clear ST -> STOPPING, keep both busy
        cmd_st <= '0';
        wait for CLK_PERIOD * 4;
        assert port_state = STATE_STOPPING
            report "T3: not in STOPPING state" severity error;

        -- Wait for timeout (100 cycles + margin)
        for i in 0 to 150 loop
            wait until rising_edge(clk);
            exit when port_state = STATE_IDLE;
        end loop;

        assert port_state = STATE_IDLE
            report "T3: timeout did not force IDLE" severity error;
        assert cmd_cr = '0'
            report "T3: cmd_cr not forced to 0" severity error;
        assert cmd_fr = '0'
            report "T3: cmd_fr not forced to 0" severity error;

        -- Cleanup
        cmd_engine_busy <= '0';
        fis_rx_running  <= '0';
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 4: FRE clear during STOPPING
        -- Clear cmd_fre while draining -> fis_rx_enable deasserted
        -----------------------------------------------------------------------
        report "Test 4: FRE clear during STOPPING";

        -- Bring to RUNNING
        rst <= '1';
        cmd_st <= '0'; cmd_fre <= '0'; link_up <= '0'; phy_ready <= '0';
        fis_rx_running <= '0'; cmd_engine_busy <= '0';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        link_up <= '1'; phy_ready <= '1';
        wait for CLK_PERIOD * 2;
        cmd_fre <= '1';
        wait for CLK_PERIOD * 2;
        fis_rx_running <= '1';
        wait for CLK_PERIOD * 2;
        cmd_st <= '1';
        wait for CLK_PERIOD * 2;
        cmd_engine_busy <= '1';
        wait for CLK_PERIOD * 2;

        wait for CLK_PERIOD * 2;
        assert port_state = STATE_RUNNING
            report "T4: not in RUNNING state" severity error;
        assert fis_rx_enable = '1'
            report "T4: fis_rx_enable should be 1" severity error;

        -- Clear ST -> STOPPING
        cmd_st <= '0';
        wait for CLK_PERIOD * 4;
        assert port_state = STATE_STOPPING
            report "T4: not in STOPPING state" severity error;

        -- Clear FRE while in STOPPING
        cmd_fre <= '0';
        wait for CLK_PERIOD * 3;
        assert fis_rx_enable = '0'
            report "T4: fis_rx_enable should be 0 after FRE clear" severity error;

        -- Complete drain
        cmd_engine_busy <= '0';
        fis_rx_running  <= '0';
        wait for CLK_PERIOD * 5;

        assert port_state = STATE_IDLE
            report "T4: not in IDLE after drain" severity error;

        wait for CLK_PERIOD * 4;

        report "All port_stop_drain tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
