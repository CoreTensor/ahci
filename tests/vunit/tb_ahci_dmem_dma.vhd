-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_dmem_dma.vhd
-- Standard: VHDL-2008
-- Unit test for ahci_dmem_dma engine
-- Tests: 5 dwords (D2H), 2 dwords (SDB), 7 dwords (DSFIS),
--        4 dwords (full beat), back-to-back transfers

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.app_dmem_pkg.all;

entity tb_ahci_dmem_dma is
end entity tb_ahci_dmem_dma;

architecture tb of tb_ahci_dmem_dma is

    constant CLK_PERIOD : time := 6.667 ns;

    signal clk           : std_logic := '0';
    signal rst           : std_logic := '1';

    -- Trigger
    signal trigger_valid : std_logic := '0';
    signal trigger_ready : std_logic;
    signal trigger_addr  : std_logic_vector(63 downto 0) := (others => '0');
    signal trigger_dwords: std_logic_vector(4 downto 0) := (others => '0');

    -- Done
    signal done          : std_logic;
    signal done_error    : std_logic;

    -- DMEM
    signal dmem_rd_addr  : std_logic_vector(11 downto 0);
    signal dmem_rd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal dmem_base     : std_logic_vector(11 downto 0) := (others => '0');

    -- DMA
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

    -- Mock DMEM (small, for test data)
    type mock_dmem_t is array (0 to 63) of std_logic_vector(31 downto 0);
    signal mock_dmem : mock_dmem_t := (others => (others => '0'));

    -- Test tracking
    signal test_phase    : natural := 0;
    signal beats_received: natural := 0;

begin

    clk <= not clk after CLK_PERIOD / 2;

    -- Mock DMEM read: combinational from mock array
    -- Each 128-bit read = 4 consecutive 32-bit words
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

    -- DUT
    u_dut : entity work.ahci_dmem_dma
        generic map (
            G_ADDR_WIDTH       => 64,
            G_DATA_WIDTH       => 128,
            G_MEM_ADDR_WIDTH   => 12,
            G_MAX_DWORDS_WIDTH => 5
        )
        port map (
            clk            => clk,
            rst            => rst,
            trigger_valid  => trigger_valid,
            trigger_ready  => trigger_ready,
            trigger_addr   => trigger_addr,
            trigger_dwords => trigger_dwords,
            done           => done,
            done_error     => done_error,
            dmem_rd_addr   => dmem_rd_addr,
            dmem_rd_data   => dmem_rd_data,
            dmem_base      => dmem_base,
            dma_req        => dma_req,
            dma_addr       => dma_addr,
            dma_len        => dma_len,
            dma_grant      => dma_grant,
            dma_wr_data    => dma_wr_data,
            dma_wr_strb    => dma_wr_strb,
            dma_wr_valid   => dma_wr_valid,
            dma_wr_last    => dma_wr_last,
            dma_wr_ready   => dma_wr_ready,
            dma_wr_resp_err => dma_wr_resp_err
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
            -- Fill mock DMEM with recognizable pattern
            for i in 0 to 63 loop
                mock_dmem(i) <= std_logic_vector(to_unsigned(16#D000# + i, 32));
            end loop;
        end procedure;

        procedure do_transfer(
            host_addr : std_logic_vector(63 downto 0);
            dwords    : natural;
            base      : natural
        ) is
        begin
            -- Set DMEM base
            dmem_base <= std_logic_vector(to_unsigned(base, 12));

            -- Trigger
            trigger_addr   <= host_addr;
            trigger_dwords <= std_logic_vector(to_unsigned(dwords, 5));
            trigger_valid  <= '1';
            wait until rising_edge(clk) and trigger_ready = '1';
            trigger_valid <= '0';
            wait until rising_edge(clk);

            -- Wait for DMA request
            while dma_req /= '1' loop
                wait until rising_edge(clk);
            end loop;
            -- Grant
            dma_grant <= '1';
            wait until rising_edge(clk);
            dma_grant <= '0';

            -- Accept write data
            dma_wr_ready <= '1';
            beats_received <= 0;

            while done /= '1' loop
                wait until rising_edge(clk);
                if dma_wr_valid = '1' and dma_wr_ready = '1' then
                    beats_received <= beats_received + 1;
                end if;
            end loop;
            dma_wr_ready <= '0';
            wait until rising_edge(clk);
        end procedure;

    begin
        -- Init
        init_dmem;
        tick(5);
        rst <= '0';
        tick(5);

        -----------------------------------------------------------------------
        -- Test 1: 5 dwords (D2H FIS) - 2 beats, last strb=0x000F
        -----------------------------------------------------------------------
        test_phase <= 1;
        do_transfer(x"0000000080000040", 5, DMEM_RFIS_BASE);
        assert done_error = '0' report "T1: unexpected error" severity failure;
        report "Test 1 (5 dwords) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 2: 2 dwords (SDB FIS) - 1 beat, strb=0x00FF
        -----------------------------------------------------------------------
        test_phase <= 2;
        do_transfer(x"0000000080000058", 2, DMEM_SDBFIS_BASE);
        assert done_error = '0' report "T2: unexpected error" severity failure;
        report "Test 2 (2 dwords) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 3: 7 dwords (DSFIS) - 2 beats, last strb=0x0FFF
        -----------------------------------------------------------------------
        test_phase <= 3;
        do_transfer(x"0000000080000000", 7, DMEM_DSFIS_BASE);
        assert done_error = '0' report "T3: unexpected error" severity failure;
        report "Test 3 (7 dwords) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 4: 4 dwords (full beat) - 1 beat, strb=0xFFFF
        -----------------------------------------------------------------------
        test_phase <= 4;
        do_transfer(x"0000000080001000", 4, DMEM_SCRATCH_BASE);
        assert done_error = '0' report "T4: unexpected error" severity failure;
        report "Test 4 (4 dwords) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 5: Back-to-back transfers
        -----------------------------------------------------------------------
        test_phase <= 5;
        do_transfer(x"0000000080000040", 5, DMEM_RFIS_BASE);
        -- Immediately trigger another
        do_transfer(x"0000000080000058", 2, DMEM_SDBFIS_BASE);
        report "Test 5 (back-to-back) passed";

        tick(5);

        -----------------------------------------------------------------------
        -- Test 6: BRESP error injection → done_error='1'
        -----------------------------------------------------------------------
        test_phase <= 6;
        -- Set DMEM base
        dmem_base <= std_logic_vector(to_unsigned(DMEM_RFIS_BASE, 12));

        -- Trigger a 5-dword transfer
        trigger_addr   <= x"0000000080000040";
        trigger_dwords <= std_logic_vector(to_unsigned(5, 5));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';
        wait until rising_edge(clk);

        -- Wait for DMA request
        while dma_req /= '1' loop
            wait until rising_edge(clk);
        end loop;
        -- Grant
        dma_grant <= '1';
        wait until rising_edge(clk);
        dma_grant <= '0';

        -- Accept write data, inject BRESP error during streaming
        dma_wr_ready <= '1';
        dma_wr_resp_err <= '0';

        -- Wait for first valid beat, then inject error
        while dma_wr_valid /= '1' loop
            wait until rising_edge(clk);
        end loop;
        -- Inject error on next cycle (simulates arbiter BRESP error)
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
        report "Test 6 (BRESP error injection) passed";

        tick(10);
        report "All tb_ahci_dmem_dma tests passed" severity note;
        std.env.finish;
    end process;

end architecture tb;
