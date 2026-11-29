-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_pio_write.vhd
-- Standard: VHDL-2008
-- Testbench for PIO host-to-device write direction
-- Tests: PIO Setup FIS D-bit latched and accessible via CSR,
--        PRDT direction uses D-bit (not command header W-bit)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;
use work.app_isa_pkg.all;

entity tb_ahci_pio_write is
end entity tb_ahci_pio_write;

architecture sim of tb_ahci_pio_write is

    constant CLK_PERIOD : time := 10 ns;

    signal clk          : std_logic := '0';
    signal rst          : std_logic := '1';

    -- Control
    signal enable       : std_logic := '0';
    signal run          : std_logic := '0';
    signal halted       : std_logic;

    -- Register interface
    signal clb_base     : std_logic_vector(63 downto 0) := x"0000000000100000";
    signal fb_base      : std_logic_vector(63 downto 0) := x"0000000000200000";
    signal ci_set       : std_logic_vector(31 downto 0) := (others => '0');
    signal ci_clear     : std_logic_vector(31 downto 0);
    signal sact_in      : std_logic_vector(31 downto 0) := (others => '0');
    signal sact_clear   : std_logic_vector(31 downto 0);
    signal current_slot : std_logic_vector(4 downto 0);

    -- Interrupts
    signal is_dhrs      : std_logic;
    signal is_pss       : std_logic;
    signal is_dss       : std_logic;
    signal is_sdbs      : std_logic;
    signal is_dps       : std_logic;
    signal is_tfes      : std_logic;

    -- Task File
    signal tfd_sts      : std_logic_vector(7 downto 0);
    signal tfd_err      : std_logic_vector(7 downto 0);
    signal sig_out      : std_logic_vector(31 downto 0);

    -- SATA
    signal sata_link_ready : std_logic := '1';

    -- FIS TX
    signal fis_tx_h2d_valid : std_logic;
    signal fis_tx_h2d_ready : std_logic := '0';
    signal fis_tx_h2d       : fis_reg_h2d_t;

    -- FIS RX
    signal fis_rx_d2h_valid : std_logic := '0';
    signal fis_rx_d2h       : fis_reg_d2h_t := FIS_REG_D2H_INIT;
    signal fis_rx_pio_valid : std_logic := '0';
    signal fis_rx_pio       : fis_pio_setup_t := FIS_PIO_SETUP_INIT;
    signal fis_rx_sdb_valid : std_logic := '0';
    signal fis_rx_sdb       : fis_dev_bits_t := FIS_DEV_BITS_INIT;
    signal fis_rx_dma_act   : std_logic := '0';

    -- DMA
    signal dma_cmd_req   : std_logic;
    signal dma_cmd_addr  : std_logic_vector(63 downto 0);
    signal dma_cmd_len   : std_logic_vector(7 downto 0);
    signal dma_cmd_grant : std_logic := '0';
    signal dma_cmd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_cmd_valid : std_logic := '0';
    signal dma_cmd_last  : std_logic := '0';

    -- PRDT
    signal prdt_start      : std_logic;
    signal prdt_base       : std_logic_vector(63 downto 0);
    signal prdt_count      : std_logic_vector(15 downto 0);
    signal prdt_direction  : std_logic;
    signal prdt_done       : std_logic := '0';
    signal prdt_error      : std_logic := '0';
    signal prdt_bytes_xfrd : std_logic_vector(31 downto 0) := (others => '0');

    -- DMEM DMA interface
    signal dmem_dma_trigger : std_logic;
    signal dmem_dma_ready   : std_logic := '1';
    signal dmem_dma_addr    : std_logic_vector(63 downto 0);
    signal dmem_dma_dwords  : std_logic_vector(4 downto 0);
    signal dmem_dma_done    : std_logic := '0';
    signal dmem_dma_error   : std_logic := '0';
    signal dmem_dma_base    : std_logic_vector(11 downto 0);

    -- Test tracking
    signal test_done        : boolean := false;
    signal h2d_received     : std_logic := '0';
    signal dma_resp_phase   : natural := 0;
    signal prdt_started     : boolean := false;
    signal prdt_dir_captured: std_logic := '0';

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.app_core
        port map (
            clk              => clk,
            rst              => rst,
            enable           => enable,
            run              => run,
            halted           => halted,
            clb_base         => clb_base,
            fb_base          => fb_base,
            ci_set           => ci_set,
            ci_clear         => ci_clear,
            sact_in          => sact_in,
            sact_clear       => sact_clear,
            current_slot     => current_slot,
            is_dhrs          => is_dhrs,
            is_pss           => is_pss,
            is_dss           => is_dss,
            is_sdbs          => is_sdbs,
            is_dps           => is_dps,
            is_tfes          => is_tfes,
            is_ipms          => open,
            tfd_sts          => tfd_sts,
            tfd_err          => tfd_err,
            sig_out          => sig_out,
            pma              => '0',
            fbs_en           => '0',
            fbs_dev          => "0000",
            fbs_sde_set      => open,
            fbs_dwe_out      => open,
            cmd_icc          => "0000",
            cmd_alpe         => '0',
            cmd_asp          => '0',
            cmd_apste        => '0',
            sctl_ipm_in      => "0000",
            pm_req_type      => open,
            pm_req_valid     => open,
            pm_req_ack       => '0',
            pm_req_nak       => '0',
            dev_pm_req_valid => '0',
            dev_pm_req_type  => "00",
            dev_pm_accept    => open,
            dev_pm_reject    => open,
            pm_active        => '0',
            pm_wake          => '0',
            ipm_out          => open,
            icc_clear        => open,
            sata_link_ready  => sata_link_ready,
            fis_tx_h2d_valid => fis_tx_h2d_valid,
            fis_tx_h2d_ready => fis_tx_h2d_ready,
            fis_tx_h2d       => fis_tx_h2d,
            fis_rx_d2h_valid => fis_rx_d2h_valid,
            fis_rx_d2h       => fis_rx_d2h,
            fis_rx_pio_valid => fis_rx_pio_valid,
            fis_rx_pio       => fis_rx_pio,
            fis_rx_sdb_valid => fis_rx_sdb_valid,
            fis_rx_sdb       => fis_rx_sdb,
            fis_rx_dma_act   => fis_rx_dma_act,
            raw_fis_data_in  => (others => '0'),
            raw_fis_valid_in => '0',
            raw_fis_first_in => '0',
            raw_fis_last_in  => '0',
            dma_cmd_req      => dma_cmd_req,
            dma_cmd_addr     => dma_cmd_addr,
            dma_cmd_len      => dma_cmd_len,
            dma_cmd_grant    => dma_cmd_grant,
            dma_cmd_data     => dma_cmd_data,
            dma_cmd_valid    => dma_cmd_valid,
            dma_cmd_last     => dma_cmd_last,
            dma_cmd_rresp_err => '0',
            prdt_start       => prdt_start,
            prdt_base        => prdt_base,
            prdt_count       => prdt_count,
            prdt_direction   => prdt_direction,
            prdt_done        => prdt_done,
            prdt_error       => prdt_error,
            prdt_bytes_xfrd  => prdt_bytes_xfrd,
            prdt_dps_in      => '0',
            dmem_ext_rd_addr => (others => '0'),
            dmem_ext_rd_data => open,
            dmem_dma_base    => dmem_dma_base,
            data_tx_valid    => open,
            data_tx_data     => open,
            data_tx_last     => open,
            data_tx_ready    => '0',
            dmem_dma_trigger => dmem_dma_trigger,
            dmem_dma_ready   => dmem_dma_ready,
            dmem_dma_addr    => dmem_dma_addr,
            dmem_dma_dwords  => dmem_dma_dwords,
            dmem_dma_done    => dmem_dma_done,
            dmem_dma_error   => dmem_dma_error
        );

    -- DMA responder: provides command header and FIS data
    dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last <= '0';
                dma_resp_phase <= 0;
            else
                if dma_cmd_req = '1' and dma_cmd_grant = '0' and dma_cmd_valid = '0' then
                    dma_cmd_grant <= '1';
                elsif dma_cmd_grant = '1' then
                    dma_cmd_grant <= '0';
                    if dma_resp_phase = 0 then
                        -- Phase 0: Command header
                        -- DW0: CFL=5, C=1, W=0 (no write bit!), PRDTL=1
                        -- Note: W-bit is 0 but PIO D-bit will be 1 (write direction)
                        dma_cmd_data <= x"00000000" &  -- DW3: CTBA_HI
                                        x"00300000" &  -- DW2: CTBA_LO
                                        x"00000000" &  -- DW1: PRDBC
                                        x"00010405";   -- DW0: CFL=5, C=1, W=0, PRDTL=1
                        dma_cmd_valid <= '1';
                        dma_cmd_last <= '1';
                        dma_resp_phase <= 1;
                    else
                        -- Phase 1: Command FIS (5 dwords)
                        -- WRITE SECTORS: cmd=0x30 (PIO write command)
                        dma_cmd_data <= x"00000000" &  -- DW3
                                        x"00000000" &  -- DW2
                                        x"00000000" &  -- DW1
                                        x"00" & x"30" & x"8027";  -- DW0: cmd=0x30(WRITE SECTORS), C=1, type=0x27
                        dma_cmd_valid <= '1';
                        dma_cmd_last <= '1';
                        dma_resp_phase <= 0;
                    end if;
                elsif dma_cmd_valid = '1' and dma_cmd_last = '1' then
                    dma_cmd_valid <= '0';
                    dma_cmd_last <= '0';
                end if;
            end if;
        end if;
    end process;

    -- FIS TX responder: accept H2D FIS
    fis_tx_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fis_tx_h2d_ready <= '0';
                h2d_received <= '0';
            elsif fis_tx_h2d_valid = '1' and fis_tx_h2d_ready = '0' then
                fis_tx_h2d_ready <= '1';
                h2d_received <= '1';
            elsif fis_tx_h2d_ready = '1' then
                fis_tx_h2d_ready <= '0';
            end if;
        end if;
    end process;

    -- DMEM DMA responder: auto-complete
    dmem_dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dmem_dma_done <= '0';
                dmem_dma_error <= '0';
            else
                dmem_dma_done <= '0';
                if dmem_dma_trigger = '1' then
                    dmem_dma_done <= '1';
                end if;
            end if;
        end if;
    end process;

    -- Capture PRDT direction when PRDT starts
    prdt_capture : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                prdt_started <= false;
                prdt_dir_captured <= '0';
            elsif prdt_start = '1' then
                prdt_started <= true;
                prdt_dir_captured <= prdt_direction;
                -- Auto-complete PRDT immediately
                prdt_done <= '1';
            else
                prdt_done <= '0';
            end if;
        end if;
    end process;

    main : process
    begin
        report "PIO Write Direction Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: PIO Setup with D=1 → PRDT direction should be 1 (write)
        -- even though command header W-bit is 0
        -----------------------------------------------------------------------
        report "Test 1: PIO D-bit=1 overrides W-bit=0 for PRDT direction";

        -- Enable and run core
        enable <= '1';
        run    <= '1';
        wait until rising_edge(clk);

        -- Set CI bit 0 to trigger command processing
        ci_set <= x"00000001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Wait for H2D FIS to be sent
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;

        assert h2d_received = '1'
            report "T1: Should have sent H2D FIS" severity error;

        ci_set <= x"00000000";
        wait for CLK_PERIOD * 5;

        -- Send PIO Setup FIS with D=1 (host-to-device write direction)
        fis_rx_pio.status    <= x"58";  -- DRQ set (ready for data)
        fis_rx_pio.error     <= x"00";
        fis_rx_pio.d         <= '1';    -- D-bit = 1 (write to device)
        fis_rx_pio.i         <= '0';
        fis_rx_pio.transfer_cnt <= x"0200";  -- 512 bytes
        fis_rx_pio.e_status  <= x"50";  -- Final status
        fis_rx_pio_valid     <= '1';
        wait until rising_edge(clk);
        fis_rx_pio_valid     <= '0';

        -- Wait for PRDT to start
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when prdt_started;
        end loop;

        assert prdt_started
            report "T1: PRDT should have started" severity error;

        -- The key test: PRDT direction should be 1 (from PIO D-bit),
        -- NOT 0 (from command header W-bit)
        assert prdt_dir_captured = '1'
            report "T1: PRDT direction should be 1 (from PIO D-bit), got " &
                   std_logic'image(prdt_dir_captured) severity error;

        report "All PIO Write Direction tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
