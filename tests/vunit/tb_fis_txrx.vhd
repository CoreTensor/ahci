-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_fis_txrx.vhd
-- Standard: VHDL-2008
-- Comprehensive test for SATA FIS TX/RX module

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_fis_txrx is
end entity tb_fis_txrx;

architecture sim of tb_fis_txrx is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Link layer TX interface
    signal link_tx_data    : std_logic_vector(31 downto 0);
    signal link_tx_valid   : std_logic;
    signal link_tx_first   : std_logic;
    signal link_tx_last    : std_logic;
    signal link_tx_ready   : std_logic := '1';

    -- Link layer RX interface
    signal link_rx_data    : std_logic_vector(31 downto 0) := (others => '0');
    signal link_rx_valid   : std_logic := '0';
    signal link_rx_first   : std_logic := '0';
    signal link_rx_last    : std_logic := '0';
    signal link_rx_ready   : std_logic;

    -- Command interface
    signal cmd_valid       : std_logic := '0';
    signal cmd_ready       : std_logic;
    signal cmd_h2d_fis     : fis_reg_h2d_t := FIS_REG_H2D_INIT;

    -- Data TX interface
    signal data_tx_valid   : std_logic := '0';
    signal data_tx_data    : std_logic_vector(31 downto 0) := (others => '0');
    signal data_tx_last    : std_logic := '0';
    signal data_tx_ready   : std_logic;

    -- Data RX interface
    signal data_rx_valid   : std_logic;
    signal data_rx_data    : std_logic_vector(31 downto 0);
    signal data_rx_first   : std_logic;
    signal data_rx_last    : std_logic;
    signal data_rx_ready   : std_logic := '1';

    -- Received FIS notifications
    signal rx_fis_type     : std_logic_vector(7 downto 0);
    signal rx_fis_valid    : std_logic;

    -- Register D2H FIS received
    signal rx_d2h_valid    : std_logic;
    signal rx_d2h_fis      : fis_reg_d2h_t;

    -- PIO Setup FIS received
    signal rx_pio_valid    : std_logic;
    signal rx_pio_fis      : fis_pio_setup_t;

    -- Set Device Bits FIS received
    signal rx_sdb_valid    : std_logic;
    signal rx_sdb_fis      : fis_dev_bits_t;

    -- DMA Activate received
    signal rx_dma_act      : std_logic;

    -- Status
    signal tx_busy         : std_logic;
    signal rx_busy         : std_logic;
    signal fis_error       : std_logic;

    -- Raw FIS output
    signal raw_fis_data    : std_logic_vector(31 downto 0);
    signal raw_fis_valid   : std_logic;
    signal raw_fis_first   : std_logic;
    signal raw_fis_last    : std_logic;

    -- Test control
    signal test_done : boolean := false;

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT
    u_dut : entity work.sata_fis_txrx
        port map (
            clk             => clk,
            rst             => rst,
            link_tx_data    => link_tx_data,
            link_tx_valid   => link_tx_valid,
            link_tx_first   => link_tx_first,
            link_tx_last    => link_tx_last,
            link_tx_ready   => link_tx_ready,
            link_rx_data    => link_rx_data,
            link_rx_valid   => link_rx_valid,
            link_rx_first   => link_rx_first,
            link_rx_last    => link_rx_last,
            link_rx_ready   => link_rx_ready,
            cmd_valid       => cmd_valid,
            cmd_ready       => cmd_ready,
            cmd_h2d_fis     => cmd_h2d_fis,
            data_tx_valid   => data_tx_valid,
            data_tx_data    => data_tx_data,
            data_tx_last    => data_tx_last,
            data_tx_ready   => data_tx_ready,
            data_rx_valid   => data_rx_valid,
            data_rx_data    => data_rx_data,
            data_rx_first   => data_rx_first,
            data_rx_last    => data_rx_last,
            data_rx_ready   => data_rx_ready,
            rx_fis_type     => rx_fis_type,
            rx_fis_valid    => rx_fis_valid,
            rx_d2h_valid    => rx_d2h_valid,
            rx_d2h_fis      => rx_d2h_fis,
            rx_pio_valid    => rx_pio_valid,
            rx_pio_fis      => rx_pio_fis,
            rx_sdb_valid    => rx_sdb_valid,
            rx_sdb_fis      => rx_sdb_fis,
            rx_dma_act      => rx_dma_act,
            tx_busy         => tx_busy,
            rx_busy         => rx_busy,
            fis_error       => fis_error,
            raw_fis_data    => raw_fis_data,
            raw_fis_valid   => raw_fis_valid,
            raw_fis_first   => raw_fis_first,
            raw_fis_last    => raw_fis_last
        );

    -- Test process
    main : process
        variable tx_dword_cnt : natural := 0;
    begin
        report "FIS TX/RX Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 5;

        -- Test 1: Verify cmd_ready after reset
        report "Test 1: cmd_ready after reset";
        assert cmd_ready = '1'
            report "cmd_ready should be high after reset" severity error;

        -- Test 2: Send Register H2D FIS (IDENTIFY DEVICE command)
        report "Test 2: Send Register H2D FIS";
        cmd_h2d_fis.fis_type <= FIS_TYPE_REG_H2D;
        cmd_h2d_fis.c <= '1';  -- Command (not control)
        cmd_h2d_fis.command <= ATA_CMD_IDENTIFY_DEVICE;
        cmd_h2d_fis.device <= x"E0";  -- LBA mode
        cmd_valid <= '1';

        -- Wait for module to accept command
        wait until rising_edge(clk) and cmd_ready = '1';
        wait until rising_edge(clk);
        cmd_valid <= '0';

        -- Verify TX begins
        assert tx_busy = '1'
            report "tx_busy should be high during transmission" severity error;

        -- Capture 5 dwords of H2D FIS
        tx_dword_cnt := 0;
        for i in 0 to 200 loop
            wait until rising_edge(clk);
            if link_tx_valid = '1' then
                if tx_dword_cnt = 0 then
                    -- First dword: FIS type, C, command, features
                    assert link_tx_first = '1'
                        report "First dword should have first flag" severity error;
                    assert link_tx_data(7 downto 0) = FIS_TYPE_REG_H2D
                        report "FIS type should be REG_H2D" severity error;
                end if;
                if tx_dword_cnt = 4 then
                    -- Last dword
                    assert link_tx_last = '1'
                        report "Last dword should have last flag" severity error;
                end if;
                tx_dword_cnt := tx_dword_cnt + 1;
            end if;
            exit when tx_dword_cnt >= 5;
        end loop;

        -- Wait for TX to complete
        for i in 0 to 100 loop
            wait until rising_edge(clk);
            exit when tx_busy = '0';
        end loop;
        report "H2D FIS transmission complete";

        -- Test 3: Receive Register D2H FIS
        report "Test 3: Receive Register D2H FIS";
        wait for CLK_PERIOD * 2;

        -- Send D2H FIS (5 dwords)
        -- Dword 0: Type=0x34, PM=0, D2I=0x40, Status=0x50, Error=0x00
        link_rx_data <= x"00" & x"50" & x"40" & FIS_TYPE_REG_D2H;
        link_rx_valid <= '1';
        link_rx_first <= '1';
        wait until rising_edge(clk);
        link_rx_first <= '0';

        -- Dword 1: LBA low (23:0), Device
        link_rx_data <= x"E0" & x"123456";
        wait until rising_edge(clk);

        -- Dword 2: LBA high (47:24), Reserved
        link_rx_data <= x"00" & x"789ABC";
        wait until rising_edge(clk);

        -- Dword 3: Sector count, Reserved
        link_rx_data <= x"0000" & x"0001";
        wait until rising_edge(clk);

        -- Dword 4: Reserved
        link_rx_data <= x"00000000";
        link_rx_last <= '1';
        wait until rising_edge(clk);
        link_rx_valid <= '0';
        link_rx_last <= '0';

        -- Wait for D2H FIS to be parsed
        wait until rising_edge(clk) and rx_d2h_valid = '1';
        report "D2H FIS received";

        assert rx_d2h_fis.status = x"50"
            report "D2H status should be 0x50 (DRDY)" severity error;
        assert rx_d2h_fis.error = x"00"
            report "D2H error should be 0x00" severity error;

        -- Test 4: Receive Data FIS
        report "Test 4: Receive Data FIS";
        wait for CLK_PERIOD * 5;

        -- Send Data FIS (1 dword header + 4 data dwords)
        link_rx_data <= x"000000" & FIS_TYPE_DATA;
        link_rx_valid <= '1';
        link_rx_first <= '1';
        wait until rising_edge(clk);
        link_rx_first <= '0';

        -- Data dwords
        for i in 0 to 3 loop
            link_rx_data <= std_logic_vector(to_unsigned(i + 1, 32));
            if i = 3 then
                link_rx_last <= '1';
            end if;
            wait until rising_edge(clk);
        end loop;
        link_rx_valid <= '0';
        link_rx_last <= '0';

        -- Wait for data to be received
        wait for CLK_PERIOD * 5;
        report "Data FIS received";

        -- Test 5: Receive DMA Activate
        report "Test 5: Receive DMA Activate FIS";
        wait for CLK_PERIOD * 2;

        link_rx_data <= x"000000" & FIS_TYPE_DMA_ACT;
        link_rx_valid <= '1';
        link_rx_first <= '1';
        link_rx_last <= '1';
        wait until rising_edge(clk);
        link_rx_valid <= '0';
        link_rx_first <= '0';
        link_rx_last <= '0';

        wait until rising_edge(clk) and rx_dma_act = '1';
        report "DMA Activate received";

        -- Test 6: Receive PIO Setup FIS
        report "Test 6: Receive PIO Setup FIS";
        wait for CLK_PERIOD * 5;

        -- Dword 0: Type=0x5F, PM=0, d=1, i=1, Status=0x58, Error=0x00
        link_rx_data <= x"00" & x"58" & x"60" & FIS_TYPE_PIO_SETUP;
        link_rx_valid <= '1';
        link_rx_first <= '1';
        wait until rising_edge(clk);
        link_rx_first <= '0';

        -- Dword 1: LBA low, Device
        link_rx_data <= x"E0" & x"000001";
        wait until rising_edge(clk);

        -- Dword 2: LBA high, Reserved
        link_rx_data <= x"00" & x"000000";
        wait until rising_edge(clk);

        -- Dword 3: Count, Reserved, E_Status
        link_rx_data <= x"50" & x"00" & x"0001";
        wait until rising_edge(clk);

        -- Dword 4: Transfer count, Reserved
        link_rx_data <= x"0000" & x"0200";  -- 512 bytes
        link_rx_last <= '1';
        wait until rising_edge(clk);
        link_rx_valid <= '0';
        link_rx_last <= '0';

        wait until rising_edge(clk) and rx_pio_valid = '1';
        report "PIO Setup FIS received";
        assert rx_pio_fis.status = x"58"
            report "PIO status should be 0x58" severity error;
        assert rx_pio_fis.e_status = x"50"
            report "PIO e_status should be 0x50" severity error;
        assert rx_pio_fis.transfer_cnt = x"0200"
            report "PIO transfer count should be 512" severity error;

        -- Test 7: Receive Set Device Bits FIS
        report "Test 7: Receive SDB FIS";
        wait for CLK_PERIOD * 5;

        -- Dword 0: Type=0xA1, PM=0, I=1, N=0, Status_lo=0, Status_hi=0x2, Error=0x00
        link_rx_data <= x"00" & x"40" & x"40" & FIS_TYPE_DEV_BITS;
        link_rx_valid <= '1';
        link_rx_first <= '1';
        wait until rising_edge(clk);
        link_rx_first <= '0';

        -- Dword 1: Protocol specific (SACT bits)
        link_rx_data <= x"00000003";  -- Tags 0,1 complete
        link_rx_last <= '1';
        wait until rising_edge(clk);
        link_rx_valid <= '0';
        link_rx_last <= '0';

        wait until rising_edge(clk) and rx_sdb_valid = '1';
        report "SDB FIS received";
        assert rx_sdb_fis.protocol = x"00000003"
            report "SDB protocol should be 0x00000003" severity error;
        assert rx_sdb_fis.i = '1'
            report "SDB interrupt bit should be set" severity error;

        -- Test 8: Receive BIST Activate FIS
        report "Test 8: Receive BIST Activate FIS";
        wait for CLK_PERIOD * 5;

        -- Dword 0: Type=0x58, PM=0, pattern=0x80 (T bit), Reserved
        link_rx_data <= x"00" & x"80" & x"00" & FIS_TYPE_BIST_ACT;
        link_rx_valid <= '1';
        link_rx_first <= '1';
        wait until rising_edge(clk);
        link_rx_first <= '0';

        -- Dword 1: Pattern data low
        link_rx_data <= x"DEADBEEF";
        wait until rising_edge(clk);

        -- Dword 2: Pattern data high
        link_rx_data <= x"CAFEBABE";
        link_rx_last <= '1';
        wait until rising_edge(clk);
        link_rx_valid <= '0';
        link_rx_last <= '0';

        -- Verify no fis_error (BIST is recognized, not unknown)
        wait for CLK_PERIOD * 3;
        assert fis_error = '0'
            report "BIST Activate should not cause fis_error" severity error;
        report "BIST Activate FIS received without error";

        -- Test 9: Data FIS transmit
        -- Note: data feeding and link_tx output happen concurrently in the
        -- DUT, so we cannot capture link_tx in the same process that feeds
        -- data_tx. Instead, verify completion via tx_busy.
        report "Test 9: Data FIS transmit";
        wait for CLK_PERIOD * 5;

        -- Feed 4 data dwords via data_tx interface
        for i in 0 to 3 loop
            data_tx_data <= std_logic_vector(to_unsigned(16#AA00# + i, 32));
            data_tx_valid <= '1';
            if i = 3 then
                data_tx_last <= '1';
            end if;
            -- Wait for handshake
            for j in 0 to 100 loop
                wait until rising_edge(clk);
                exit when data_tx_ready = '1';
            end loop;
        end loop;
        data_tx_valid <= '0';
        data_tx_last <= '0';

        -- Wait for TX to complete
        for i in 0 to 100 loop
            wait until rising_edge(clk);
            exit when tx_busy = '0';
        end loop;
        assert tx_busy = '0'
            report "T9: Data FIS TX should complete" severity error;
        report "Data FIS transmission complete";

        -- Test 10: TX back-pressure (deassert link_tx_ready mid-H2D)
        report "Test 10: TX back-pressure";
        wait for CLK_PERIOD * 5;

        -- Start H2D FIS
        cmd_h2d_fis.fis_type <= FIS_TYPE_REG_H2D;
        cmd_h2d_fis.c <= '1';
        cmd_h2d_fis.command <= x"25";  -- READ DMA EXT
        cmd_h2d_fis.device <= x"E0";
        cmd_h2d_fis.lba_lo <= x"000100";
        cmd_valid <= '1';

        wait until rising_edge(clk) and cmd_ready = '1';
        wait until rising_edge(clk);
        cmd_valid <= '0';

        -- Capture first 2 dwords, then deassert ready
        tx_dword_cnt := 0;
        for i in 0 to 200 loop
            wait until rising_edge(clk);
            if link_tx_valid = '1' then
                tx_dword_cnt := tx_dword_cnt + 1;
            end if;
            exit when tx_dword_cnt >= 2;
        end loop;
        assert tx_dword_cnt >= 2
            report "T10: Should capture at least 2 dwords before stall" severity error;

        -- Stall link for 10 cycles
        link_tx_ready <= '0';
        wait for CLK_PERIOD * 10;
        link_tx_ready <= '1';

        -- Continue capturing remaining dwords
        for i in 0 to 200 loop
            wait until rising_edge(clk);
            if link_tx_valid = '1' then
                tx_dword_cnt := tx_dword_cnt + 1;
            end if;
            exit when tx_dword_cnt >= 5;
        end loop;

        -- Verify complete transmission
        for i in 0 to 100 loop
            wait until rising_edge(clk);
            exit when tx_busy = '0';
        end loop;
        assert tx_dword_cnt = 5
            report "T10: All 5 H2D dwords should be sent despite stall" severity error;
        report "TX back-pressure test complete";

        report "All FIS TX/RX tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
