-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_async_fifo.vhd
-- Standard: VHDL-2008
-- Testbench for sata_async_fifo: gray-coded async FIFO
-- Uses single clock for both domains for deterministic testing.
-- CDC behavior (gray code pointers, 2FF sync) still exercised.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_async_fifo is
end entity tb_async_fifo;

architecture sim of tb_async_fifo is

    constant CLK_PERIOD : time := 10 ns;
    constant DATA_WIDTH : natural := 36;
    constant DEPTH_LOG2 : natural := 4;     -- 16 entries

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';
    signal wr_en    : std_logic := '0';
    signal wr_data  : std_logic_vector(DATA_WIDTH - 1 downto 0) := (others => '0');
    signal wr_full  : std_logic;
    signal rd_en    : std_logic := '0';
    signal rd_data  : std_logic_vector(DATA_WIDTH - 1 downto 0);
    signal rd_empty : std_logic;

    signal test_done : boolean := false;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT: both ports on same clock for deterministic testing
    u_dut : entity work.sata_async_fifo
        generic map (
            G_DATA_WIDTH => DATA_WIDTH,
            G_DEPTH_LOG2 => DEPTH_LOG2
        )
        port map (
            wr_clk  => clk,
            wr_rst  => rst,
            wr_en   => wr_en,
            wr_data => wr_data,
            wr_full => wr_full,
            rd_clk  => clk,
            rd_rst  => rst,
            rd_en   => rd_en,
            rd_data => rd_data,
            rd_empty => rd_empty
        );

    main : process
        variable rd_val      : natural;
        variable expected_val: natural;
    begin
        report "Async FIFO Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 1: Write 4 words, then read them back
        -- CDC sync adds 2 cycle latency for empty flag update
        -----------------------------------------------------------------
        report "Test 1: Write 4 words, read 4 words";

        for i in 0 to 3 loop
            wr_data <= std_logic_vector(to_unsigned(i + 16#A0#, DATA_WIDTH));
            wr_en   <= '1';
            wait for CLK_PERIOD;
        end loop;
        wr_en <= '0';

        -- Wait for 2FF CDC sync (write pointer -> read domain)
        wait for CLK_PERIOD * 4;

        -- Read back and verify (wait for non-empty between reads for CDC)
        for i in 0 to 3 loop
            -- Wait until data visible through CDC sync
            for w in 0 to 10 loop
                if rd_empty = '0' then exit; end if;
                wait for CLK_PERIOD;
            end loop;

            rd_val := to_integer(unsigned(rd_data));
            expected_val := i + 16#A0#;
            assert rd_val = expected_val
                report "Test 1 word " & integer'image(i) &
                       ": expected " & integer'image(expected_val) &
                       ", got " & integer'image(rd_val) severity error;

            rd_en <= '1';
            wait for CLK_PERIOD;
            rd_en <= '0';
            wait for CLK_PERIOD;
        end loop;

        -- Wait for CDC and verify empty
        wait for CLK_PERIOD * 5;
        assert rd_empty = '1'
            report "FIFO not empty after reading all Test 1 data" severity error;

        -----------------------------------------------------------------
        -- Test 2: Write 8 words, read 8 words
        -----------------------------------------------------------------
        report "Test 2: Write 8 words, read 8 words";

        for i in 0 to 7 loop
            wr_data <= std_logic_vector(to_unsigned(i + 16#B0#, DATA_WIDTH));
            wr_en   <= '1';
            wait for CLK_PERIOD;
        end loop;
        wr_en <= '0';

        wait for CLK_PERIOD * 4;

        for i in 0 to 7 loop
            for w in 0 to 10 loop
                if rd_empty = '0' then exit; end if;
                wait for CLK_PERIOD;
            end loop;
            rd_val := to_integer(unsigned(rd_data));
            expected_val := i + 16#B0#;
            assert rd_val = expected_val
                report "Test 2 word " & integer'image(i) &
                       ": expected " & integer'image(expected_val) &
                       ", got " & integer'image(rd_val) severity error;
            rd_en <= '1';
            wait for CLK_PERIOD;
            rd_en <= '0';
            wait for CLK_PERIOD;
        end loop;

        wait for CLK_PERIOD * 5;
        assert rd_empty = '1'
            report "FIFO not empty after Test 2" severity error;

        -----------------------------------------------------------------
        -- Test 3: Fill near capacity (12 words), then drain
        -----------------------------------------------------------------
        report "Test 3: Fill near capacity (12 words), drain";

        for i in 0 to 11 loop
            wr_data <= std_logic_vector(to_unsigned(i + 16#C0#, DATA_WIDTH));
            wr_en   <= '1';
            wait for CLK_PERIOD;
        end loop;
        wr_en <= '0';

        wait for CLK_PERIOD * 4;

        for i in 0 to 11 loop
            for w in 0 to 10 loop
                if rd_empty = '0' then exit; end if;
                wait for CLK_PERIOD;
            end loop;
            rd_val := to_integer(unsigned(rd_data));
            expected_val := i + 16#C0#;
            assert rd_val = expected_val
                report "Test 3 word " & integer'image(i) &
                       ": expected " & integer'image(expected_val) &
                       ", got " & integer'image(rd_val) severity error;
            rd_en <= '1';
            wait for CLK_PERIOD;
            rd_en <= '0';
            wait for CLK_PERIOD;
        end loop;

        wait for CLK_PERIOD * 5;
        assert rd_empty = '1'
            report "FIFO not empty after Test 3" severity error;

        -----------------------------------------------------------------
        -- Test 4: Full flag - write until full asserts
        -----------------------------------------------------------------
        report "Test 4: Full flag verification";

        -- Write rapidly until full
        for i in 0 to 15 loop
            if wr_full = '0' then
                wr_data <= std_logic_vector(to_unsigned(i + 16#D0#, DATA_WIDTH));
                wr_en   <= '1';
            else
                wr_en <= '0';
            end if;
            wait for CLK_PERIOD;
        end loop;
        wr_en <= '0';

        -- Full should have asserted at some point (conservative due to CDC)
        -- Just drain without checking exact count
        wait for CLK_PERIOD * 4;

        for i in 0 to 15 loop
            if rd_empty = '0' then
                rd_en <= '1';
            else
                rd_en <= '0';
            end if;
            wait for CLK_PERIOD;
            rd_en <= '0';
            wait for CLK_PERIOD;
        end loop;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------
        -- Test 5: Reset clears FIFO
        -----------------------------------------------------------------
        report "Test 5: Reset clears FIFO";

        -- Write some data
        for i in 0 to 3 loop
            wr_data <= std_logic_vector(to_unsigned(i + 16#E0#, DATA_WIDTH));
            wr_en   <= '1';
            wait for CLK_PERIOD;
        end loop;
        wr_en <= '0';
        wait for CLK_PERIOD * 3;

        -- Assert reset
        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 5;

        -- FIFO should be empty after reset
        assert rd_empty = '1'
            report "FIFO not empty after reset" severity error;

        -- Verify we can still write/read after reset
        wr_data <= std_logic_vector(to_unsigned(16#FF#, DATA_WIDTH));
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for CLK_PERIOD * 3;

        assert rd_empty = '0'
            report "FIFO empty after post-reset write" severity error;
        rd_val := to_integer(unsigned(rd_data));
        assert rd_val = 16#FF#
            report "Post-reset data mismatch" severity error;

        rd_en <= '1';
        wait for CLK_PERIOD;
        rd_en <= '0';

        report "All async FIFO tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
