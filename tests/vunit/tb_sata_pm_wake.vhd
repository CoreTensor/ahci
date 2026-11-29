-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_sata_pm_wake.vhd
-- Standard: VHDL-2008
-- Testbench for SATA Power Management wake completion paths
-- Tests: Partial entry+wake via COMWAKE, Slumber entry+wake,
--        wake via non-ALIGN primitive, re-entry after wake

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_sata_pm_wake is
end entity tb_sata_pm_wake;

architecture sim of tb_sata_pm_wake is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- PHY interface
    signal phy_ready       : std_logic := '0';
    signal phy_tx_data     : std_logic_vector(31 downto 0);
    signal phy_tx_primitive: std_logic;
    signal phy_tx_valid    : std_logic;
    signal phy_tx_ready    : std_logic := '1';
    signal phy_rx_data     : std_logic_vector(31 downto 0) := SATA_PRIM_SYNC;
    signal phy_rx_primitive: std_logic := '1';
    signal phy_rx_valid    : std_logic := '0';

    -- Transport TX interface
    signal tx_fis_data     : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_fis_valid    : std_logic := '0';
    signal tx_fis_first    : std_logic := '0';
    signal tx_fis_last     : std_logic := '0';
    signal tx_fis_ready    : std_logic;

    -- Transport RX interface
    signal rx_fis_data     : std_logic_vector(31 downto 0);
    signal rx_fis_valid    : std_logic;
    signal rx_fis_first    : std_logic;
    signal rx_fis_last     : std_logic;
    signal rx_fis_ready    : std_logic := '1';

    -- PM interface
    signal pm_req_type     : std_logic_vector(1 downto 0) := "00";
    signal pm_req_valid    : std_logic := '0';
    signal pm_req_ack      : std_logic;
    signal pm_req_nak      : std_logic;
    signal dev_pm_req_type : std_logic_vector(1 downto 0);
    signal dev_pm_req_valid: std_logic;
    signal dev_pm_accept   : std_logic := '0';
    signal dev_pm_reject   : std_logic := '0';
    signal pm_active       : std_logic;
    signal pm_wake         : std_logic;

    -- Status
    signal link_state      : link_state_t;
    signal link_error      : std_logic;
    signal crc_error       : std_logic;
    signal frame_error     : std_logic;

    signal test_done : boolean := false;

    -- Helper: bring the link up from reset
    procedure link_up(
        signal r       : out std_logic;
        signal p_ready : out std_logic;
        signal p_valid : out std_logic;
        signal p_data  : out std_logic_vector(31 downto 0);
        signal p_prim  : out std_logic
    ) is
    begin
        r <= '1';
        wait for CLK_PERIOD * 5;
        r <= '0';
        wait for CLK_PERIOD * 2;
        p_ready <= '1';
        p_valid <= '1';
        p_data  <= SATA_PRIM_SYNC;
        p_prim  <= '1';
        wait for CLK_PERIOD * 50;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.sata_link_layer
        port map (
            clk             => clk,
            rst             => rst,
            phy_ready       => phy_ready,
            phy_tx_data     => phy_tx_data,
            phy_tx_primitive=> phy_tx_primitive,
            phy_tx_valid    => phy_tx_valid,
            phy_tx_ready    => phy_tx_ready,
            phy_rx_data     => phy_rx_data,
            phy_rx_primitive=> phy_rx_primitive,
            phy_rx_valid    => phy_rx_valid,
            tx_fis_data     => tx_fis_data,
            tx_fis_valid    => tx_fis_valid,
            tx_fis_first    => tx_fis_first,
            tx_fis_last     => tx_fis_last,
            tx_fis_ready    => tx_fis_ready,
            rx_fis_data     => rx_fis_data,
            rx_fis_valid    => rx_fis_valid,
            rx_fis_first    => rx_fis_first,
            rx_fis_last     => rx_fis_last,
            rx_fis_ready    => rx_fis_ready,
            pm_req_type     => pm_req_type,
            pm_req_valid    => pm_req_valid,
            pm_req_ack      => pm_req_ack,
            pm_req_nak      => pm_req_nak,
            dev_pm_req_type => dev_pm_req_type,
            dev_pm_req_valid=> dev_pm_req_valid,
            dev_pm_accept   => dev_pm_accept,
            dev_pm_reject   => dev_pm_reject,
            pm_active       => pm_active,
            pm_wake         => pm_wake,
            dmat_received   => open,
            link_state      => link_state,
            link_error      => link_error,
            crc_error       => crc_error,
            frame_error     => frame_error
        );

    main : process
    begin
        report "SATA PM Wake Testbench Starting";

        -----------------------------------------------------------------------
        -- Test 1: Enter Partial via host request, verify pm_active
        -----------------------------------------------------------------------
        report "Test 1: Enter Partial via host PMREQ_P";
        link_up(rst, phy_ready, phy_rx_valid, phy_rx_data, phy_rx_primitive);

        -- Verify idle state
        assert pm_active = '0'
            report "T1: pm_active should be 0 at idle" severity error;

        -- Request Partial
        pm_req_type <= "01";
        pm_req_valid <= '1';
        wait for CLK_PERIOD * 5;

        -- Device ACKs
        phy_rx_data <= SATA_PRIM_PMACK;
        wait for CLK_PERIOD * 10;
        pm_req_valid <= '0';

        -- Go quiet (simulate PHY going idle in Partial state)
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        -- pm_active should now be asserted
        assert pm_active = '1'
            report "T1: pm_active should be 1 after Partial entry" severity error;

        -----------------------------------------------------------------------
        -- Test 2: Wake from Partial via COMWAKE-like activity
        -----------------------------------------------------------------------
        report "Test 2: Wake from Partial via COMWAKE";

        -- Inject non-SYNC activity on PHY RX (simulates COMWAKE wake-up)
        phy_rx_data <= SATA_PRIM_ALIGN;
        phy_rx_valid <= '1';
        wait for CLK_PERIOD * 10;

        -- Return to SYNC
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        -- pm_active should now be deasserted
        assert pm_active = '0'
            report "T2: pm_active should be 0 after wake" severity error;

        -----------------------------------------------------------------------
        -- Test 3: Enter Slumber, wake via COMWAKE
        -----------------------------------------------------------------------
        report "Test 3: Enter Slumber and wake";
        -- Reset link
        link_up(rst, phy_ready, phy_rx_valid, phy_rx_data, phy_rx_primitive);

        -- Request Slumber
        pm_req_type <= "10";
        pm_req_valid <= '1';
        wait for CLK_PERIOD * 5;

        -- Device ACKs
        phy_rx_data <= SATA_PRIM_PMACK;
        wait for CLK_PERIOD * 10;
        pm_req_valid <= '0';
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        assert pm_active = '1'
            report "T3: pm_active should be 1 after Slumber entry" severity error;

        -- Wake: inject ALIGN
        phy_rx_data <= SATA_PRIM_ALIGN;
        phy_rx_valid <= '1';
        wait for CLK_PERIOD * 10;
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        assert pm_active = '0'
            report "T3: pm_active should be 0 after Slumber wake" severity error;

        -----------------------------------------------------------------------
        -- Test 4: Wake via non-ALIGN primitive while in Partial
        -----------------------------------------------------------------------
        report "Test 4: Wake via non-ALIGN primitive";
        link_up(rst, phy_ready, phy_rx_valid, phy_rx_data, phy_rx_primitive);

        -- Enter Partial
        pm_req_type <= "01";
        pm_req_valid <= '1';
        wait for CLK_PERIOD * 5;
        phy_rx_data <= SATA_PRIM_PMACK;
        wait for CLK_PERIOD * 10;
        pm_req_valid <= '0';
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        assert pm_active = '1'
            report "T4: pm_active should be 1 after Partial entry" severity error;

        -- Wake via X_RDY (non-ALIGN, non-SYNC primitive)
        phy_rx_data <= SATA_PRIM_X_RDY;
        wait for CLK_PERIOD * 10;
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        assert pm_active = '0'
            report "T4: pm_active should be 0 after X_RDY wake" severity error;

        -----------------------------------------------------------------------
        -- Test 5: Immediate re-entry to Partial after wake
        -----------------------------------------------------------------------
        report "Test 5: Re-entry to Partial after wake";

        -- We just woke up in Test 4, link should be active
        assert pm_active = '0'
            report "T5: pm_active should be 0 before re-entry" severity error;

        -- Immediately request Partial again
        pm_req_type <= "01";
        pm_req_valid <= '1';
        wait for CLK_PERIOD * 5;
        phy_rx_data <= SATA_PRIM_PMACK;
        wait for CLK_PERIOD * 10;
        pm_req_valid <= '0';
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        assert pm_active = '1'
            report "T5: pm_active should be 1 after re-entry" severity error;

        report "All SATA PM Wake tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
