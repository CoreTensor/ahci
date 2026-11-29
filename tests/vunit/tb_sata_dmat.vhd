-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_sata_dmat.vhd
-- Standard: VHDL-2008
-- Testbench for SATA DMAT (DMA Terminate) primitive handling
-- Tests: DMAT during TX aborts frame, DMAT during RX sends R_ERR,
--        dmat_received pulse, DMAT in idle is ignored

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_sata_dmat is
end entity tb_sata_dmat;

architecture sim of tb_sata_dmat is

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
    begin
        report "SATA DMAT Testbench Starting";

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
        -- Test 1: DMAT during TX — abort frame, signal link_error
        -----------------------------------------------------------------------
        report "Test 1: DMAT during TX aborts frame";

        -- Initiate TX: send first dword of FIS
        tx_fis_data  <= x"DEADBEEF";
        tx_fis_valid <= '1';
        tx_fis_first <= '1';
        tx_fis_last  <= '0';
        wait until rising_edge(clk);

        -- Wait until link starts transmitting (TX_XRDY state)
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_data = SATA_PRIM_X_RDY and phy_tx_primitive = '1';
        end loop;
        assert phy_tx_data = SATA_PRIM_X_RDY
            report "T1: Expected X_RDY on TX" severity error;

        -- Remote sends R_RDY to accept
        phy_rx_data <= SATA_PRIM_R_RDY;
        wait for CLK_PERIOD * 5;

        -- Link should be in data phase now, wait for SOF
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 5;

        -- Now inject DMAT during TX frame
        phy_rx_data <= SATA_PRIM_DMAT;
        phy_rx_primitive <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Check: dmat_received should pulse
        assert dmat_received = '1'
            report "T1: dmat_received should pulse on DMAT" severity error;

        -- Check: link_error should be set
        assert link_error = '1'
            report "T1: link_error should be set after DMAT during TX" severity error;

        -- Clean up TX
        tx_fis_valid <= '0';
        tx_fis_first <= '0';
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test 2: DMAT during RX — send R_ERR
        -----------------------------------------------------------------------
        report "Test 2: DMAT during RX sends R_ERR";

        -- Reset to clean state
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;
        phy_ready <= '1';
        phy_rx_valid <= '1';
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';
        wait for CLK_PERIOD * 20;

        -- Remote initiates RX: send X_RDY
        phy_rx_data <= SATA_PRIM_X_RDY;
        wait for CLK_PERIOD * 5;

        -- Wait for R_RDY response
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_data = SATA_PRIM_R_RDY and phy_tx_primitive = '1';
        end loop;

        -- Send SOF
        phy_rx_data <= SATA_PRIM_SOF;
        wait until rising_edge(clk);

        -- Send a data dword
        phy_rx_data <= x"11223344";
        phy_rx_primitive <= '0';
        wait until rising_edge(clk);

        -- Now inject DMAT during RX frame
        phy_rx_data <= SATA_PRIM_DMAT;
        phy_rx_primitive <= '1';

        -- Wait for dmat_received pulse (next cycle after DMAT processed)
        for i in 0 to 10 loop
            wait until rising_edge(clk);
            exit when dmat_received = '1';
        end loop;
        assert dmat_received = '1'
            report "T2: dmat_received should pulse on DMAT during RX" severity error;

        -- Stop sending DMAT
        phy_rx_data <= SATA_PRIM_SYNC;

        -- Link should transition to RX_BAD_CRC which sends R_ERR
        -- R_ERR is sent for 1 cycle then returns to idle (SYNC)
        -- Check over several cycles for R_ERR appearance
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            if phy_tx_data = SATA_PRIM_R_ERR and phy_tx_primitive = '1' then
                report "T2: Saw R_ERR after DMAT during RX";
                exit;
            end if;
            assert i < 20
                report "T2: Should send R_ERR after DMAT during RX"
                severity error;
        end loop;

        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test 3: DMAT in idle is harmless (only pulses dmat_received)
        -----------------------------------------------------------------------
        report "Test 3: DMAT in idle";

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

        -- Send DMAT while idle
        phy_rx_data <= SATA_PRIM_DMAT;
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- dmat_received should still pulse
        assert dmat_received = '1'
            report "T3: dmat_received should pulse even in idle" severity error;

        -- No error should be set (no frame active)
        assert link_error = '0'
            report "T3: link_error should not be set in idle" severity error;

        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 10;

        report "All SATA DMAT tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
