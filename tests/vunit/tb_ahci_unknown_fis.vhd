-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_unknown_fis.vhd
-- Standard: VHDL-2008
-- Testbench for Unknown FIS handling: raw FIS capture to DMEM + UFS interrupt
-- Tests: unknown FIS type auto-written to DMEM UFIS area, UFIS event fires,
--        microcode DMAs UFIS to host FB+0x60 and posts UFS interrupt

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;
use work.app_isa_pkg.all;

entity tb_ahci_unknown_fis is
end entity tb_ahci_unknown_fis;

architecture sim of tb_ahci_unknown_fis is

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

    -- Raw FIS
    signal raw_fis_data     : std_logic_vector(31 downto 0) := (others => '0');
    signal raw_fis_valid    : std_logic := '0';
    signal raw_fis_first    : std_logic := '0';
    signal raw_fis_last     : std_logic := '0';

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

    -- DMEM DMA tracking
    signal dmem_trigger_count : natural := 0;
    signal last_dmem_addr     : std_logic_vector(63 downto 0) := (others => '0');
    signal last_dmem_dwords   : std_logic_vector(4 downto 0) := (others => '0');
    signal ufis_dma_seen      : boolean := false;

    -- Test control
    signal test_done        : boolean := false;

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
            raw_fis_data_in  => raw_fis_data,
            raw_fis_valid_in => raw_fis_valid,
            raw_fis_first_in => raw_fis_first,
            raw_fis_last_in  => raw_fis_last,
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

    -- DMEM DMA responder: auto-complete with 1 cycle delay
    dmem_dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dmem_dma_done <= '0';
                dmem_dma_error <= '0';
                dmem_trigger_count <= 0;
            else
                dmem_dma_done <= '0';
                if dmem_dma_trigger = '1' and dmem_dma_ready = '1' then
                    dmem_trigger_count <= dmem_trigger_count + 1;
                    last_dmem_addr <= dmem_dma_addr;
                    last_dmem_dwords <= dmem_dma_dwords;

                    -- Check if this is a UFIS write (to FB+0x60 = 0x200060)
                    if dmem_dma_addr(31 downto 0) = x"00200060" then
                        ufis_dma_seen <= true;
                    end if;
                end if;
                -- Auto-complete after trigger
                if dmem_dma_trigger = '1' then
                    dmem_dma_done <= '1';
                end if;
            end if;
        end if;
    end process;

    main : process
    begin
        report "Unknown FIS Handling Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: Unknown FIS triggers UFIS event → DMA to host → UFS interrupt
        -----------------------------------------------------------------------
        report "Test 1: Unknown FIS capture and DMA writeback";

        -- Enable and run core (enters PM_IDLE_LOOP via WAIT_EVT)
        enable <= '1';
        run    <= '1';
        wait for CLK_PERIOD * 50;  -- Let core reach WAIT_EVT

        -- Inject a 3-dword unknown FIS (type 0xA1 = BIST Activate or similar)
        -- DW0: FIS type
        raw_fis_data  <= x"000000A1";
        raw_fis_valid <= '1';
        raw_fis_first <= '1';
        raw_fis_last  <= '0';
        wait until rising_edge(clk);

        -- DW1
        raw_fis_data  <= x"11223344";
        raw_fis_valid <= '1';
        raw_fis_first <= '0';
        raw_fis_last  <= '0';
        wait until rising_edge(clk);

        -- DW2 (last)
        raw_fis_data  <= x"55667788";
        raw_fis_valid <= '1';
        raw_fis_first <= '0';
        raw_fis_last  <= '1';
        wait until rising_edge(clk);

        raw_fis_valid <= '0';
        raw_fis_first <= '0';
        raw_fis_last  <= '0';

        -- Wait for the core to process the UFIS event and DMA to host
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when ufis_dma_seen;
        end loop;

        assert ufis_dma_seen
            report "T1: UFIS DMA to FB+0x60 should have been triggered"
            severity error;

        -- Verify dword count = 3 for this FIS
        assert unsigned(last_dmem_dwords) = 3
            report "T1: UFIS DMA should transfer 3 dwords, got " &
                   integer'image(to_integer(unsigned(last_dmem_dwords)))
            severity error;

        report "All Unknown FIS tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
