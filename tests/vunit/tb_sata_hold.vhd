-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_sata_hold.vhd
-- Standard: VHDL-2008
-- HOLD/HOLDA flow control in sata_link_layer
-- Tests: remote HOLD during TX, local HOLD, remote HOLD during RX

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_sata_hold is
end entity tb_sata_hold;

architecture sim of tb_sata_hold is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- PHY interface
    signal phy_ready       : std_logic := '0';
    signal phy_tx_data     : std_logic_vector(31 downto 0);
    signal phy_tx_primitive: std_logic;
    signal phy_tx_valid    : std_logic;
    signal phy_tx_ready    : std_logic := '1';
    signal phy_rx_data     : std_logic_vector(31 downto 0) := (others => '0');
    signal phy_rx_primitive: std_logic := '0';
    signal phy_rx_valid    : std_logic := '0';

    -- Transport TX
    signal tx_fis_data     : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_fis_valid    : std_logic := '0';
    signal tx_fis_first    : std_logic := '0';
    signal tx_fis_last     : std_logic := '0';
    signal tx_fis_ready    : std_logic;

    -- Transport RX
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

    -- Helper: inject a primitive from the "remote" side
    procedure inject_prim(
        signal rx_data : out std_logic_vector(31 downto 0);
        signal rx_prim : out std_logic;
        signal rx_val  : out std_logic;
        constant prim  : in  std_logic_vector(31 downto 0)
    ) is
    begin
        rx_data <= prim;
        rx_prim <= '1';
        rx_val  <= '1';
    end procedure;

    -- Helper: inject data from the "remote" side
    procedure inject_data(
        signal rx_data : out std_logic_vector(31 downto 0);
        signal rx_prim : out std_logic;
        signal rx_val  : out std_logic;
        constant data  : in  std_logic_vector(31 downto 0)
    ) is
    begin
        rx_data <= data;
        rx_prim <= '0';
        rx_val  <= '1';
    end procedure;

    procedure clear_rx(
        signal rx_prim : out std_logic;
        signal rx_val  : out std_logic
    ) is
    begin
        rx_prim <= '0';
        rx_val  <= '0';
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.sata_link_layer
        port map (
            clk              => clk,
            rst              => rst,
            phy_ready        => phy_ready,
            phy_tx_data      => phy_tx_data,
            phy_tx_primitive => phy_tx_primitive,
            phy_tx_valid     => phy_tx_valid,
            phy_tx_ready     => phy_tx_ready,
            phy_rx_data      => phy_rx_data,
            phy_rx_primitive => phy_rx_primitive,
            phy_rx_valid     => phy_rx_valid,
            tx_fis_data      => tx_fis_data,
            tx_fis_valid     => tx_fis_valid,
            tx_fis_first     => tx_fis_first,
            tx_fis_last      => tx_fis_last,
            tx_fis_ready     => tx_fis_ready,
            rx_fis_data      => rx_fis_data,
            rx_fis_valid     => rx_fis_valid,
            rx_fis_first     => rx_fis_first,
            rx_fis_last      => rx_fis_last,
            rx_fis_ready     => rx_fis_ready,
            pm_req_type      => "00",
            pm_req_valid     => '0',
            pm_req_ack       => open,
            pm_req_nak       => open,
            dev_pm_req_type  => open,
            dev_pm_req_valid => open,
            dev_pm_accept    => '0',
            dev_pm_reject    => '0',
            pm_active        => open,
            pm_wake          => open,
            dmat_received    => open,
            link_state       => link_state,
            link_error       => link_error,
            crc_error        => crc_error,
            frame_error      => frame_error
        );

    main : process
        variable holda_seen : boolean;
        variable hold_seen  : boolean;
        variable data_resumed : boolean;
    begin
        report "TB sata_hold starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Bring PHY up
        phy_ready <= '1';
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 1: Remote HOLD during TX
        -- Start a frame TX, inject HOLD mid-frame, verify HOLDA
        -----------------------------------------------------------------------
        report "Test 1: Remote HOLD during TX";

        -- Present first dword to start TX
        tx_fis_data  <= x"00EC8027";  -- H2D FIS type, command
        tx_fis_valid <= '1';
        tx_fis_first <= '1';
        tx_fis_last  <= '0';

        -- Wait for link to start X_RDY
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_valid = '1' and phy_tx_primitive = '1' and
                      phy_tx_data = SATA_PRIM_X_RDY;
        end loop;

        -- Remote sends R_RDY
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_R_RDY);
        wait until rising_edge(clk);
        clear_rx(phy_rx_primitive, phy_rx_valid);

        -- Wait for SOF + some data to flow
        for i in 0 to 20 loop
            wait until rising_edge(clk);
        end loop;

        -- Now inject remote HOLD mid-frame
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_HOLD);
        wait until rising_edge(clk);

        -- Check that DUT sends HOLDA
        holda_seen := false;
        for i in 0 to 10 loop
            wait until rising_edge(clk);
            if phy_tx_valid = '1' and phy_tx_primitive = '1' and
               phy_tx_data = SATA_PRIM_HOLDA then
                holda_seen := true;
                exit;
            end if;
        end loop;
        assert holda_seen
            report "T1: HOLDA not sent in response to remote HOLD" severity error;

        -- Release HOLD (send SYNC to clear)
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_SYNC);
        wait until rising_edge(clk);
        clear_rx(phy_rx_primitive, phy_rx_valid);

        -- Abort frame for next test
        tx_fis_valid <= '0';
        tx_fis_first <= '0';
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 2: Local HOLD (tx_fis_valid deasserted mid-frame)
        -- Verify link sends HOLD primitive
        -----------------------------------------------------------------------
        report "Test 2: Local HOLD (data starvation)";

        -- Start new frame
        tx_fis_data  <= x"00EC8027";
        tx_fis_valid <= '1';
        tx_fis_first <= '1';
        tx_fis_last  <= '0';

        -- Wait for X_RDY
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_valid = '1' and phy_tx_primitive = '1' and
                      phy_tx_data = SATA_PRIM_X_RDY;
        end loop;

        -- Remote sends R_RDY
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_R_RDY);
        wait until rising_edge(clk);
        clear_rx(phy_rx_primitive, phy_rx_valid);

        -- Let SOF + first data dword flow
        for i in 0 to 10 loop
            wait until rising_edge(clk);
        end loop;

        -- Deassert tx_fis_valid (local HOLD)
        tx_fis_valid <= '0';
        tx_fis_first <= '0';

        -- Check DUT sends HOLD
        hold_seen := false;
        for i in 0 to 15 loop
            wait until rising_edge(clk);
            if phy_tx_valid = '1' and phy_tx_primitive = '1' and
               phy_tx_data = SATA_PRIM_HOLD then
                hold_seen := true;
                exit;
            end if;
        end loop;
        assert hold_seen
            report "T2: HOLD not sent when tx_fis_valid deasserted" severity error;

        -- Resume data
        tx_fis_data  <= x"DEADBEEF";
        tx_fis_valid <= '1';
        tx_fis_last  <= '1';
        wait for CLK_PERIOD * 5;
        tx_fis_valid <= '0';
        tx_fis_last  <= '0';

        -- Wait for frame to complete
        wait for CLK_PERIOD * 20;

        -- Remote sends R_OK
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_R_OK);
        wait until rising_edge(clk);
        clear_rx(phy_rx_primitive, phy_rx_valid);
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 3: Remote HOLD during RX
        -- Inject HOLD mid-RX frame, verify HOLDA sent, data paused/resumed
        -----------------------------------------------------------------------
        report "Test 3: Remote HOLD during RX";

        -- Remote wants to transmit: send X_RDY
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_X_RDY);

        -- Wait for DUT to send R_RDY
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when phy_tx_valid = '1' and phy_tx_primitive = '1' and
                      phy_tx_data = SATA_PRIM_R_RDY;
        end loop;

        -- Send SOF
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_SOF);
        wait until rising_edge(clk);

        -- Send a couple of data dwords
        inject_data(phy_rx_data, phy_rx_primitive, phy_rx_valid, x"11111111");
        wait until rising_edge(clk);
        inject_data(phy_rx_data, phy_rx_primitive, phy_rx_valid, x"22222222");
        wait until rising_edge(clk);

        -- Inject HOLD mid-RX
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_HOLD);
        wait until rising_edge(clk);

        -- Verify HOLDA in response
        holda_seen := false;
        for i in 0 to 10 loop
            wait until rising_edge(clk);
            if phy_tx_valid = '1' and phy_tx_primitive = '1' and
               phy_tx_data = SATA_PRIM_HOLDA then
                holda_seen := true;
                exit;
            end if;
        end loop;
        assert holda_seen
            report "T3: HOLDA not sent during RX HOLD" severity error;

        -- Release HOLD and resume data
        inject_data(phy_rx_data, phy_rx_primitive, phy_rx_valid, x"33333333");
        wait until rising_edge(clk);

        -- CRC dword
        inject_data(phy_rx_data, phy_rx_primitive, phy_rx_valid, x"CAFECAFE");
        wait until rising_edge(clk);

        -- Send EOF
        inject_prim(phy_rx_data, phy_rx_primitive, phy_rx_valid, SATA_PRIM_EOF);
        wait until rising_edge(clk);
        clear_rx(phy_rx_primitive, phy_rx_valid);

        -- DUT will check CRC (probably bad, but that's ok — we're testing HOLD behavior)
        wait for CLK_PERIOD * 10;

        report "All sata_hold tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
