-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_sata_timeout.vhd
-- Standard: VHDL-2008
-- Testbench for SATA link layer timeout mechanisms
-- Tests: RX frame stuck (no EOF), TX remote HOLD stuck, TX WTRM stuck

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_sata_timeout is
end entity tb_sata_timeout;

architecture sim of tb_sata_timeout is

    constant CLK_PERIOD : time := 10 ns;
    -- Small timeout for simulation speed
    constant TIMEOUT_VAL : natural := 64;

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

    -- Helper: bring up link from reset
    procedure link_reset_and_up(
        signal clk        : in  std_logic;
        signal rst_out    : out std_logic;
        signal phy_rdy    : out std_logic;
        signal rx_val     : out std_logic;
        signal rx_dat     : out std_logic_vector(31 downto 0);
        signal rx_prim    : out std_logic
    ) is
    begin
        rst_out  <= '1';
        phy_rdy  <= '0';
        wait for CLK_PERIOD * 5;
        rst_out  <= '0';
        wait for CLK_PERIOD * 2;
        phy_rdy  <= '1';
        rx_val   <= '1';
        rx_dat   <= SATA_PRIM_SYNC;
        rx_prim  <= '1';
        wait for CLK_PERIOD * 20;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.sata_link_layer
        generic map (
            G_FRAME_TIMEOUT => TIMEOUT_VAL,
            G_HOLD_TIMEOUT  => TIMEOUT_VAL
        )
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
        variable saw_error : boolean;
    begin
        report "SATA Timeout Testbench Starting";

        -----------------------------------------------------------------------
        -- Test A: RX frame timeout — SOF with no EOF
        -----------------------------------------------------------------------
        report "Test A: RX frame timeout (SOF, no EOF)";
        link_reset_and_up(clk, rst, phy_ready, phy_rx_valid, phy_rx_data, phy_rx_primitive);

        -- Remote sends X_RDY
        phy_rx_data <= SATA_PRIM_X_RDY;
        wait for CLK_PERIOD * 5;

        -- Wait for R_RDY
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_data = SATA_PRIM_R_RDY and phy_tx_primitive = '1';
        end loop;

        -- Remote sends SOF
        phy_rx_data <= SATA_PRIM_SOF;
        wait until rising_edge(clk);

        -- Send one data dword then stop (no more data, no EOF)
        phy_rx_data <= x"AABBCCDD";
        phy_rx_primitive <= '0';
        wait until rising_edge(clk);

        -- Now go silent (just SYNC — no more data or EOF)
        phy_rx_data <= SATA_PRIM_SYNC;
        phy_rx_primitive <= '1';

        -- Wait for timeout to fire (TIMEOUT_VAL + margin cycles)
        saw_error := false;
        for i in 0 to TIMEOUT_VAL + 50 loop
            wait until rising_edge(clk);
            if link_error = '1' then
                saw_error := true;
                exit;
            end if;
        end loop;
        assert saw_error
            report "Test A FAIL: link_error not asserted after RX frame timeout"
            severity failure;
        report "Test A PASSED: RX frame timeout fired link_error";

        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test B: TX remote HOLD timeout
        -----------------------------------------------------------------------
        report "Test B: TX HOLD timeout (indefinite remote HOLD)";
        link_reset_and_up(clk, rst, phy_ready, phy_rx_valid, phy_rx_data, phy_rx_primitive);

        -- Initiate TX frame
        tx_fis_data  <= x"12345678";
        tx_fis_valid <= '1';
        tx_fis_first <= '1';
        tx_fis_last  <= '0';
        wait until rising_edge(clk);

        -- Wait for X_RDY
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_data = SATA_PRIM_X_RDY and phy_tx_primitive = '1';
        end loop;

        -- Remote sends R_RDY
        phy_rx_data <= SATA_PRIM_R_RDY;
        wait for CLK_PERIOD * 5;

        -- Let SOF go out
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 5;

        -- Now remote sends HOLD indefinitely
        phy_rx_data <= SATA_PRIM_HOLD;
        phy_rx_primitive <= '1';

        -- Wait for timeout
        saw_error := false;
        for i in 0 to TIMEOUT_VAL + 50 loop
            wait until rising_edge(clk);
            if link_error = '1' then
                saw_error := true;
                exit;
            end if;
        end loop;
        assert saw_error
            report "Test B FAIL: link_error not asserted after TX HOLD timeout"
            severity failure;
        report "Test B PASSED: TX HOLD timeout fired link_error";

        tx_fis_valid <= '0';
        tx_fis_first <= '0';
        phy_rx_data <= SATA_PRIM_SYNC;
        wait for CLK_PERIOD * 20;

        -----------------------------------------------------------------------
        -- Test C: TX WTRM timeout — no R_OK/R_ERR after frame
        -----------------------------------------------------------------------
        report "Test C: TX WTRM timeout (no R_OK/R_ERR)";
        link_reset_and_up(clk, rst, phy_ready, phy_rx_valid, phy_rx_data, phy_rx_primitive);

        -- Initiate TX frame (single dword with first+last)
        tx_fis_data  <= x"CAFEBABE";
        tx_fis_valid <= '1';
        tx_fis_first <= '1';
        tx_fis_last  <= '1';
        wait until rising_edge(clk);

        -- Wait for X_RDY
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_data = SATA_PRIM_X_RDY and phy_tx_primitive = '1';
        end loop;

        -- Remote sends R_RDY
        phy_rx_data <= SATA_PRIM_R_RDY;
        wait for CLK_PERIOD * 5;

        -- Deassert TX signals (frame already accepted)
        tx_fis_valid <= '0';
        tx_fis_first <= '0';
        tx_fis_last  <= '0';

        -- Remote goes silent — just SYNC, no R_OK or R_ERR
        phy_rx_data <= SATA_PRIM_SYNC;

        -- Wait for WTRM timeout
        saw_error := false;
        for i in 0 to TIMEOUT_VAL + 100 loop
            wait until rising_edge(clk);
            if link_error = '1' then
                saw_error := true;
                exit;
            end if;
        end loop;
        assert saw_error
            report "Test C FAIL: link_error not asserted after WTRM timeout"
            severity failure;
        report "Test C PASSED: WTRM timeout fired link_error";

        wait for CLK_PERIOD * 20;

        report "All SATA timeout tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
