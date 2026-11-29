-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_prdt_boundary.vhd
-- Standard: VHDL-2008
-- PRDT 4KB boundary edge cases
-- Tests: aligned, cross-page split, zero PRDT, partial beat WSTRB

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.axi_dma_pkg.all;

entity tb_prdt_boundary is
end entity tb_prdt_boundary;

architecture sim of tb_prdt_boundary is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- Control
    signal prdt_start      : std_logic := '0';
    signal prdt_base       : std_logic_vector(63 downto 0) := (others => '0');
    signal prdt_count      : std_logic_vector(15 downto 0) := (others => '0');
    signal prdt_direction  : std_logic := '0';
    signal prdt_done       : std_logic;
    signal prdt_error      : std_logic;
    signal prdt_bytes_xfrd : std_logic_vector(31 downto 0);
    signal prdt_dps_pulse  : std_logic;

    -- DMA request
    signal dma_req         : std_logic;
    signal dma_addr        : std_logic_vector(63 downto 0);
    signal dma_len         : std_logic_vector(8 downto 0);
    signal dma_is_write    : std_logic;
    signal dma_wr_strb     : std_logic_vector(15 downto 0);
    signal dma_grant       : std_logic := '0';

    -- DMA read data (mem->device direction)
    signal dma_rd_data     : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_rd_valid    : std_logic := '0';
    signal dma_rd_last     : std_logic := '0';
    signal dma_rd_ready    : std_logic;

    -- DMA write data (device->mem direction)
    signal dma_wr_data     : std_logic_vector(127 downto 0);
    signal dma_wr_valid    : std_logic;
    signal dma_wr_last     : std_logic;
    signal dma_wr_ready    : std_logic := '0';

    -- DMA read response error
    signal dma_rd_rresp_err : std_logic := '0';

    -- SATA data (mem->device)
    signal sata_data_out   : std_logic_vector(127 downto 0);
    signal sata_data_valid : std_logic;
    signal sata_data_last  : std_logic;
    signal sata_data_ready : std_logic := '1';

    -- SATA data (device->mem)
    signal sata_data_in       : std_logic_vector(127 downto 0) := (others => '0');
    signal sata_data_in_valid : std_logic := '0';
    signal sata_data_in_last  : std_logic := '0';
    signal sata_data_in_ready : std_logic;

    signal test_done : boolean := false;

    -- DMA request log for verification (up to 16 requests)
    type dma_log_entry_t is record
        addr     : std_logic_vector(63 downto 0);
        len      : unsigned(8 downto 0);
        strb     : std_logic_vector(15 downto 0);
        is_write : std_logic;
    end record;
    type dma_log_array_t is array(0 to 15) of dma_log_entry_t;
    signal dma_log       : dma_log_array_t;
    signal dma_log_idx   : natural := 0;
    signal dma_log_reset : std_logic := '0';
    signal dma_log_en    : std_logic := '1';

    -- Memory responder state
    signal mem_resp_beats : natural := 0;
    signal mem_beat_cnt   : natural := 0;
    signal mem_resp_state : natural := 0;
    signal mem_is_fetch   : boolean := false;

    -- PRDT entry data (set by test before prdt_start)
    signal prdt_entry_data : std_logic_vector(127 downto 0) := (others => '0');

    -- Helper: build a PRDT entry (128 bits)
    -- Layout: [127]=I, [117:96]=DBC(zero-based), [95:64]=reserved, [63:0]=DBA
    function build_prdt_entry(
        dba   : std_logic_vector(63 downto 0);
        dbc   : unsigned(21 downto 0);
        i_bit : std_logic
    ) return std_logic_vector is
        variable entry : std_logic_vector(127 downto 0) := (others => '0');
    begin
        entry(63 downto 0)   := dba;
        entry(117 downto 96) := std_logic_vector(dbc);
        entry(127)           := i_bit;
        return entry;
    end function;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.ahci_dma_prdt
        port map (
            clk                => clk,
            rst                => rst,
            prdt_start         => prdt_start,
            prdt_base          => prdt_base,
            prdt_count         => prdt_count,
            prdt_direction     => prdt_direction,
            prdt_done          => prdt_done,
            prdt_error         => prdt_error,
            prdt_bytes_xfrd    => prdt_bytes_xfrd,
            prdt_dps_pulse     => prdt_dps_pulse,
            dma_req            => dma_req,
            dma_addr           => dma_addr,
            dma_len            => dma_len,
            dma_is_write       => dma_is_write,
            dma_wr_strb        => dma_wr_strb,
            dma_grant          => dma_grant,
            dma_rd_data        => dma_rd_data,
            dma_rd_valid       => dma_rd_valid,
            dma_rd_last        => dma_rd_last,
            dma_rd_ready       => dma_rd_ready,
            dma_rd_rresp_err   => dma_rd_rresp_err,
            dma_wr_bresp_valid => '0',
            dma_wr_bresp_err   => '0',
            dma_wr_data        => dma_wr_data,
            dma_wr_valid       => dma_wr_valid,
            dma_wr_last        => dma_wr_last,
            dma_wr_ready       => dma_wr_ready,
            sata_data_out      => sata_data_out,
            sata_data_valid    => sata_data_valid,
            sata_data_last     => sata_data_last,
            sata_data_ready    => sata_data_ready,
            sata_data_in       => sata_data_in,
            sata_data_in_valid => sata_data_in_valid,
            sata_data_in_last  => sata_data_in_last,
            sata_data_in_ready => sata_data_in_ready
        );

    ---------------------------------------------------------------------------
    -- Memory responder: grants DMA requests and services read/write data
    -- For PRDT fetch: returns prdt_entry_data
    -- For data reads: returns pattern data with correct last signal
    -- For data writes: accepts data beats
    ---------------------------------------------------------------------------
    mem_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_grant      <= '0';
                dma_rd_valid   <= '0';
                dma_rd_last    <= '0';
                dma_wr_ready   <= '0';
                mem_resp_state <= 0;
                mem_beat_cnt   <= 0;
            else
                dma_grant    <= '0';
                dma_rd_valid <= '0';
                dma_rd_last  <= '0';
                dma_wr_ready <= '0';

                if dma_log_reset = '1' then
                    dma_log_idx <= 0;
                end if;

                case mem_resp_state is
                    when 0 =>  -- Idle: wait for DMA request
                        if dma_req = '1' then
                            -- Detect PRDT fetch vs data transfer
                            -- PRDT fetch: is_write=0, addr=prdt_base
                            if dma_is_write = '0' and
                               unsigned(dma_addr) = unsigned(prdt_base) then
                                mem_is_fetch <= true;
                            else
                                mem_is_fetch <= false;
                                -- Log data transfer requests
                                if dma_log_en = '1' and dma_log_idx < 16 then
                                    dma_log(dma_log_idx).addr     <= dma_addr;
                                    dma_log(dma_log_idx).len      <= unsigned(dma_len);
                                    dma_log(dma_log_idx).strb     <= dma_wr_strb;
                                    dma_log(dma_log_idx).is_write <= dma_is_write;
                                    dma_log_idx <= dma_log_idx + 1;
                                end if;
                            end if;

                            dma_grant      <= '1';
                            mem_resp_beats <= to_integer(unsigned(dma_len));
                            mem_beat_cnt   <= 0;

                            if dma_is_write = '0' then
                                mem_resp_state <= 1;  -- Read path
                            else
                                mem_resp_state <= 3;  -- Write path
                            end if;
                        end if;

                    when 1 =>  -- Delay: let DUT assert rd_ready
                        mem_resp_state <= 2;

                    when 2 =>  -- Read: send data beats
                        dma_rd_valid <= '1';
                        if mem_is_fetch then
                            dma_rd_data <= prdt_entry_data;
                        else
                            dma_rd_data <= std_logic_vector(to_unsigned(mem_beat_cnt, 128));
                        end if;

                        if dma_rd_ready = '1' then
                            mem_beat_cnt <= mem_beat_cnt + 1;
                            if mem_beat_cnt + 1 >= mem_resp_beats then
                                dma_rd_last    <= '1';
                                mem_resp_state <= 0;
                            end if;
                        end if;

                    when 3 =>  -- Write: accept data
                        dma_wr_ready <= '1';
                        if dma_wr_valid = '1' then
                            mem_beat_cnt <= mem_beat_cnt + 1;
                            if dma_wr_last = '1' then
                                mem_resp_state <= 0;
                            end if;
                        end if;

                    when others =>
                        mem_resp_state <= 0;
                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Test process
    -- Uses READ direction (mem->dev, prdt_direction='1') so that 4KB boundary
    -- splitting is fully visible: each chunk produces a separate DMA read
    -- request with its own address and length.
    ---------------------------------------------------------------------------
    main : process
        variable burst_end   : unsigned(63 downto 0);
        variable page_start  : unsigned(63 downto 0);
        variable page_end    : unsigned(63 downto 0);
        variable done_seen   : boolean;
    begin
        report "TB prdt_boundary starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: 4KB-aligned (DBA=0x2000, DBC=4095 -> 4096 bytes)
        -- Fully page-aligned: single 256-beat DMA read, no split needed
        -----------------------------------------------------------------------
        report "Test 1: 4KB-aligned, no split";
        dma_log_reset <= '1';
        wait until rising_edge(clk);
        dma_log_reset <= '0';
        dma_log_en    <= '1';

        prdt_entry_data <= build_prdt_entry(x"0000000000002000", to_unsigned(4095, 22), '0');
        prdt_base       <= x"0000000000400000";
        prdt_count      <= x"0001";
        prdt_direction  <= '1';  -- mem->dev (DMA read)
        sata_data_ready <= '1';
        prdt_start      <= '1';
        wait until rising_edge(clk);
        prdt_start      <= '0';

        -- Wait for done (PRDT fetch + 256 read beats + overhead)
        done_seen := false;
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            if prdt_done = '1' then done_seen := true; exit; end if;
        end loop;
        dma_log_en <= '0';

        assert done_seen
            report "T1: prdt_done not asserted" severity failure;
        assert prdt_error = '0'
            report "T1: unexpected error" severity failure;

        -- Verify: single data DMA read at 0x2000, 256 beats
        assert dma_log_idx = 1
            report "T1: expected 1 DMA data request, got " & integer'image(dma_log_idx)
            severity failure;
        assert dma_log(0).addr = x"0000000000002000"
            report "T1: DMA addr wrong" severity failure;
        assert dma_log(0).len = to_unsigned(256, 9)
            report "T1: expected 256 beats" severity failure;

        report "Test 1 PASSED";
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 2: Cross-boundary split
        -- DBA=0x0F00 (offset 0xF00 within page), DBC=8191 (8192 bytes)
        -- bytes_to_boundary = 4096 - 0xF00 = 256
        -- Expected chunks:
        --   Chunk 0: addr=0x0F00, 256 bytes  = 16 beats (to page boundary)
        --   Chunk 1: addr=0x1000, 4096 bytes = 256 beats (full page)
        --   Chunk 2: addr=0x2000, 3840 bytes = 240 beats (remaining)
        -- NO burst may cross a 4KB boundary.
        -----------------------------------------------------------------------
        report "Test 2: Cross-boundary split (8KB at 0xF00)";
        dma_log_reset <= '1';
        wait until rising_edge(clk);
        dma_log_reset <= '0';
        dma_log_en    <= '1';

        prdt_entry_data <= build_prdt_entry(x"0000000000000F00", to_unsigned(8191, 22), '0');
        prdt_base       <= x"0000000000400000";
        prdt_count      <= x"0001";
        prdt_direction  <= '1';  -- mem->dev (DMA read)
        sata_data_ready <= '1';
        prdt_start      <= '1';
        wait until rising_edge(clk);
        prdt_start      <= '0';

        -- Wait for done (PRDT fetch + 3 chunks + overhead)
        done_seen := false;
        for i in 0 to 3000 loop
            wait until rising_edge(clk);
            if prdt_done = '1' then done_seen := true; exit; end if;
        end loop;
        dma_log_en <= '0';

        assert done_seen
            report "T2: prdt_done not asserted" severity failure;
        assert prdt_error = '0'
            report "T2: unexpected error" severity failure;

        -- Must have exactly 3 DMA data requests (3 chunks)
        assert dma_log_idx = 3
            report "T2: expected 3 DMA chunks, got " & integer'image(dma_log_idx)
            severity failure;

        -- Chunk 0: 256 bytes @ 0x0F00 = 16 beats
        assert dma_log(0).addr = x"0000000000000F00"
            report "T2: chunk 0 addr wrong" severity failure;
        assert dma_log(0).len = to_unsigned(16, 9)
            report "T2: chunk 0 expected 16 beats, got " &
                   integer'image(to_integer(dma_log(0).len))
            severity failure;

        -- Chunk 1: 4096 bytes @ 0x1000 = 256 beats
        assert dma_log(1).addr = x"0000000000001000"
            report "T2: chunk 1 addr wrong" severity failure;
        assert dma_log(1).len = to_unsigned(256, 9)
            report "T2: chunk 1 expected 256 beats, got " &
                   integer'image(to_integer(dma_log(1).len))
            severity failure;

        -- Chunk 2: 3840 bytes @ 0x2000 = 240 beats
        assert dma_log(2).addr = x"0000000000002000"
            report "T2: chunk 2 addr wrong" severity failure;
        assert dma_log(2).len = to_unsigned(240, 9)
            report "T2: chunk 2 expected 240 beats, got " &
                   integer'image(to_integer(dma_log(2).len))
            severity failure;

        -- Verify NO burst crosses a 4KB boundary
        for c in 0 to 2 loop
            burst_end  := unsigned(dma_log(c).addr) +
                          resize(dma_log(c).len * 16, 64) - 1;
            page_start := unsigned(dma_log(c).addr) and
                          not to_unsigned(4095, 64);
            page_end   := page_start + 4095;
            assert burst_end <= page_end
                report "T2: chunk " & integer'image(c) &
                       " crosses 4KB boundary!" severity failure;
        end loop;

        report "Test 2 PASSED";
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 3: Zero PRDT count
        -- Immediate prdt_done
        -----------------------------------------------------------------------
        report "Test 3: Zero PRDT count";
        prdt_base      <= x"0000000000400000";
        prdt_count     <= x"0000";
        prdt_direction <= '1';
        prdt_start     <= '1';
        wait until rising_edge(clk);
        prdt_start     <= '0';

        done_seen := false;
        for i in 0 to 10 loop
            wait until rising_edge(clk);
            if prdt_done = '1' then done_seen := true; exit; end if;
        end loop;
        assert done_seen
            report "T3: prdt_done not asserted for zero count" severity failure;

        report "Test 3 PASSED";
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 4: Partial beat — 20 bytes at page-aligned address
        -- 20 bytes = 1 full beat (16B) + 4 bytes partial = 2 beats
        -- Last beat WSTRB should be x"000F" (1 dword)
        -----------------------------------------------------------------------
        report "Test 4: Partial beat WSTRB";
        dma_log_reset <= '1';
        wait until rising_edge(clk);
        dma_log_reset <= '0';
        dma_log_en    <= '1';

        prdt_entry_data <= build_prdt_entry(x"0000000000003000", to_unsigned(19, 22), '0');
        prdt_base       <= x"0000000000400000";
        prdt_count      <= x"0001";
        prdt_direction  <= '1';  -- mem->dev (DMA read)
        sata_data_ready <= '1';
        prdt_start      <= '1';
        wait until rising_edge(clk);
        prdt_start      <= '0';

        done_seen := false;
        for i in 0 to 500 loop
            wait until rising_edge(clk);
            if prdt_done = '1' then done_seen := true; exit; end if;
        end loop;
        dma_log_en <= '0';

        assert done_seen
            report "T4: prdt_done not asserted" severity failure;
        assert prdt_error = '0'
            report "T4: unexpected error" severity failure;

        -- Verify single DMA request, 2 beats, partial WSTRB
        assert dma_log_idx = 1
            report "T4: expected 1 DMA request, got " & integer'image(dma_log_idx)
            severity failure;
        assert dma_log(0).len = to_unsigned(2, 9)
            report "T4: expected 2 beats, got " &
                   integer'image(to_integer(dma_log(0).len))
            severity failure;
        -- 20 mod 16 = 4 bytes remainder -> WSTRB x"000F"
        assert dma_log(0).strb = x"000F"
            report "T4: expected WSTRB x000F for 4-byte remainder" severity failure;

        report "Test 4 PASSED";
        wait for CLK_PERIOD * 4;

        report "All prdt_boundary tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
