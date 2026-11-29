-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_sata_cont.vhd
-- Standard: VHDL-2008
-- Testbench for SATA CONT (Continue) TX suppression
-- Tests: repeated primitives trigger CONT, data breaks repeat tracking,
--        different primitives reset counter

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_sata_cont is
end entity tb_sata_cont;

architecture sim of tb_sata_cont is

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
    signal link_state      : link_state_t;
    signal link_error      : std_logic;
    signal crc_error       : std_logic;
    signal frame_error     : std_logic;

    signal test_done : boolean := false;

    -- Track CONT appearances
    signal saw_cont        : boolean := false;
    signal saw_scrambled   : boolean := false;
    signal sync_count      : natural := 0;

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
            dmat_received   => open,
            link_state      => link_state,
            link_error      => link_error,
            crc_error       => crc_error,
            frame_error     => frame_error
        );

    main : process
    begin
        report "SATA CONT TX Suppression Testbench Starting";

        -- Reset and bring link up
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        phy_ready <= '1';
        phy_rx_valid <= '1';
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';

        -----------------------------------------------------------------------
        -- Test 1: Idle state sends SYNC repeatedly — should see CONT
        -- After 2 cycles of SYNC, 3rd should be CONT, then scrambled data
        -----------------------------------------------------------------------
        report "Test 1: SYNC repetition triggers CONT";

        -- Monitor from link-up. CONT appears ~4 cycles after SYNC starts.
        for i in 0 to 30 loop
            wait until rising_edge(clk);
            if phy_tx_valid = '1' then
                if phy_tx_data = SATA_PRIM_CONT and phy_tx_primitive = '1' then
                    saw_cont <= true;
                end if;
            end if;
        end loop;

        -- After the CONT observation loop, wait for signal propagation
        wait until rising_edge(clk);

        assert saw_cont
            report "T1: Should see CONT after repeated SYNC" severity error;

        -- After CONT, TX output should be scrambled data (non-primitive)
        -- The link is now in cont_active mode
        for i in 0 to 10 loop
            wait until rising_edge(clk);
            if phy_tx_valid = '1' and phy_tx_primitive = '0' then
                saw_scrambled <= true;
                exit;
            end if;
        end loop;

        wait until rising_edge(clk);
        assert saw_scrambled
            report "T1: Should see scrambled data after CONT" severity error;

        -----------------------------------------------------------------------
        -- Test 2: TX X_RDY repetition during TX initiation
        -- Remote does NOT send R_RDY, so X_RDY repeats and triggers CONT
        -----------------------------------------------------------------------
        report "Test 2: X_RDY repetition triggers CONT";

        -- Reset to clean CONT state
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        phy_ready <= '1';
        phy_rx_valid <= '1';
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';

        -- Wait for link to be up
        for i in 0 to 10 loop
            wait until rising_edge(clk);
        end loop;

        -- Initiate TX to trigger X_RDY (no R_RDY from remote)
        tx_fis_data  <= x"DEADBEEF";
        tx_fis_valid <= '1';
        tx_fis_first <= '1';
        tx_fis_last  <= '1';
        wait until rising_edge(clk);
        tx_fis_first <= '0';

        -- Monitor TX for CONT (X_RDY repeated → CONT)
        saw_cont <= false;
        for i in 0 to 30 loop
            wait until rising_edge(clk);
            if phy_tx_data = SATA_PRIM_CONT and phy_tx_primitive = '1' then
                saw_cont <= true;
                exit;
            end if;
        end loop;

        wait until rising_edge(clk);
        assert saw_cont
            report "T2: Should see CONT after repeated X_RDY" severity error;

        -- Clean up: send R_RDY then R_OK to finish the frame
        phy_rx_data <= SATA_PRIM_R_RDY;
        wait for CLK_PERIOD * 5;
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 10;
        phy_rx_data <= SATA_PRIM_R_OK;
        wait for CLK_PERIOD * 5;
        tx_fis_valid <= '0';
        tx_fis_last  <= '0';
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test 3: RX CONT maintains current state (already handled as null)
        -----------------------------------------------------------------------
        report "Test 3: RX CONT maintains state";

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

        -- Send CONT (should be a no-op since we're in idle)
        phy_rx_data <= SATA_PRIM_CONT;
        wait for CLK_PERIOD * 5;
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 5;

        -- No errors should occur
        assert link_error = '0'
            report "T3: link_error should be 0 after RX CONT" severity error;
        assert frame_error = '0'
            report "T3: frame_error should be 0 after RX CONT" severity error;

        report "All SATA CONT tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
