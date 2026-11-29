-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_dmem_dma_engine.vhd
-- Standard: VHDL-2008
-- Comprehensive test for unified dmem_dma_engine.
-- Tests both configurations:
--   Mode A (no burst splitter, dword-based, WSTRB) — AHCI path
--   Mode B (burst splitter, beat-index-based) — NVMe path
-- We instantiate Mode A only; Mode B is tested via tb_nvme_ident_dma.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.app_dmem_pkg.all;

entity tb_dmem_dma_engine is
end entity tb_dmem_dma_engine;

architecture tb of tb_dmem_dma_engine is

    constant CLK_PERIOD : time := 6.667 ns;

    signal clk           : std_logic := '0';
    signal rst           : std_logic := '1';

    -- Trigger
    signal trigger_valid : std_logic := '0';
    signal trigger_ready : std_logic;
    signal trigger_addr  : std_logic_vector(63 downto 0) := (others => '0');
    signal trigger_max_idx : std_logic_vector(4 downto 0) := (others => '0');

    -- Done
    signal done          : std_logic;
    signal done_error    : std_logic;

    -- DMEM
    signal dmem_rd_addr  : std_logic_vector(11 downto 0);
    signal dmem_rd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal dmem_base     : std_logic_vector(11 downto 0) := (others => '0');

    -- DMA req/grant interface
    signal dma_req       : std_logic;
    signal dma_addr      : std_logic_vector(63 downto 0);
    signal dma_len       : std_logic_vector(7 downto 0);
    signal dma_grant     : std_logic := '0';
    signal dma_wr_data   : std_logic_vector(127 downto 0);
    signal dma_wr_strb   : std_logic_vector(15 downto 0);
    signal dma_wr_valid  : std_logic;
    signal dma_wr_last   : std_logic;
    signal dma_wr_ready  : std_logic := '0';
    signal dma_wr_resp_err : std_logic := '0';

    -- Mock DMEM
    type mock_dmem_t is array (0 to 63) of std_logic_vector(31 downto 0);
    signal mock_dmem : mock_dmem_t := (others => (others => '0'));

    -- Test tracking
    signal test_phase    : natural := 0;
    signal beats_received: natural := 0;

    -- Captured data for verification
    type captured_t is record
        data : std_logic_vector(127 downto 0);
        strb : std_logic_vector(15 downto 0);
        last : std_logic;
    end record;
    type captured_array_t is array (0 to 15) of captured_t;
    signal captured : captured_array_t;

begin

    clk <= not clk after CLK_PERIOD / 2;

    -- Mock DMEM read: combinational from mock array
    process(dmem_rd_addr, mock_dmem)
        variable idx : natural;
    begin
        idx := safe_to_int(dmem_rd_addr);
        if idx + 3 < mock_dmem'length then
            dmem_rd_data <= mock_dmem(idx + 3) & mock_dmem(idx + 2) &
                           mock_dmem(idx + 1) & mock_dmem(idx);
        else
            dmem_rd_data <= (others => '0');
        end if;
    end process;

    -- DUT: Mode A (no burst splitter, dword-based, WSTRB)
    u_dut : entity work.dmem_dma_engine
        generic map (
            G_ADDR_WIDTH         => 64,
            G_DATA_WIDTH         => 128,
            G_MEM_ADDR_WIDTH     => 12,
            G_MAX_IDX_WIDTH      => 5,
            G_USE_BURST_SPLITTER => false,
            G_IDX_IS_DWORDS      => true
        )
        port map (
            clk             => clk,
            rst             => rst,
            trigger_valid   => trigger_valid,
            trigger_ready   => trigger_ready,
            trigger_addr    => trigger_addr,
            trigger_max_idx => trigger_max_idx,
            done            => done,
            done_error      => done_error,
            dmem_rd_addr    => dmem_rd_addr,
            dmem_rd_data    => dmem_rd_data,
            dmem_base       => dmem_base,
            dma_req         => dma_req,
            dma_addr        => dma_addr,
            dma_len         => dma_len,
            dma_grant       => dma_grant,
            dma_wr_data     => dma_wr_data,
            dma_wr_strb     => dma_wr_strb,
            dma_wr_valid    => dma_wr_valid,
            dma_wr_last     => dma_wr_last,
            dma_wr_ready    => dma_wr_ready,
            dma_wr_resp_err => dma_wr_resp_err,
            -- burst splitter ports (unused)
            dma_req_valid   => open,
            dma_req_addr    => open,
            dma_req_len     => open,
            dma_req_ready   => '0',
            dma_data_valid  => open,
            dma_data        => open,
            dma_data_last   => open,
            dma_data_ready  => '0',
            dma_bresp_valid => '0',
            dma_bresp_error => '0',
            dma_bresp_ready => open
        );

    -- Stimulus
    process
        procedure tick(n : positive := 1) is
        begin
            for i in 1 to n loop
                wait until rising_edge(clk);
            end loop;
        end procedure;

        procedure init_dmem is
        begin
            for i in 0 to 63 loop
                mock_dmem(i) <= std_logic_vector(to_unsigned(16#D000# + i, 32));
            end loop;
        end procedure;

        procedure do_transfer(
            host_addr : std_logic_vector(63 downto 0);
            dwords    : natural;
            base      : natural
        ) is
            variable beat_idx : natural := 0;
        begin
            dmem_base <= std_logic_vector(to_unsigned(base, 12));
            trigger_addr   <= host_addr;
            trigger_max_idx <= std_logic_vector(to_unsigned(dwords, 5));
            trigger_valid  <= '1';
            wait until rising_edge(clk) and trigger_ready = '1';
            trigger_valid <= '0';
            wait until rising_edge(clk);

            -- Wait for DMA request
            while dma_req /= '1' loop
                wait until rising_edge(clk);
            end loop;

            -- Verify request address
            assert dma_addr = host_addr
                report "DMA addr mismatch" severity failure;

            -- Grant
            dma_grant <= '1';
            wait until rising_edge(clk);
            dma_grant <= '0';

            -- Accept write data and capture
            dma_wr_ready <= '1';
            beat_idx := 0;

            while done /= '1' loop
                wait until rising_edge(clk);
                if dma_wr_valid = '1' and dma_wr_ready = '1' then
                    captured(beat_idx).data <= dma_wr_data;
                    captured(beat_idx).strb <= dma_wr_strb;
                    captured(beat_idx).last <= dma_wr_last;
                    beat_idx := beat_idx + 1;
                end if;
            end loop;
            beats_received <= beat_idx;
            dma_wr_ready <= '0';
            wait until rising_edge(clk);
        end procedure;

    begin
        init_dmem;
        tick(5);
        rst <= '0';
        tick(5);

        -----------------------------------------------------------------------
        -- Test 1: 5 dwords (D2H FIS) — 2 beats, last strb=0x000F
        -----------------------------------------------------------------------
        test_phase <= 1;
        do_transfer(x"0000000080000040", 5, DMEM_RFIS_BASE);
        assert done_error = '0' report "T1: unexpected error" severity failure;
        assert beats_received = 2 report "T1: expected 2 beats" severity failure;
        assert captured(0).strb = x"FFFF" report "T1: beat 0 strb" severity failure;
        assert captured(0).last = '0' report "T1: beat 0 not last" severity failure;
        assert captured(1).strb = x"000F" report "T1: beat 1 strb=0x000F" severity failure;
        assert captured(1).last = '1' report "T1: beat 1 is last" severity failure;
        -- Verify DMEM data: word 0 from RFIS base
        assert captured(0).data(31 downto 0) =
            std_logic_vector(to_unsigned(16#D000# + DMEM_RFIS_BASE, 32))
            report "T1: data mismatch" severity failure;
        report "Test 1 (5 dwords, WSTRB) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 2: 2 dwords (SDB FIS) — 1 beat, strb=0x00FF
        -----------------------------------------------------------------------
        test_phase <= 2;
        do_transfer(x"0000000080000058", 2, DMEM_SDBFIS_BASE);
        assert done_error = '0' report "T2: unexpected error" severity failure;
        assert beats_received = 1 report "T2: expected 1 beat" severity failure;
        assert captured(0).strb = x"00FF" report "T2: strb=0x00FF" severity failure;
        assert captured(0).last = '1' report "T2: single beat is last" severity failure;
        report "Test 2 (2 dwords, WSTRB) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 3: 7 dwords — 2 beats, last strb=0x0FFF
        -----------------------------------------------------------------------
        test_phase <= 3;
        do_transfer(x"0000000080000000", 7, DMEM_DSFIS_BASE);
        assert done_error = '0' report "T3: unexpected error" severity failure;
        assert beats_received = 2 report "T3: expected 2 beats" severity failure;
        assert captured(1).strb = x"0FFF" report "T3: last strb=0x0FFF" severity failure;
        assert captured(1).last = '1' report "T3: last beat" severity failure;
        report "Test 3 (7 dwords, WSTRB) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 4: 4 dwords — 1 beat, full strb=0xFFFF
        -----------------------------------------------------------------------
        test_phase <= 4;
        do_transfer(x"0000000080001000", 4, DMEM_SCRATCH_BASE);
        assert done_error = '0' report "T4: unexpected error" severity failure;
        assert beats_received = 1 report "T4: expected 1 beat" severity failure;
        assert captured(0).strb = x"FFFF" report "T4: full strb" severity failure;
        assert captured(0).last = '1' report "T4: single beat is last" severity failure;
        report "Test 4 (4 dwords, full WSTRB) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 5: Back-to-back transfers
        -----------------------------------------------------------------------
        test_phase <= 5;
        do_transfer(x"0000000080000040", 5, DMEM_RFIS_BASE);
        do_transfer(x"0000000080000058", 2, DMEM_SDBFIS_BASE);
        report "Test 5 (back-to-back) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 6: BRESP error injection → done_error='1'
        -----------------------------------------------------------------------
        test_phase <= 6;
        dmem_base <= std_logic_vector(to_unsigned(DMEM_RFIS_BASE, 12));
        trigger_addr   <= x"0000000080000040";
        trigger_max_idx <= std_logic_vector(to_unsigned(5, 5));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';
        wait until rising_edge(clk);

        while dma_req /= '1' loop
            wait until rising_edge(clk);
        end loop;
        dma_grant <= '1';
        wait until rising_edge(clk);
        dma_grant <= '0';

        dma_wr_ready <= '1';
        dma_wr_resp_err <= '0';

        -- Wait for first valid beat, then inject error
        while dma_wr_valid /= '1' loop
            wait until rising_edge(clk);
        end loop;
        wait until rising_edge(clk);
        dma_wr_resp_err <= '1';
        wait until rising_edge(clk);
        dma_wr_resp_err <= '0';

        while done /= '1' loop
            wait until rising_edge(clk);
        end loop;
        dma_wr_ready <= '0';
        assert done_error = '1'
            report "T6: expected done_error='1' after BRESP error injection"
            severity failure;
        report "Test 6 (BRESP error) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 7: 1 dword — 1 beat, strb=0x000F
        -----------------------------------------------------------------------
        test_phase <= 7;
        do_transfer(x"0000000090000000", 1, 0);
        assert done_error = '0' report "T7: unexpected error" severity failure;
        assert beats_received = 1 report "T7: expected 1 beat" severity failure;
        assert captured(0).strb = x"000F" report "T7: 1 dword strb=0x000F" severity failure;
        assert captured(0).last = '1' report "T7: single beat is last" severity failure;
        report "Test 7 (1 dword, minimal transfer) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 8: 8 dwords — 2 beats, both full strb
        -----------------------------------------------------------------------
        test_phase <= 8;
        do_transfer(x"00000000A0000000", 8, 0);
        assert done_error = '0' report "T8: unexpected error" severity failure;
        assert beats_received = 2 report "T8: expected 2 beats" severity failure;
        assert captured(0).strb = x"FFFF" report "T8: beat 0 full strb" severity failure;
        assert captured(1).strb = x"FFFF" report "T8: beat 1 full strb" severity failure;
        assert captured(1).last = '1' report "T8: beat 1 is last" severity failure;
        report "Test 8 (8 dwords, 2 full beats) passed";

        tick(10);
        report "All tb_dmem_dma_engine tests passed" severity note;
        std.env.finish;
    end process;

end architecture tb;
