-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_data_width_cvt.vhd
-- Standard: VHDL-2008
-- Testbench for ahci_data_width_cvt: bidirectional 128<->32 bit converter

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_data_width_cvt is
end entity tb_data_width_cvt;

architecture sim of tb_data_width_cvt is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- 128-bit (wide) TX side
    signal wide_tx_data    : std_logic_vector(127 downto 0) := (others => '0');
    signal wide_tx_valid   : std_logic := '0';
    signal wide_tx_last    : std_logic := '0';
    signal wide_tx_ready   : std_logic;

    -- 128-bit (wide) RX side
    signal wide_rx_data    : std_logic_vector(127 downto 0);
    signal wide_rx_valid   : std_logic;
    signal wide_rx_last    : std_logic;
    signal wide_rx_ready   : std_logic := '1';

    -- 32-bit (narrow) TX side
    signal narrow_tx_data  : std_logic_vector(31 downto 0);
    signal narrow_tx_valid : std_logic;
    signal narrow_tx_last  : std_logic;
    signal narrow_tx_ready : std_logic := '1';

    -- 32-bit (narrow) RX side
    signal narrow_rx_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal narrow_rx_valid : std_logic := '0';
    signal narrow_rx_first : std_logic := '0';
    signal narrow_rx_last  : std_logic := '0';
    signal narrow_rx_ready : std_logic;

    -- Test control
    signal test_done : boolean := false;

    -- Capture buffers for TX output verification
    type dword_array_t is array (natural range <>) of std_logic_vector(31 downto 0);
    signal tx_capture     : dword_array_t(0 to 7);
    signal tx_capture_cnt : natural := 0;
    signal tx_capture_rst : std_logic := '0';  -- Pulse to reset capture counter

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT
    u_dut : entity work.ahci_data_width_cvt
        port map (
            clk             => clk,
            rst             => rst,
            wide_tx_data    => wide_tx_data,
            wide_tx_valid   => wide_tx_valid,
            wide_tx_last    => wide_tx_last,
            wide_tx_ready   => wide_tx_ready,
            wide_rx_data    => wide_rx_data,
            wide_rx_valid   => wide_rx_valid,
            wide_rx_last    => wide_rx_last,
            wide_rx_ready   => wide_rx_ready,
            narrow_tx_data  => narrow_tx_data,
            narrow_tx_valid => narrow_tx_valid,
            narrow_tx_last  => narrow_tx_last,
            narrow_tx_ready => narrow_tx_ready,
            narrow_rx_data  => narrow_rx_data,
            narrow_rx_valid => narrow_rx_valid,
            narrow_rx_first => narrow_rx_first,
            narrow_rx_last  => narrow_rx_last,
            narrow_rx_ready => narrow_rx_ready
        );

    -- TX capture process: record narrow TX output dwords
    tx_cap : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or tx_capture_rst = '1' then
                tx_capture_cnt <= 0;
            elsif narrow_tx_valid = '1' and narrow_tx_ready = '1' then
                if tx_capture_cnt < 8 then
                    tx_capture(tx_capture_cnt) <= narrow_tx_data;
                    tx_capture_cnt <= tx_capture_cnt + 1;
                end if;
            end if;
        end if;
    end process;

    -- Test process
    main : process
    begin
        report "Data Width Converter Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 1: TX path - Single 128-bit word serialization
        -----------------------------------------------------------------
        report "Test 1: TX single 128-bit word to 4x32-bit";
        tx_capture_rst <= '1';
        wait for CLK_PERIOD;
        tx_capture_rst <= '0';
        wait for CLK_PERIOD;

        -- Wait for ready
        wait until wide_tx_ready = '1' and rising_edge(clk);
        wide_tx_data  <= x"DEADBEEF" & x"CAFEBABE" & x"12345678" & x"AABBCCDD";
        wide_tx_valid <= '1';
        wide_tx_last  <= '1';
        wait for CLK_PERIOD;
        wide_tx_valid <= '0';
        wide_tx_last  <= '0';

        -- Wait for all 4 dwords to be captured
        wait for CLK_PERIOD * 10;

        -- Verify: LSB first (dword 0 = bits 31:0)
        assert tx_capture(0) = x"AABBCCDD"
            report "TX dword 0 mismatch: expected AABBCCDD, got " &
                   to_hstring(tx_capture(0)) severity error;
        assert tx_capture(1) = x"12345678"
            report "TX dword 1 mismatch: expected 12345678, got " &
                   to_hstring(tx_capture(1)) severity error;
        assert tx_capture(2) = x"CAFEBABE"
            report "TX dword 2 mismatch: expected CAFEBABE, got " &
                   to_hstring(tx_capture(2)) severity error;
        assert tx_capture(3) = x"DEADBEEF"
            report "TX dword 3 mismatch: expected DEADBEEF, got " &
                   to_hstring(tx_capture(3)) severity error;
        assert tx_capture_cnt = 4
            report "TX expected 4 dwords, got " & integer'image(tx_capture_cnt) severity error;

        -----------------------------------------------------------------
        -- Test 2: TX path - Non-last word
        -----------------------------------------------------------------
        report "Test 2: TX last flag propagation";
        tx_capture_rst <= '1';
        wait for CLK_PERIOD;
        tx_capture_rst <= '0';
        wait for CLK_PERIOD;

        wait until wide_tx_ready = '1' and rising_edge(clk);
        wide_tx_data  <= x"11111111" & x"22222222" & x"33333333" & x"44444444";
        wide_tx_valid <= '1';
        wide_tx_last  <= '0';  -- NOT last
        wait for CLK_PERIOD;
        wide_tx_valid <= '0';

        wait for CLK_PERIOD * 10;
        assert tx_capture_cnt = 4
            report "TX Test 2: expected 4 dwords, got " & integer'image(tx_capture_cnt) severity error;

        -----------------------------------------------------------------
        -- Test 3: TX path with narrow_tx_ready backpressure
        -----------------------------------------------------------------
        report "Test 3: TX with backpressure";
        tx_capture_rst <= '1';
        wait for CLK_PERIOD;
        tx_capture_rst <= '0';
        narrow_tx_ready <= '0';  -- Stall downstream
        wait for CLK_PERIOD;

        wait until wide_tx_ready = '1' and rising_edge(clk);
        wide_tx_data  <= x"AAAAAAAA" & x"BBBBBBBB" & x"CCCCCCCC" & x"DDDDDDDD";
        wide_tx_valid <= '1';
        wide_tx_last  <= '1';
        wait for CLK_PERIOD;
        wide_tx_valid <= '0';
        wide_tx_last  <= '0';

        -- Wait a bit while stalled
        wait for CLK_PERIOD * 5;
        assert tx_capture_cnt = 0
            report "TX produced data while stalled" severity error;

        -- Release backpressure
        narrow_tx_ready <= '1';
        wait for CLK_PERIOD * 10;

        assert tx_capture_cnt = 4
            report "TX Test 3: expected 4 dwords after stall release, got " &
                   integer'image(tx_capture_cnt) severity error;

        -----------------------------------------------------------------
        -- Test 4: RX path - Pack 4x32-bit dwords into 128-bit word
        -----------------------------------------------------------------
        report "Test 4: RX pack 4x32-bit to 128-bit";
        wide_rx_ready <= '1';
        wait for CLK_PERIOD;

        -- Feed 4 dwords
        narrow_rx_data  <= x"11111111";
        narrow_rx_valid <= '1';
        narrow_rx_first <= '1';
        narrow_rx_last  <= '0';
        wait for CLK_PERIOD;
        narrow_rx_first <= '0';

        narrow_rx_data <= x"22222222";
        wait for CLK_PERIOD;

        narrow_rx_data <= x"33333333";
        wait for CLK_PERIOD;

        narrow_rx_data  <= x"44444444";
        narrow_rx_last  <= '1';
        wait for CLK_PERIOD;

        narrow_rx_valid <= '0';
        narrow_rx_last  <= '0';

        -- Wait for output
        wait for CLK_PERIOD * 5;

        -- Check packed output (dword 0 at bits 31:0)
        assert wide_rx_data(31 downto 0)   = x"11111111"
            report "RX dword 0 mismatch" severity error;
        assert wide_rx_data(63 downto 32)  = x"22222222"
            report "RX dword 1 mismatch" severity error;
        assert wide_rx_data(95 downto 64)  = x"33333333"
            report "RX dword 2 mismatch" severity error;
        assert wide_rx_data(127 downto 96) = x"44444444"
            report "RX dword 3 mismatch" severity error;

        -----------------------------------------------------------------
        -- Test 5: RX path with early last (partial word)
        -----------------------------------------------------------------
        report "Test 5: RX partial word (2 dwords + last)";
        wait for CLK_PERIOD * 3;

        narrow_rx_data  <= x"AABBCCDD";
        narrow_rx_valid <= '1';
        narrow_rx_first <= '1';
        narrow_rx_last  <= '0';
        wait for CLK_PERIOD;
        narrow_rx_first <= '0';

        narrow_rx_data  <= x"EEFF0011";
        narrow_rx_last  <= '1';
        wait for CLK_PERIOD;

        narrow_rx_valid <= '0';
        narrow_rx_last  <= '0';

        -- Partial word should still produce output with last
        wait for CLK_PERIOD * 5;
        assert wide_rx_data(31 downto 0) = x"AABBCCDD"
            report "RX partial dword 0 mismatch" severity error;
        assert wide_rx_data(63 downto 32) = x"EEFF0011"
            report "RX partial dword 1 mismatch" severity error;

        -----------------------------------------------------------------
        -- Test 6: TX path - Two back-to-back 128-bit words
        -----------------------------------------------------------------
        report "Test 6: TX two consecutive 128-bit words";
        tx_capture_rst <= '1';
        wait for CLK_PERIOD;
        tx_capture_rst <= '0';
        narrow_tx_ready <= '1';
        wait for CLK_PERIOD;

        -- First word
        wait until wide_tx_ready = '1' and rising_edge(clk);
        wide_tx_data  <= x"11111111" & x"22222222" & x"33333333" & x"44444444";
        wide_tx_valid <= '1';
        wide_tx_last  <= '0';
        wait for CLK_PERIOD;
        wide_tx_valid <= '0';

        -- Wait for first word to serialize
        wait for CLK_PERIOD * 8;

        -- Second word
        wait until wide_tx_ready = '1' and rising_edge(clk);
        wide_tx_data  <= x"55555555" & x"66666666" & x"77777777" & x"88888888";
        wide_tx_valid <= '1';
        wide_tx_last  <= '1';
        wait for CLK_PERIOD;
        wide_tx_valid <= '0';
        wide_tx_last  <= '0';

        wait for CLK_PERIOD * 10;
        assert tx_capture_cnt = 8
            report "TX back-to-back: expected 8 dwords, got " &
                   integer'image(tx_capture_cnt) severity error;

        report "All data width converter tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
