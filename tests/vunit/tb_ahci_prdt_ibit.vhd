-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_prdt_ibit.vhd
-- Standard: VHDL-2008
-- Testbench for PRDT I-bit (DPS interrupt) functionality
-- Tests: I-bit=1 triggers prdt_dps_pulse, I-bit=0 does not

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.axi_dma_pkg.all;

entity tb_ahci_prdt_ibit is
end entity tb_ahci_prdt_ibit;

architecture sim of tb_ahci_prdt_ibit is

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

    -- Test control
    signal test_done : boolean := false;

    -- Track DPS pulses
    signal dps_count : natural := 0;

    -- DMA write response signals
    signal dma_wr_bresp_valid_s : std_logic := '0';
    signal dma_wr_bresp_err_s   : std_logic := '0';

    -- Memory model state
    signal mem_resp_state : natural := 0;
    signal prdt_i_bit_val : std_logic := '0';  -- configurable I-bit for test

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.ahci_dma_prdt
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
            dma_wr_bresp_valid => dma_wr_bresp_valid_s,
            dma_wr_bresp_err   => dma_wr_bresp_err_s,
            dma_wr_data     => dma_wr_data,
            dma_wr_valid    => dma_wr_valid,
            dma_wr_last     => dma_wr_last,
            dma_wr_ready    => dma_wr_ready,
            sata_data_out      => sata_data_out,
            sata_data_valid    => sata_data_valid,
            sata_data_last     => sata_data_last,
            sata_data_ready    => sata_data_ready,
            sata_data_in       => sata_data_in,
            sata_data_in_valid => sata_data_in_valid,
            sata_data_in_last  => sata_data_in_last,
            sata_data_in_ready => sata_data_in_ready
        );

    -- Count DPS pulses
    p_count_dps : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dps_count <= 0;
            elsif prdt_dps_pulse = '1' then
                dps_count <= dps_count + 1;
            end if;
        end if;
    end process;

    -- Memory model: respond to DMA requests
    -- State 0: idle, 1: delay (let DUT assert rd_ready), 2: read data,
    -- 3: write accept, 4: write bresp
    p_mem : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_grant <= '0';
                dma_rd_valid <= '0';
                dma_rd_last <= '0';
                dma_wr_ready <= '0';
                dma_wr_bresp_valid_s <= '0';
                dma_wr_bresp_err_s   <= '0';
                mem_resp_state <= 0;
            else
                dma_grant <= '0';
                dma_rd_valid <= '0';
                dma_rd_last <= '0';
                dma_wr_ready <= '0';
                dma_wr_bresp_valid_s <= '0';
                dma_wr_bresp_err_s   <= '0';

                case mem_resp_state is
                    when 0 =>  -- Idle: wait for request
                        if dma_req = '1' then
                            dma_grant <= '1';
                            if dma_is_write = '0' then
                                mem_resp_state <= 1;  -- Read: delay then data
                            else
                                mem_resp_state <= 3;  -- Write: accept data
                            end if;
                        end if;

                    when 1 =>  -- Delay: let DUT assert rd_ready before valid
                        mem_resp_state <= 2;

                    when 2 =>  -- Read: send PRDT entry data
                        dma_rd_valid <= '1';
                        -- PRDT entry: I[127] | rsvd[126:118] | DBC[117:96] | rsvd[95:64] | DBA[63:0]
                        dma_rd_data <= prdt_i_bit_val & "000000000" &
                                       std_logic_vector(to_unsigned(15, 22)) &  -- DBC = 15 (16 bytes)
                                       x"00000000" &  -- reserved
                                       x"0000000000001000";  -- DBA = 0x1000
                        if dma_rd_ready = '1' then
                            dma_rd_last <= '1';
                            mem_resp_state <= 0;
                        end if;

                    when 3 =>  -- Write: accept data from DUT
                        dma_wr_ready <= '1';
                        if dma_wr_valid = '1' and dma_wr_last = '1' then
                            dma_wr_ready <= '0';
                            mem_resp_state <= 4;
                        end if;

                    when 4 =>  -- Write response
                        dma_wr_bresp_valid_s <= '1';
                        dma_wr_bresp_err_s   <= '0';
                        mem_resp_state <= 0;

                    when others =>
                        mem_resp_state <= 0;
                end case;
            end if;
        end if;
    end process;

    main : process
    begin
        report "PRDT I-bit (DPS interrupt) Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: PRDT entry with I-bit=1 -> should pulse DPS
        -----------------------------------------------------------------------
        report "Test 1: I-bit=1 triggers DPS pulse";

        prdt_i_bit_val <= '1';
        prdt_base      <= x"0000000000002000";
        prdt_count     <= std_logic_vector(to_unsigned(1, 16));
        prdt_direction <= '0';  -- Read (dev->mem)
        prdt_start     <= '1';
        wait until rising_edge(clk);
        prdt_start     <= '0';

        -- Provide SATA data for write path
        sata_data_in       <= x"DEADBEEFCAFEBABE1234567890ABCDEF";
        sata_data_in_valid <= '1';
        sata_data_in_last  <= '1';

        -- Wait for completion
        for i in 0 to 200 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;

        assert prdt_done = '1'
            report "T1: PRDT should complete" severity error;

        sata_data_in_valid <= '0';
        sata_data_in_last  <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        assert dps_count = 1
            report "T1: Should see 1 DPS pulse for I-bit=1, got " &
                   integer'image(dps_count) severity error;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 2: PRDT entry with I-bit=0 -> no DPS pulse
        -----------------------------------------------------------------------
        report "Test 2: I-bit=0 does not trigger DPS";

        -- Reset DPS counter
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        prdt_i_bit_val <= '0';
        prdt_base      <= x"0000000000002000";
        prdt_count     <= std_logic_vector(to_unsigned(1, 16));
        prdt_direction <= '0';
        prdt_start     <= '1';
        wait until rising_edge(clk);
        prdt_start     <= '0';

        sata_data_in       <= x"DEADBEEFCAFEBABE1234567890ABCDEF";
        sata_data_in_valid <= '1';
        sata_data_in_last  <= '1';

        for i in 0 to 200 loop
            wait until rising_edge(clk);
            exit when prdt_done = '1';
        end loop;

        assert prdt_done = '1'
            report "T2: PRDT should complete" severity error;

        sata_data_in_valid <= '0';
        sata_data_in_last  <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        assert dps_count = 0
            report "T2: Should see 0 DPS pulses for I-bit=0, got " &
                   integer'image(dps_count) severity error;

        report "All PRDT I-bit tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
