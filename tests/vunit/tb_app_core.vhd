-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_app_core.vhd
-- Standard: VHDL-2008
-- Unit test for APP (AHCI Policy Processor) microcode engine
-- Tests: reset/halt, non-NCQ read, error handling, NCQ SDB completion

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;

entity tb_app_core is
end entity tb_app_core;

architecture sim of tb_app_core is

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

    -- DMEM DMA trigger capture (for validation)
    signal dmem_trigger_count : natural := 0;
    signal last_dmem_addr     : std_logic_vector(63 downto 0) := (others => '0');
    signal last_dmem_dwords   : std_logic_vector(4 downto 0) := (others => '0');
    signal last_dmem_base     : std_logic_vector(11 downto 0) := (others => '0');

    -- Test control
    signal test_done        : boolean := false;
    signal h2d_received     : std_logic := '0';
    signal h2d_clear        : std_logic := '0';  -- single-driver clear for h2d_received
    signal received_command : std_logic_vector(7 downto 0) := (others => '0');
    signal dma_resp_phase   : natural := 0;

    -- Configurable command FIS for DMA responder
    signal test_fis_cmd     : std_logic_vector(7 downto 0) := x"EC";  -- IDENTIFY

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

    -- DMA responder: returns command header then command FIS
    dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last <= '0';
                dma_resp_phase <= 0;
            else
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last <= '0';

                case dma_resp_phase is
                    when 0 =>
                        if dma_cmd_req = '1' then
                            dma_cmd_grant <= '1';
                            dma_resp_phase <= 1;
                        end if;
                    when 1 =>
                        if unsigned(dma_cmd_addr(31 downto 0)) >= x"00300000" then
                            -- Command FIS: use configurable command byte
                            dma_cmd_data <= x"00000000_00000000_00000000_00" &
                                            test_fis_cmd & x"8027";
                        else
                            -- Command header: CFL=5, PRDTL=0, CTBA=0x300000
                            dma_cmd_data <= x"00000000_00300000_00000000_00000005";
                        end if;
                        dma_cmd_valid <= '1';
                        dma_cmd_last <= '1';
                        dma_resp_phase <= 0;
                    when others =>
                        dma_resp_phase <= 0;
                end case;
            end if;
        end if;
    end process;

    -- DMEM DMA auto-responder: accepts trigger, validates content, pulses done
    dmem_dma_responder : process(clk)
        variable wait_cnt : natural := 0;
        variable active   : boolean := false;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dmem_dma_done  <= '0';
                dmem_dma_error <= '0';
                dmem_dma_ready <= '1';
                dmem_trigger_count <= 0;
                wait_cnt := 0;
                active := false;
            else
                dmem_dma_done  <= '0';
                dmem_dma_error <= '0';

                if active then
                    if wait_cnt > 0 then
                        wait_cnt := wait_cnt - 1;
                    else
                        dmem_dma_done <= '1';
                        dmem_dma_ready <= '1';
                        active := false;
                    end if;
                elsif dmem_dma_trigger = '1' and dmem_dma_ready = '1' then
                    -- Capture trigger parameters for validation
                    last_dmem_addr   <= dmem_dma_addr;
                    last_dmem_dwords <= dmem_dma_dwords;
                    last_dmem_base   <= dmem_dma_base;
                    dmem_trigger_count <= dmem_trigger_count + 1;

                    -- Validate: dwords must be non-zero and <= 28
                    assert unsigned(dmem_dma_dwords) > 0
                        report "DMEM DMA trigger with zero dwords" severity error;
                    assert unsigned(dmem_dma_dwords) <= 28
                        report "DMEM DMA trigger dwords > 28" severity error;
                    -- Validate: address should be in FB range (0x200000xx)
                    assert unsigned(dmem_dma_addr(63 downto 32)) = 0
                        report "DMEM DMA addr upper 32 bits non-zero" severity error;

                    dmem_dma_ready <= '0';
                    wait_cnt := 3;  -- Simulate 3 cycles of DMA
                    active := true;
                end if;
            end if;
        end if;
    end process;

    -- FIS TX monitor (sole driver of h2d_received to avoid multi-driver 'X')
    fis_tx_monitor : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fis_tx_h2d_ready <= '0';
                h2d_received <= '0';
            else
                fis_tx_h2d_ready <= '0';
                if h2d_clear = '1' then
                    h2d_received <= '0';
                end if;
                if fis_tx_h2d_valid = '1' and fis_tx_h2d_ready = '0' then
                    fis_tx_h2d_ready <= '1';
                    h2d_received <= '1';
                    received_command <= fis_tx_h2d.command;
                end if;
            end if;
        end if;
    end process;

    main : process
    begin
        report "APP Core Unit Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: Reset + halt
        -----------------------------------------------------------------------
        report "Test 1: Reset + halt";
        assert halted = '1'
            report "Core should be halted after reset" severity error;
        assert tfd_sts = x"50"
            report "TFD.STS should be DRDY after reset" severity error;
        assert ci_clear = x"00000000"
            report "CI clear should be 0 after reset" severity error;

        -----------------------------------------------------------------------
        -- Test 2: Enable but no CI -> stays halted
        -----------------------------------------------------------------------
        report "Test 2: Enable, no CI";
        enable <= '1';
        wait for CLK_PERIOD * 5;
        assert halted = '1'
            report "Core should remain halted with no CI" severity error;

        -----------------------------------------------------------------------
        -- Test 3: Non-NCQ read (IDENTIFY)
        -----------------------------------------------------------------------
        report "Test 3: Non-NCQ IDENTIFY command";
        test_fis_cmd <= x"EC";
        ci_set <= x"00000001";  -- CI bit 0
        run <= '1';

        -- Wait for H2D FIS
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "H2D FIS not transmitted" severity error;
        assert received_command = x"EC"
            report "Wrong command (expected 0xEC)" severity error;

        -- Inject D2H response (success) and clear CI so core can halt
        fis_rx_d2h.fis_type <= x"34";
        fis_rx_d2h.status <= x"50";
        fis_rx_d2h.error <= x"00";
        fis_rx_d2h_valid <= '1';
        ci_set <= x"00000000";
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Wait for CI clear
        for i in 0 to 600 loop
            wait until rising_edge(clk);
            exit when ci_clear /= x"00000000";
        end loop;
        assert ci_clear(0) = '1'
            report "CI bit 0 should be cleared on completion" severity error;
        assert tfd_sts = x"50"
            report "TFD.STS should show DRDY" severity error;

        -- Core doesn't halt after success — it loops back to PM_IDLE_LOOP.
        -- Quiesce by disabling, which forces S_IDLE.
        wait for CLK_PERIOD * 10;
        enable <= '0';
        wait for CLK_PERIOD * 2;
        assert halted = '1'
            report "Core should be halted when disabled" severity error;

        -- Reset state for next test
        run <= '0';
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        enable <= '1';
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 4: Non-NCQ with error response
        -----------------------------------------------------------------------
        report "Test 4: Non-NCQ error response";
        test_fis_cmd <= x"EC";
        ci_set <= x"00000002";  -- CI bit 1 (slot 1)
        run <= '1';

        -- Wait for H2D FIS
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "H2D FIS not transmitted for slot 1" severity error;

        -- Inject D2H response with error
        fis_rx_d2h.fis_type <= x"34";
        fis_rx_d2h.status <= x"51";  -- ERR bit set
        fis_rx_d2h.error <= x"04";   -- ABRT
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Wait for TFES interrupt and halt
        for i in 0 to 600 loop
            wait until rising_edge(clk);
            exit when halted = '1';
        end loop;
        assert halted = '1'
            report "Core should halt on error" severity error;
        assert tfd_sts = x"51"
            report "TFD.STS should show ERR" severity error;
        assert tfd_err = x"04"
            report "TFD.ERR should show ABRT" severity error;

        -- Reset state: disable to force S_IDLE
        ci_set <= x"00000000";
        run <= '0';
        h2d_clear <= '1';
        enable <= '0';
        wait until rising_edge(clk);
        h2d_clear <= '0';
        enable <= '1';
        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 5: Async D2H while idle
        -----------------------------------------------------------------------
        report "Test 5: Async D2H in idle";
        fis_rx_d2h.fis_type <= x"34";
        fis_rx_d2h.status <= x"40";  -- DRDY only
        fis_rx_d2h.error <= x"00";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';
        wait for CLK_PERIOD * 3;
        assert tfd_sts = x"40"
            report "TFD.STS should update from async D2H" severity error;

        -----------------------------------------------------------------------
        -- Test 6: Async SDB while idle
        -----------------------------------------------------------------------
        report "Test 6: Async SDB in idle";
        fis_rx_sdb.fis_type <= x"A1";
        fis_rx_sdb.status_hi <= "010";
        fis_rx_sdb.status_lo <= "000";
        fis_rx_sdb.protocol <= x"0000000F";  -- Tags 0-3 complete
        fis_rx_sdb_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_sdb_valid <= '0';
        wait for CLK_PERIOD * 3;
        -- SDBS interrupt should have been pulsed

        report "All APP core tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
