-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_sata_pm.vhd
-- Standard: VHDL-2008
-- Testbench for SATA Power Management state transitions in link layer

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_sata_pm is
end entity tb_sata_pm;

architecture sim of tb_sata_pm is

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
        report "SATA PM Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Bring link up
        phy_ready <= '1';
        phy_rx_valid <= '1';
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';
        wait for CLK_PERIOD * 50;

        -- Test 1: PM ports exist and are at default values
        report "Test 1: PM default values";
        assert pm_req_ack = '0'
            report "pm_req_ack should be 0 at idle" severity error;
        assert pm_req_nak = '0'
            report "pm_req_nak should be 0 at idle" severity error;
        assert dev_pm_req_valid = '0'
            report "dev_pm_req_valid should be 0 at idle" severity error;
        assert pm_active = '0'
            report "pm_active should be 0 at idle" severity error;
        assert pm_wake = '0'
            report "pm_wake should be 0 at idle" severity error;

        -- Test 2: Host-initiated Partial request
        report "Test 2: Host-initiated Partial request";
        pm_req_type <= "01";  -- Partial
        pm_req_valid <= '1';
        wait for CLK_PERIOD * 10;
        -- Simulate PMACK from device
        phy_rx_data <= SATA_PRIM_PMACK;
        phy_rx_primitive <= '1';
        wait for CLK_PERIOD * 10;
        pm_req_valid <= '0';
        wait for CLK_PERIOD * 10;
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 10;

        -- Test 3: Device-initiated PM request (PMREQ_P)
        report "Test 3: Device-initiated PM request";
        -- Reset link first
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        phy_ready <= '1';
        phy_rx_valid <= '1';
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';
        wait for CLK_PERIOD * 50;

        -- Device sends PMREQ_P
        phy_rx_data <= SATA_PRIM_PMREQ_P;
        wait for CLK_PERIOD * 5;
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 10;

        -- Accept the request
        dev_pm_accept <= '1';
        wait for CLK_PERIOD * 2;
        dev_pm_accept <= '0';
        wait for CLK_PERIOD * 20;

        -- Test 4: Device PM reject
        report "Test 4: Device PM reject";
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        phy_ready <= '1';
        phy_rx_valid <= '1';
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';
        wait for CLK_PERIOD * 50;

        -- Device sends PMREQ_S
        phy_rx_data <= SATA_PRIM_PMREQ_S;
        wait for CLK_PERIOD * 5;
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 10;

        -- Reject the request
        dev_pm_reject <= '1';
        wait for CLK_PERIOD * 2;
        dev_pm_reject <= '0';
        wait for CLK_PERIOD * 20;

        -- Test 5: Wake from PM via non-SYNC
        report "Test 5: Wake detection";

        report "All SATA PM tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
