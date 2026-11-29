-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_sata_cmd_exec.vhd
-- Standard: VHDL-2008
-- First dedicated testbench for sata_cmd_exec
-- Tests: READ DMA EXT, WRITE DMA EXT, IDENTIFY (PIO), error D2H, link loss

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity tb_sata_cmd_exec is
end entity tb_sata_cmd_exec;

architecture sim of tb_sata_cmd_exec is

    constant CLK_PERIOD : time := 10 ns;

    signal clk          : std_logic := '0';
    signal rst          : std_logic := '1';
    signal link_ready   : std_logic := '1';

    -- Command interface
    signal cmd_start    : std_logic := '0';
    signal cmd_type     : std_logic_vector(7 downto 0) := (others => '0');
    signal cmd_lba      : std_logic_vector(47 downto 0) := (others => '0');
    signal cmd_count    : std_logic_vector(15 downto 0) := (others => '0');
    signal cmd_features : std_logic_vector(15 downto 0) := (others => '0');
    signal cmd_device   : std_logic_vector(7 downto 0) := (others => '0');
    signal cmd_control  : std_logic_vector(7 downto 0) := (others => '0');
    signal cmd_is_write : std_logic := '0';
    signal cmd_busy     : std_logic;
    signal cmd_done     : std_logic;
    signal cmd_error    : std_logic;

    -- FIS TX/RX
    signal fis_tx_cmd_valid : std_logic;
    signal fis_tx_cmd_ready : std_logic := '0';
    signal fis_tx_h2d       : fis_reg_h2d_t;
    signal fis_rx_d2h_valid : std_logic := '0';
    signal fis_rx_d2h       : fis_reg_d2h_t := FIS_REG_D2H_INIT;
    signal fis_rx_pio_valid : std_logic := '0';
    signal fis_rx_pio       : fis_pio_setup_t := FIS_PIO_SETUP_INIT;
    signal fis_rx_dma_act   : std_logic := '0';

    -- Data interface
    signal data_tx_valid    : std_logic;
    signal data_tx_data     : std_logic_vector(31 downto 0);
    signal data_tx_last     : std_logic;
    signal data_tx_ready    : std_logic := '1';
    signal data_rx_valid    : std_logic := '0';
    signal data_rx_data     : std_logic_vector(31 downto 0) := (others => '0');
    signal data_rx_first    : std_logic := '0';
    signal data_rx_last     : std_logic := '0';
    signal data_rx_ready    : std_logic;

    -- DMA interface
    signal dma_read_req     : std_logic;
    signal dma_read_data    : std_logic_vector(31 downto 0) := x"DEADBEEF";
    signal dma_read_valid   : std_logic := '0';
    signal dma_read_last    : std_logic := '0';
    signal dma_read_ready   : std_logic;
    signal dma_write_req    : std_logic;
    signal dma_write_data   : std_logic_vector(31 downto 0);
    signal dma_write_valid  : std_logic;
    signal dma_write_last   : std_logic;
    signal dma_write_ready  : std_logic := '1';

    -- Status
    signal status_reg       : std_logic_vector(7 downto 0);
    signal error_reg        : std_logic_vector(7 downto 0);

    signal test_done : boolean := false;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.sata_cmd_exec
        port map (
            clk              => clk,
            rst              => rst,
            link_ready       => link_ready,
            cmd_start        => cmd_start,
            cmd_type         => cmd_type,
            cmd_lba          => cmd_lba,
            cmd_count        => cmd_count,
            cmd_features     => cmd_features,
            cmd_device       => cmd_device,
            cmd_control      => cmd_control,
            cmd_is_write     => cmd_is_write,
            cmd_busy         => cmd_busy,
            cmd_done         => cmd_done,
            cmd_error        => cmd_error,
            fis_tx_cmd_valid => fis_tx_cmd_valid,
            fis_tx_cmd_ready => fis_tx_cmd_ready,
            fis_tx_h2d       => fis_tx_h2d,
            fis_rx_d2h_valid => fis_rx_d2h_valid,
            fis_rx_d2h       => fis_rx_d2h,
            fis_rx_pio_valid => fis_rx_pio_valid,
            fis_rx_pio       => fis_rx_pio,
            fis_rx_dma_act   => fis_rx_dma_act,
            data_tx_valid    => data_tx_valid,
            data_tx_data     => data_tx_data,
            data_tx_last     => data_tx_last,
            data_tx_ready    => data_tx_ready,
            data_rx_valid    => data_rx_valid,
            data_rx_data     => data_rx_data,
            data_rx_first    => data_rx_first,
            data_rx_last     => data_rx_last,
            data_rx_ready    => data_rx_ready,
            dma_read_req     => dma_read_req,
            dma_read_data    => dma_read_data,
            dma_read_valid   => dma_read_valid,
            dma_read_last    => dma_read_last,
            dma_read_ready   => dma_read_ready,
            dma_write_req    => dma_write_req,
            dma_write_data   => dma_write_data,
            dma_write_valid  => dma_write_valid,
            dma_write_last   => dma_write_last,
            dma_write_ready  => dma_write_ready,
            status_reg       => status_reg,
            error_reg        => error_reg
        );

    main : process
        variable rx_count : natural;
    begin
        report "TB sata_cmd_exec starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: READ DMA EXT (0x25)
        -- H2D FIS -> DMA Activate -> data_rx -> D2H success
        -----------------------------------------------------------------------
        report "Test 1: READ DMA EXT";
        cmd_type     <= ATA_CMD_READ_DMA_EXT;
        cmd_lba      <= x"000000000100";
        cmd_count    <= x"0001";
        cmd_is_write <= '0';
        cmd_start    <= '1';
        wait until rising_edge(clk);
        cmd_start    <= '0';

        -- Wait for H2D FIS TX valid
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when fis_tx_cmd_valid = '1';
        end loop;
        assert fis_tx_cmd_valid = '1'
            report "T1: H2D FIS not asserted" severity error;
        assert fis_tx_h2d.command = ATA_CMD_READ_DMA_EXT
            report "T1: Wrong command in H2D" severity error;
        assert cmd_busy = '1'
            report "T1: cmd_busy should be 1" severity error;

        -- Accept H2D FIS
        fis_tx_cmd_ready <= '1';
        wait until rising_edge(clk);
        fis_tx_cmd_ready <= '0';

        -- Send DMA Activate
        wait for CLK_PERIOD * 2;
        fis_rx_dma_act <= '1';
        wait until rising_edge(clk);
        fis_rx_dma_act <= '0';

        -- Feed 128 dwords (1 sector) via data_rx
        wait for CLK_PERIOD * 2;
        rx_count := 0;
        for i in 0 to 127 loop
            data_rx_data  <= std_logic_vector(to_unsigned(i, 32));
            data_rx_valid <= '1';
            data_rx_first <= '1' when i = 0 else '0';
            data_rx_last  <= '1' when i = 127 else '0';
            wait until rising_edge(clk);
            -- Wait for data_rx_ready if needed
            while data_rx_ready = '0' loop
                wait until rising_edge(clk);
            end loop;
            rx_count := rx_count + 1;
        end loop;
        data_rx_valid <= '0';
        data_rx_first <= '0';
        data_rx_last  <= '0';

        -- Send D2H success
        wait for CLK_PERIOD * 2;
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h.error  <= x"00";
        fis_rx_d2h_valid  <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid  <= '0';

        -- Wait for cmd_done
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when cmd_done = '1';
        end loop;
        assert cmd_done = '1'
            report "T1: cmd_done not asserted" severity error;
        assert cmd_error = '0'
            report "T1: cmd_error should be 0" severity error;
        assert dma_write_req = '0'
            report "T1: dma_write_req should be cleared" severity error;

        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 2: WRITE DMA EXT (0x35)
        -- H2D FIS -> DMA Activate -> data_tx from dma_read -> D2H
        -----------------------------------------------------------------------
        report "Test 2: WRITE DMA EXT";
        cmd_type     <= ATA_CMD_WRITE_DMA_EXT;
        cmd_lba      <= x"000000000200";
        cmd_count    <= x"0001";
        cmd_is_write <= '1';
        cmd_start    <= '1';
        wait until rising_edge(clk);
        cmd_start    <= '0';

        -- Wait for H2D FIS TX
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when fis_tx_cmd_valid = '1';
        end loop;
        assert fis_tx_cmd_valid = '1'
            report "T2: H2D FIS not asserted" severity error;

        -- Accept H2D
        fis_tx_cmd_ready <= '1';
        wait until rising_edge(clk);
        fis_tx_cmd_ready <= '0';

        -- Send DMA Activate
        wait for CLK_PERIOD * 2;
        fis_rx_dma_act <= '1';
        wait until rising_edge(clk);
        fis_rx_dma_act <= '0';

        -- Feed data from DMA read interface (128 dwords)
        wait for CLK_PERIOD * 2;
        for i in 0 to 127 loop
            dma_read_data  <= std_logic_vector(to_unsigned(i + 16#A000#, 32));
            dma_read_valid <= '1';
            dma_read_last  <= '1' when i = 127 else '0';
            wait until rising_edge(clk);
            while dma_read_ready = '0' loop
                wait until rising_edge(clk);
            end loop;
        end loop;
        dma_read_valid <= '0';
        dma_read_last  <= '0';

        -- Send D2H success
        wait for CLK_PERIOD * 2;
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h.error  <= x"00";
        fis_rx_d2h_valid  <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid  <= '0';

        -- Wait for done
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when cmd_done = '1';
        end loop;
        assert cmd_done = '1'
            report "T2: cmd_done not asserted" severity error;
        assert cmd_error = '0'
            report "T2: cmd_error should be 0" severity error;

        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 3: IDENTIFY DEVICE (0xEC) - PIO
        -- H2D FIS -> PIO Setup -> data_rx -> D2H
        -----------------------------------------------------------------------
        report "Test 3: IDENTIFY DEVICE (PIO)";
        cmd_type     <= ATA_CMD_IDENTIFY_DEVICE;
        cmd_lba      <= (others => '0');
        cmd_count    <= x"0001";
        cmd_is_write <= '0';
        cmd_start    <= '1';
        wait until rising_edge(clk);
        cmd_start    <= '0';

        -- Wait for H2D FIS TX
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when fis_tx_cmd_valid = '1';
        end loop;
        assert fis_tx_cmd_valid = '1'
            report "T3: H2D FIS not asserted" severity error;

        -- Accept H2D
        fis_tx_cmd_ready <= '1';
        wait until rising_edge(clk);
        fis_tx_cmd_ready <= '0';

        -- Send PIO Setup (d=1 means device-to-host)
        wait for CLK_PERIOD * 2;
        fis_rx_pio.status  <= x"58";  -- DRQ+DRDY
        fis_rx_pio.error   <= x"00";
        fis_rx_pio.d       <= '1';    -- Device to host
        fis_rx_pio.transfer_cnt <= x"0200";  -- 512 bytes
        fis_rx_pio_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_pio_valid <= '0';

        -- Feed 128 dwords (512 bytes) via data_rx
        wait for CLK_PERIOD * 2;
        for i in 0 to 127 loop
            data_rx_data  <= std_logic_vector(to_unsigned(i + 16#5000#, 32));
            data_rx_valid <= '1';
            data_rx_first <= '1' when i = 0 else '0';
            data_rx_last  <= '1' when i = 127 else '0';
            wait until rising_edge(clk);
            while data_rx_ready = '0' loop
                wait until rising_edge(clk);
            end loop;
        end loop;
        data_rx_valid <= '0';
        data_rx_first <= '0';
        data_rx_last  <= '0';

        -- Send D2H completion
        wait for CLK_PERIOD * 2;
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h.error  <= x"00";
        fis_rx_d2h_valid  <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid  <= '0';

        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when cmd_done = '1';
        end loop;
        assert cmd_done = '1'
            report "T3: cmd_done not asserted" severity error;
        assert cmd_error = '0'
            report "T3: cmd_error should be 0" severity error;

        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 4: Error D2H (status[0]=1)
        -- Immediate D2H with error after H2D
        -----------------------------------------------------------------------
        report "Test 4: Error D2H response";
        cmd_type     <= ATA_CMD_READ_DMA_EXT;
        cmd_lba      <= (others => '0');
        cmd_count    <= x"0001";
        cmd_is_write <= '0';
        cmd_start    <= '1';
        wait until rising_edge(clk);
        cmd_start    <= '0';

        -- Wait for H2D FIS TX
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when fis_tx_cmd_valid = '1';
        end loop;

        -- Accept H2D
        fis_tx_cmd_ready <= '1';
        wait until rising_edge(clk);
        fis_tx_cmd_ready <= '0';

        -- Send D2H error immediately (no DMA Activate)
        wait for CLK_PERIOD * 2;
        fis_rx_d2h.status <= x"51";  -- ERR bit set
        fis_rx_d2h.error  <= x"04";  -- ABRT
        fis_rx_d2h_valid  <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid  <= '0';

        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when cmd_done = '1';
        end loop;
        assert cmd_done = '1'
            report "T4: cmd_done not asserted" severity error;
        assert cmd_error = '1'
            report "T4: cmd_error should be 1" severity error;
        assert error_reg = x"04"
            report "T4: error_reg should capture ABRT" severity error;

        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 5: Link loss mid-command
        -- Drop link_ready during data phase
        -----------------------------------------------------------------------
        report "Test 5: Link loss mid-command";
        cmd_type     <= ATA_CMD_READ_DMA_EXT;
        cmd_count    <= x"0001";
        cmd_is_write <= '0';
        cmd_start    <= '1';
        wait until rising_edge(clk);
        cmd_start    <= '0';

        -- Wait for H2D FIS TX
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            exit when fis_tx_cmd_valid = '1';
        end loop;

        -- Accept H2D
        fis_tx_cmd_ready <= '1';
        wait until rising_edge(clk);
        fis_tx_cmd_ready <= '0';

        -- Send DMA Activate
        wait for CLK_PERIOD * 2;
        fis_rx_dma_act <= '1';
        wait until rising_edge(clk);
        fis_rx_dma_act <= '0';

        -- Feed a few dwords then drop link
        wait for CLK_PERIOD * 2;
        for i in 0 to 3 loop
            data_rx_data  <= std_logic_vector(to_unsigned(i, 32));
            data_rx_valid <= '1';
            data_rx_first <= '1' when i = 0 else '0';
            data_rx_last  <= '0';
            wait until rising_edge(clk);
        end loop;
        data_rx_valid <= '0';

        -- Drop link
        link_ready <= '0';
        wait for CLK_PERIOD * 3;

        -- FSM should return to IDLE
        assert cmd_busy = '0'
            report "T5: cmd_busy should clear on link loss" severity error;
        assert fis_tx_cmd_valid = '0'
            report "T5: fis_tx_cmd_valid should clear" severity error;

        -- Restore link
        link_ready <= '1';
        wait for CLK_PERIOD * 4;

        report "All sata_cmd_exec tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
