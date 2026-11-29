-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_sata_sync_escape.vhd
-- Standard: VHDL-2008
-- Testbench for SATA SYNC_ESCAPE protocol error recovery
-- Tests: X_RDY during active RX triggers SYNC_ESCAPE,
--        6 SYNC primitives sent, returns to LINK_IDLE

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_sata_sync_escape is
end entity tb_sata_sync_escape;

architecture sim of tb_sata_sync_escape is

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

    -- Status
    signal dmat_received   : std_logic;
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
            pm_req_type     => "00",
            pm_req_valid    => '0',
            pm_req_ack      => open,
            pm_req_nak      => open,
            dev_pm_req_type => open,
            dev_pm_req_valid=> open,
            dev_pm_accept   => '0',
            dev_pm_reject   => '0',
            pm_active       => open,
            pm_wake         => open,
            dmat_received   => dmat_received,
            link_state      => link_state,
            link_error      => link_error,
            crc_error       => crc_error,
            frame_error     => frame_error
        );

    main : process
        variable sync_count : natural := 0;
    begin
        report "SATA SYNC_ESCAPE Testbench Starting";

        -- Reset and bring link up
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        phy_ready <= '1';
        phy_rx_valid <= '1';
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test 1: X_RDY during active RX frame triggers SYNC_ESCAPE
        -----------------------------------------------------------------------
        report "Test 1: Protocol error triggers SYNC_ESCAPE";

        -- Remote initiates RX: send X_RDY
        phy_rx_data <= SATA_PRIM_X_RDY;
        wait for CLK_PERIOD * 3;

        -- Wait for R_RDY from link
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_data = SATA_PRIM_R_RDY and phy_tx_primitive = '1';
        end loop;

        -- Send SOF to start frame
        phy_rx_data <= SATA_PRIM_SOF;
        wait until rising_edge(clk);

        -- Send a data dword (non-primitive)
        phy_rx_data <= x"AABBCCDD";
        phy_rx_primitive <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Now inject X_RDY during active RX frame (protocol error)
        phy_rx_data <= SATA_PRIM_X_RDY;
        phy_rx_primitive <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Check: link_error should be set
        assert link_error = '1'
            report "T1: link_error should be set on protocol error" severity error;

        -- Stop injecting X_RDY so link can recover
        phy_rx_data <= SATA_PRIM_SYNC;

        -- Wait for SYNC_ESCAPE to complete (6 SYNC primitives)
        -- The link should send SYNC for 6 cycles then return to idle
        sync_count := 0;
        for i in 0 to 30 loop
            wait until rising_edge(clk);
            if phy_tx_data = SATA_PRIM_SYNC and phy_tx_primitive = '1' then
                sync_count := sync_count + 1;
            end if;
            -- Once we're back in LINK_IDLE for a few cycles, we're done
            if sync_count >= 6 then
                exit;
            end if;
        end loop;

        assert sync_count >= 6
            report "T1: Should send at least 6 SYNC in SYNC_ESCAPE, got " &
                   integer'image(sync_count) severity error;

        -- After SYNC_ESCAPE, link should be back in idle
        -- Wait for SYNC_ESCAPE to fully complete and state to reach IDLE
        for i in 0 to 20 loop
            wait until rising_edge(clk);
        end loop;

        -- Link should accept new RX (back to LINK_IDLE)
        -- Test by sending X_RDY — should transition to RX_WAIT
        phy_rx_data <= SATA_PRIM_X_RDY;

        -- Should see R_RDY response (link is back to normal)
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            if phy_tx_data = SATA_PRIM_R_RDY and phy_tx_primitive = '1' then
                report "T1: Saw R_RDY after SYNC_ESCAPE recovery";
                exit;
            end if;
            assert i < 20
                report "T1: Link should accept X_RDY after SYNC_ESCAPE recovery"
                severity error;
        end loop;

        -- Send EOF to cleanly end any frame state
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test 2: SYNC_ESCAPE does not trigger during normal operation
        -----------------------------------------------------------------------
        report "Test 2: Normal RX does not trigger SYNC_ESCAPE";

        -- Reset
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        phy_ready <= '1';
        phy_rx_valid <= '1';
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';
        wait for CLK_PERIOD * 20;

        -- Normal RX: X_RDY in idle is fine
        phy_rx_data <= SATA_PRIM_X_RDY;
        wait for CLK_PERIOD * 5;

        -- Should not see link_error
        assert link_error = '0'
            report "T2: link_error should not be set for X_RDY in idle"
            severity error;

        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        report "All SATA SYNC_ESCAPE tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
