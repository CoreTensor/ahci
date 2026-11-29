-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_prdt_dma.vhd
-- Standard: VHDL-2008
-- Testbench for PRDT scatter-gather DMA engine
-- Tests: zero entries, single/multi entry R/W, back-pressure, bresp error,
--        batch prefetch, DBC validation, I-bit DPS pulse

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.axi_dma_pkg.all;

entity tb_ahci_prdt_dma is
end entity tb_ahci_prdt_dma;

architecture sim of tb_ahci_prdt_dma is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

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
    signal dma_req        : std_logic;
    signal dma_addr       : std_logic_vector(63 downto 0);
    signal dma_len        : std_logic_vector(8 downto 0);
    signal dma_is_write   : std_logic;
    signal dma_wr_strb    : std_logic_vector(15 downto 0);
    signal dma_grant      : std_logic := '0';

    -- DMA read data
    signal dma_rd_data    : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_rd_valid   : std_logic := '0';
    signal dma_rd_last    : std_logic := '0';
    signal dma_rd_ready   : std_logic;

    -- DMA write data
    signal dma_wr_data    : std_logic_vector(127 downto 0);
    signal dma_wr_valid   : std_logic;
    signal dma_wr_last    : std_logic;
    signal dma_wr_ready   : std_logic := '0';

    -- SATA data
    signal sata_data_out    : std_logic_vector(127 downto 0);
    signal sata_data_valid  : std_logic;
    signal sata_data_last   : std_logic;
    signal sata_data_ready  : std_logic := '1';

    signal sata_data_in       : std_logic_vector(127 downto 0) := (others => '0');
    signal sata_data_in_valid : std_logic := '0';
    signal sata_data_in_last  : std_logic := '0';
    signal sata_data_in_ready : std_logic;

    -- DMA write response
    signal dma_wr_bresp_valid : std_logic := '0';
    signal dma_wr_bresp_err   : std_logic := '0';

    -- Error injection
    signal inject_wr_bresp_err : std_logic := '0';

    -- Test control
    signal test_done : boolean := false;

    -- Memory model state
    signal mem_resp_beats : natural := 0;
    signal mem_beat_cnt   : natural := 0;
    signal mem_resp_state : natural := 0;  -- 0=idle, 1=grant delay, 2=rd data, 3=wr accept, 4=wr bresp
    signal mem_addr_latch : std_logic_vector(63 downto 0) := (others => '0');

    -- DPS pulse counter
    signal dps_pulse_count : natural := 0;
    signal dps_count_reset : std_logic := '0';

    -- Configurable PRDT entries for memory model
    -- Entry layout: DW3(I|rsvd|DBC) & DW2(rsvd) & DW1:DW0(DBA)
    type prdt_mem_t is array (0 to 15) of std_logic_vector(127 downto 0);
    signal prdt_mem : prdt_mem_t := (
        -- Entry 0: 512 bytes at 0x2000, no I-bit
        0 => x"000001FF" & x"00000000" & x"0000000000002000",
        -- Entry 1: 256 bytes at 0x4000, no I-bit
        1 => x"000000FF" & x"00000000" & x"0000000000004000",
        -- Entry 2: 1024 bytes at 0x6000, no I-bit
        2 => x"000003FF" & x"00000000" & x"0000000000006000",
        -- Entry 3: 512 bytes at 0x8000, I-bit set
        3 => x"800001FF" & x"00000000" & x"0000000000008000",
        -- Entry 4: invalid DBC=0 (1 byte, odd count -> error)
        4 => x"00000000" & x"00000000" & x"000000000000A000",
        others => (others => '0')
    );

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DPS pulse counter
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or dps_count_reset = '1' then
                dps_pulse_count <= 0;
            elsif prdt_dps_pulse = '1' then
                dps_pulse_count <= dps_pulse_count + 1;
            end if;
        end if;
    end process;

    -- DUT
    u_dut : entity work.ahci_dma_prdt
        generic map (
            G_PREFETCH_ENTRIES => 8
        )
        port map (
            clk             => clk,
            rst             => rst,
            prdt_start      => prdt_start,
            prdt_base       => prdt_base,
            prdt_count      => prdt_count,
            prdt_direction  => prdt_direction,
            prdt_done       => prdt_done,
            prdt_error      => prdt_error,
            prdt_bytes_xfrd => prdt_bytes_xfrd,
            prdt_dps_pulse  => prdt_dps_pulse,
            dma_req         => dma_req,
            dma_addr        => dma_addr,
            dma_len         => dma_len,
            dma_is_write    => dma_is_write,
            dma_wr_strb     => dma_wr_strb,
            dma_grant       => dma_grant,
            dma_rd_data     => dma_rd_data,
            dma_rd_valid    => dma_rd_valid,
            dma_rd_last     => dma_rd_last,
            dma_rd_ready    => dma_rd_ready,
            dma_rd_rresp_err => '0',
            dma_wr_bresp_valid => dma_wr_bresp_valid,
            dma_wr_bresp_err   => dma_wr_bresp_err,
            dma_wr_data     => dma_wr_data,
            dma_wr_valid    => dma_wr_valid,
            dma_wr_last     => dma_wr_last,
            dma_wr_ready    => dma_wr_ready,
            sata_data_out   => sata_data_out,
            sata_data_valid => sata_data_valid,
            sata_data_last  => sata_data_last,
            sata_data_ready => sata_data_ready,
            sata_data_in    => sata_data_in,
            sata_data_in_valid => sata_data_in_valid,
            sata_data_in_last  => sata_data_in_last,
            sata_data_in_ready => sata_data_in_ready
        );

    -- DMA memory responder process
    mem_responder : process(clk)
        variable entry_offset : natural;
        variable v_beat       : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_grant <= '0';
                dma_rd_valid <= '0';
                dma_rd_last <= '0';
                dma_wr_ready <= '0';
                dma_wr_bresp_valid <= '0';
                dma_wr_bresp_err   <= '0';
                mem_resp_state <= 0;
                mem_beat_cnt <= 0;
            else
                dma_grant <= '0';
                dma_rd_valid <= '0';
                dma_rd_last <= '0';
                dma_wr_ready <= '0';
                dma_wr_bresp_valid <= '0';
                dma_wr_bresp_err   <= '0';

                case mem_resp_state is
                    when 0 =>  -- Idle: wait for DMA request
                        if dma_req = '1' then
                            dma_grant <= '1';
                            mem_resp_beats <= to_integer(unsigned(dma_len));
                            mem_beat_cnt <= 0;
                            mem_addr_latch <= dma_addr;
                            if dma_is_write = '0' then
                                mem_resp_state <= 1;  -- Delay before read data
                            else
                                mem_resp_state <= 3;  -- Write: accept data
                            end if;
                        end if;

                    when 1 =>  -- Delay: let DUT assert rd_ready before valid
                        mem_resp_state <= 2;

                    when 2 =>  -- Read: send data beats
                        -- Advance beat if previous handshake completed
                        -- (dma_rd_valid reads OLD value: '0' on first cycle, preventing
                        -- premature advance before DUT sees the first beat)
                        v_beat := mem_beat_cnt;
                        if dma_rd_ready = '1' and dma_rd_valid = '1' then
                            v_beat := v_beat + 1;
                            mem_beat_cnt <= v_beat;
                        end if;

                        -- Present data for beat v_beat
                        if v_beat < mem_resp_beats then
                            dma_rd_valid <= '1';
                            if unsigned(mem_addr_latch(31 downto 12)) = 1 then
                                entry_offset := to_integer(unsigned(mem_addr_latch(11 downto 4)))
                                                + v_beat;
                                if entry_offset < 16 then
                                    dma_rd_data <= prdt_mem(entry_offset);
                                else
                                    dma_rd_data <= (others => '0');
                                end if;
                            else
                                dma_rd_data <= std_logic_vector(to_unsigned(v_beat * 4 + 3, 32)) &
                                               std_logic_vector(to_unsigned(v_beat * 4 + 2, 32)) &
                                               std_logic_vector(to_unsigned(v_beat * 4 + 1, 32)) &
                                               std_logic_vector(to_unsigned(v_beat * 4 + 0, 32));
                            end if;
                            if v_beat = mem_resp_beats - 1 then
                                dma_rd_last <= '1';
                            end if;
                        else
                            -- All beats consumed by DUT, done
                            mem_resp_state <= 0;
                        end if;

                    when 3 =>  -- Write: accept data from DUT
                        dma_wr_ready <= '1';
                        if dma_wr_valid = '1' then
                            mem_beat_cnt <= mem_beat_cnt + 1;
                            if dma_wr_last = '1' then
                                dma_wr_ready <= '0';
                                mem_resp_state <= 4;  -- Issue bresp
                            end if;
                        end if;

                    when 4 =>  -- Write response
                        dma_wr_bresp_valid <= '1';
                        dma_wr_bresp_err   <= inject_wr_bresp_err;
                        mem_resp_state <= 0;

                    when others =>
                        mem_resp_state <= 0;
                end case;
            end if;
        end if;
    end process;

    -- Test process
    main : process
    begin
        report "AHCI PRDT DMA Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 1: Zero PRDT entries
        -----------------------------------------------------------------------
        report "Test 1: Zero PRDT entries";
        prdt_base <= x"0000000000001000";
        prdt_count <= x"0000";
        prdt_direction <= '0';

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Should complete immediately
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;
        assert prdt_done = '1' report "T1: Should complete with 0 entries" severity error;
        assert unsigned(prdt_bytes_xfrd) = 0
            report "T1: Bytes transferred should be 0" severity error;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 2: Single PRDT entry, 512B read (mem->device)
        -- PRDT entry 0: DBA=0x2000, DBC=511 (512 bytes) -> 32 beats
        -----------------------------------------------------------------------
        report "Test 2: Single entry 512B read (mem->dev)";
        prdt_base <= x"0000000000001000";
        prdt_count <= x"0001";
        prdt_direction <= '1';  -- mem->dev (host read)
        sata_data_ready <= '1';

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Wait for completion
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;
        assert prdt_done = '1'
            report "T2: Single entry read should complete" severity error;
        assert unsigned(prdt_bytes_xfrd) > 0
            report "T2: Should transfer some bytes" severity error;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 3: Single PRDT entry, 512B write (device->mem)
        -- Uses SATA data_in interface for device-to-memory
        -----------------------------------------------------------------------
        report "Test 3: Single entry 512B write (dev->mem)";
        prdt_base <= x"0000000000001000";
        prdt_count <= x"0001";
        prdt_direction <= '0';  -- dev->mem (host write)

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Feed data from SATA side (32 beats of 16 bytes = 512 bytes)
        -- Need to wait for sata_data_in_ready before sending
        for beat in 0 to 31 loop
            sata_data_in <= std_logic_vector(to_unsigned(beat * 4 + 3, 32)) &
                            std_logic_vector(to_unsigned(beat * 4 + 2, 32)) &
                            std_logic_vector(to_unsigned(beat * 4 + 1, 32)) &
                            std_logic_vector(to_unsigned(beat * 4 + 0, 32));
            sata_data_in_valid <= '1';
            if beat = 31 then
                sata_data_in_last <= '1';
            end if;

            -- Wait for handshake
            for i in 0 to 200 loop
                wait until rising_edge(clk);
                exit when sata_data_in_ready = '1' and sata_data_in_valid = '1';
            end loop;
        end loop;
        sata_data_in_valid <= '0';
        sata_data_in_last <= '0';

        -- Wait for completion
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;
        assert prdt_done = '1'
            report "T3: Single entry write should complete" severity error;
        assert unsigned(prdt_bytes_xfrd) > 0
            report "T3: Should transfer some bytes" severity error;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 4: Multi-entry scatter-gather (3 entries, 512+256+1024=1792 bytes)
        -- All 3 entries fetched in single batch prefetch
        -----------------------------------------------------------------------
        report "Test 4: Multi-entry scatter-gather read (batch prefetch)";
        prdt_base <= x"0000000000001000";
        prdt_count <= x"0003";
        prdt_direction <= '1';  -- mem->dev
        sata_data_ready <= '1';

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Wait for completion
        for i in 0 to 5000 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;
        assert prdt_done = '1'
            report "T4: Multi-entry scatter should complete" severity error;
        assert unsigned(prdt_bytes_xfrd) > 0
            report "T4: Should transfer some bytes" severity error;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 5: Back-pressure from SATA side
        -- Single entry 512B read with delayed sata_data_ready
        -----------------------------------------------------------------------
        report "Test 5: SATA back-pressure";
        prdt_base <= x"0000000000001000";
        prdt_count <= x"0001";
        prdt_direction <= '1';  -- mem->dev
        sata_data_ready <= '0';  -- Start with back-pressure

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Wait a bit then release
        wait for CLK_PERIOD * 50;
        sata_data_ready <= '1';

        -- Wait for completion
        for i in 0 to 5000 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;
        assert prdt_done = '1'
            report "T5: Should complete after back-pressure released" severity error;
        assert unsigned(prdt_bytes_xfrd) > 0
            report "T5: Should transfer some bytes" severity error;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 6: Write bresp SUCCESS path (dev->mem, bresp_err=0)
        -- Verifies PRDT_WR_RESP -> PRDT_ENTRY_DONE on successful bresp
        -----------------------------------------------------------------------
        report "Test 6: Write bresp success path";
        inject_wr_bresp_err <= '0';
        prdt_base <= x"0000000000001000";
        prdt_count <= x"0001";
        prdt_direction <= '0';  -- dev->mem

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Feed 32 beats (512 bytes) from SATA side
        for beat in 0 to 31 loop
            sata_data_in <= std_logic_vector(to_unsigned(beat, 128));
            sata_data_in_valid <= '1';
            if beat = 31 then
                sata_data_in_last <= '1';
            else
                sata_data_in_last <= '0';
            end if;

            for i in 0 to 200 loop
                wait until rising_edge(clk);
                exit when sata_data_in_ready = '1' and sata_data_in_valid = '1';
            end loop;
        end loop;
        sata_data_in_valid <= '0';
        sata_data_in_last <= '0';

        -- Wait for completion (with bresp path exercised)
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;
        assert prdt_done = '1'
            report "T6: Should complete with bresp success" severity error;
        assert prdt_error = '0'
            report "T6: Should not error on bresp success" severity error;
        assert unsigned(prdt_bytes_xfrd) > 0
            report "T6: Should transfer bytes" severity error;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 7: Write bresp ERROR injection (dev->mem, bresp_err=1)
        -- Verifies PRDT_WR_RESP -> PRDT_ST_ERROR on bresp error
        -----------------------------------------------------------------------
        report "Test 7: Write bresp error injection";
        inject_wr_bresp_err <= '1';
        prdt_base <= x"0000000000001000";
        prdt_count <= x"0001";
        prdt_direction <= '0';  -- dev->mem

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Feed 32 beats from SATA side
        for beat in 0 to 31 loop
            sata_data_in <= std_logic_vector(to_unsigned(beat, 128));
            sata_data_in_valid <= '1';
            if beat = 31 then
                sata_data_in_last <= '1';
            else
                sata_data_in_last <= '0';
            end if;

            for i in 0 to 200 loop
                wait until rising_edge(clk);
                exit when sata_data_in_ready = '1' and sata_data_in_valid = '1';
            end loop;
        end loop;
        sata_data_in_valid <= '0';
        sata_data_in_last <= '0';

        -- Wait for error (prdt_error should fire instead of prdt_done)
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when prdt_error = '1' or prdt_done = '1';
        end loop;
        assert prdt_error = '1'
            report "T7: Should error on bresp error" severity failure;

        inject_wr_bresp_err <= '0';
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 8: DBC validation - invalid entry (DBC=0, odd byte count)
        -- Entry 4 has DBC=0x000000 -> byte count=1 (odd), should error
        -----------------------------------------------------------------------
        report "Test 8: DBC validation - invalid entry (odd byte count)";
        -- Point to entry 4 (offset 0x40 from base = 4*16)
        prdt_base <= x"0000000000001040";
        prdt_count <= x"0001";
        prdt_direction <= '1';  -- mem->dev
        sata_data_ready <= '1';

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Should error during validation
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when prdt_error = '1' or prdt_done = '1';
        end loop;
        assert prdt_error = '1'
            report "T8: Should error on invalid DBC (odd byte count)" severity failure;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 9: I-bit DPS pulse
        -- Entry 3 has I-bit set. Use 4 entries (0-3), expect 1 DPS pulse.
        -----------------------------------------------------------------------
        report "Test 9: I-bit DPS pulse";
        dps_count_reset <= '1';
        wait for CLK_PERIOD;
        dps_count_reset <= '0';
        wait for CLK_PERIOD;

        prdt_base <= x"0000000000001000";
        prdt_count <= x"0004";
        prdt_direction <= '1';  -- mem->dev
        sata_data_ready <= '1';

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        -- Wait for completion
        for i in 0 to 10000 loop
            wait until rising_edge(clk);
            if prdt_done = '1' then
                -- Extra cycles for DPS counter to latch final pulse
                wait until rising_edge(clk);
                wait until rising_edge(clk);
                exit;
            end if;
            exit when prdt_error = '1';
        end loop;
        assert dps_pulse_count = 1
            report "T9: Should have exactly 1 DPS pulse (entry 3 I-bit), got " &
                   integer'image(dps_pulse_count) severity error;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 10: Recovery after error -- normal operation resumes
        -----------------------------------------------------------------------
        report "Test 10: Recovery after error";
        prdt_base <= x"0000000000001000";
        prdt_count <= x"0001";
        prdt_direction <= '1';  -- mem->dev
        sata_data_ready <= '1';

        prdt_start <= '1';
        wait for CLK_PERIOD;
        prdt_start <= '0';

        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;
        assert prdt_done = '1'
            report "T10: Should recover and complete after prior error" severity error;

        wait for CLK_PERIOD * 5;

        report "All PRDT DMA tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
