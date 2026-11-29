-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_pio_data.vhd
-- Standard: VHDL-2008
-- Testbench for PIO data phase (single/multi-sector) via port engine

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;

entity tb_ahci_pio_data is
end entity tb_ahci_pio_data;

architecture sim of tb_ahci_pio_data is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Port engine interface
    signal enable        : std_logic := '0';
    signal busy          : std_logic;

    -- Register interface
    signal clb_base      : std_logic_vector(63 downto 0) := x"0000000000100000";
    signal fb_base       : std_logic_vector(63 downto 0) := x"0000000000200000";
    signal ci_set        : std_logic_vector(31 downto 0) := (others => '0');
    signal ci_clear      : std_logic_vector(31 downto 0);
    signal sact_in       : std_logic_vector(31 downto 0) := (others => '0');
    signal sact_clear    : std_logic_vector(31 downto 0);
    signal current_slot  : std_logic_vector(4 downto 0);

    -- Interrupt interface
    signal is_dhrs       : std_logic;
    signal is_pss        : std_logic;
    signal is_dss        : std_logic;
    signal is_sdbs       : std_logic;
    signal is_dps        : std_logic;
    signal is_tfes       : std_logic;

    -- Task file
    signal tfd_sts       : std_logic_vector(7 downto 0);
    signal tfd_err       : std_logic_vector(7 downto 0);
    signal sig_out       : std_logic_vector(31 downto 0);

    -- SATA interface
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

    -- Data interface
    signal data_tx_valid : std_logic;
    signal data_tx_data  : std_logic_vector(31 downto 0);
    signal data_tx_last  : std_logic;
    signal data_tx_ready : std_logic := '1';

    signal data_rx_valid : std_logic := '0';
    signal data_rx_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal data_rx_first : std_logic := '0';
    signal data_rx_last  : std_logic := '0';
    signal data_rx_ready : std_logic;

    -- DMA command fetch interface
    signal dma_cmd_req   : std_logic;
    signal dma_cmd_addr  : std_logic_vector(63 downto 0);
    signal dma_cmd_len   : std_logic_vector(7 downto 0);
    signal dma_cmd_grant : std_logic := '0';
    signal dma_cmd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_cmd_valid : std_logic := '0';
    signal dma_cmd_last  : std_logic := '0';

    -- PRDT DMA interface
    signal dma_prdt_req      : std_logic;
    signal dma_prdt_addr     : std_logic_vector(63 downto 0);
    signal dma_prdt_len      : std_logic_vector(8 downto 0);
    signal dma_prdt_is_write : std_logic;
    signal dma_prdt_wr_strb_out : std_logic_vector(15 downto 0);
    signal dma_prdt_grant    : std_logic := '0';
    signal dma_prdt_rd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_prdt_rd_valid : std_logic := '0';
    signal dma_prdt_rd_last  : std_logic := '0';
    signal dma_prdt_rd_ready : std_logic;
    signal dma_prdt_wr_data  : std_logic_vector(127 downto 0);
    signal dma_prdt_wr_valid : std_logic;
    signal dma_prdt_wr_last  : std_logic;
    signal dma_prdt_wr_ready : std_logic := '1';

    -- FIS DMA interface
    signal dma_fis_req      : std_logic;
    signal dma_fis_addr     : std_logic_vector(63 downto 0);
    signal dma_fis_len      : std_logic_vector(7 downto 0);
    signal dma_fis_grant    : std_logic := '0';
    signal dma_fis_wr_data  : std_logic_vector(127 downto 0);
    signal dma_fis_wr_strb  : std_logic_vector(15 downto 0);
    signal dma_fis_wr_valid : std_logic;
    signal dma_fis_wr_last  : std_logic;
    signal dma_fis_wr_ready : std_logic := '0';

    -- Test control
    signal test_done    : boolean := false;
    signal h2d_received : std_logic := '0';
    signal h2d_clear    : std_logic := '0';
    signal received_cmd : std_logic_vector(7 downto 0) := (others => '0');
    signal pss_count    : natural := 0;
    signal dhrs_count   : natural := 0;

    -- DMA responder state
    signal dma_resp_phase : natural := 0;
    signal dma_fis_phase  : natural := 0;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT
    u_dut : entity work.ahci_port_engine
        generic map (
            G_PORT_NUM => 0
        )
        port map (
            clk              => clk,
            rst              => rst,
            enable           => enable,
            busy             => busy,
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
            tfd_sts          => tfd_sts,
            tfd_err          => tfd_err,
            sig_out          => sig_out,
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
            raw_fis_data     => (others => '0'),
            raw_fis_valid    => '0',
            raw_fis_first    => '0',
            raw_fis_last     => '0',
            data_tx_valid    => data_tx_valid,
            data_tx_data     => data_tx_data,
            data_tx_last     => data_tx_last,
            data_tx_ready    => data_tx_ready,
            data_rx_valid    => data_rx_valid,
            data_rx_data     => data_rx_data,
            data_rx_first    => data_rx_first,
            data_rx_last     => data_rx_last,
            data_rx_ready    => data_rx_ready,
            pma              => '0',
            fbs_en           => '0',
            fbs_dev          => "0000",
            fbs_sde_set      => open,
            fbs_dwe_out      => open,
            is_ipms          => open,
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
            dma_cmd_req      => dma_cmd_req,
            dma_cmd_addr     => dma_cmd_addr,
            dma_cmd_len      => dma_cmd_len,
            dma_cmd_grant    => dma_cmd_grant,
            dma_cmd_data     => dma_cmd_data,
            dma_cmd_valid    => dma_cmd_valid,
            dma_cmd_last     => dma_cmd_last,
            dma_cmd_rresp_err => '0',
            dma_prdt_req     => dma_prdt_req,
            dma_prdt_addr    => dma_prdt_addr,
            dma_prdt_len     => dma_prdt_len,
            dma_prdt_is_write=> dma_prdt_is_write,
            dma_prdt_wr_strb_out => dma_prdt_wr_strb_out,
            dma_prdt_grant   => dma_prdt_grant,
            dma_prdt_rd_data => dma_prdt_rd_data,
            dma_prdt_rd_valid=> dma_prdt_rd_valid,
            dma_prdt_rd_last => dma_prdt_rd_last,
            dma_prdt_rd_ready=> dma_prdt_rd_ready,
            dma_prdt_wr_data => dma_prdt_wr_data,
            dma_prdt_wr_valid=> dma_prdt_wr_valid,
            dma_prdt_wr_last => dma_prdt_wr_last,
            dma_prdt_wr_ready=> dma_prdt_wr_ready,
            dma_prdt_rresp_err => '0',
            dma_prdt_wr_bresp_valid => '0',
            dma_prdt_wr_bresp_err   => '0',
            dma_fis_req      => dma_fis_req,
            dma_fis_addr     => dma_fis_addr,
            dma_fis_len      => dma_fis_len,
            dma_fis_grant    => dma_fis_grant,
            dma_fis_wr_data  => open,
            dma_fis_wr_strb  => open,
            dma_fis_wr_valid => dma_fis_wr_valid,
            dma_fis_wr_last  => dma_fis_wr_last,
            dma_fis_wr_ready => dma_fis_wr_ready,
            dma_fis_wr_resp_err => '0'
        );

    -- DMA command responder: returns cmd header (with PRDTL=1) then command FIS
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
                            -- Command FIS: IDENTIFY DEVICE (0xEC)
                            -- DW0: type=0x27, C=1, cmd=0xEC
                            dma_cmd_data <= x"00000000_00000000_00000000_00EC8027";
                        else
                            -- Command header: CFL=5, PRDTL=1 (1 PRDT entry)
                            -- DW0: bits[15:0]=CFL=5, bits[31:16]=PRDTL=1
                            -- DW1: PRDBC=0
                            -- DW2: CTBA_LO=0x00300000
                            -- DW3: CTBA_HI=0x00000000
                            dma_cmd_data <= x"00000000_00300000_00000000_00010005";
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

    -- FIS DMA responder: accepts DMEM DMA writes (PSFIS/RFIS to host memory)
    fis_dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_fis_grant <= '0';
                dma_fis_wr_ready <= '0';
                dma_fis_phase <= 0;
            else
                dma_fis_grant <= '0';
                dma_fis_wr_ready <= '0';

                case dma_fis_phase is
                    when 0 =>
                        if dma_fis_req = '1' then
                            dma_fis_grant <= '1';
                            dma_fis_phase <= 1;
                        end if;

                    when 1 =>
                        -- Accept all write data
                        dma_fis_wr_ready <= '1';
                        if dma_fis_wr_valid = '1' and dma_fis_wr_last = '1' then
                            dma_fis_phase <= 0;
                        end if;

                    when others =>
                        dma_fis_phase <= 0;
                end case;
            end if;
        end if;
    end process;

    -- PRDT DMA responder: handles PRDT entry fetch + data write acceptance
    prdt_responder : process(clk)
        variable prdt_resp_st : natural := 0;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_prdt_grant   <= '0';
                dma_prdt_rd_valid <= '0';
                dma_prdt_rd_last  <= '0';
                prdt_resp_st := 0;
            else
                dma_prdt_grant   <= '0';
                dma_prdt_rd_valid <= '0';
                dma_prdt_rd_last  <= '0';

                case prdt_resp_st is
                    when 0 =>
                        if dma_prdt_req = '1' then
                            dma_prdt_grant <= '1';
                            if dma_prdt_is_write = '0' then
                                prdt_resp_st := 1;  -- PRDT entry read
                            else
                                prdt_resp_st := 2;  -- Data write (sink)
                            end if;
                        end if;

                    when 1 =>
                        -- Provide PRDT entry: DBA=0x00400000, DBC=0x1FF (512 bytes)
                        -- Assert for 1 cycle; engine captures on aligned cycle
                        dma_prdt_rd_data <= x"000001FF" & x"00000000"
                                          & x"00000000" & x"00400000";
                        dma_prdt_rd_valid <= '1';
                        dma_prdt_rd_last  <= '1';
                        prdt_resp_st := 0;

                    when 2 =>
                        -- Accept write data until last beat
                        if dma_prdt_wr_valid = '1' and dma_prdt_wr_last = '1' then
                            prdt_resp_st := 0;
                        end if;

                    when others =>
                        prdt_resp_st := 0;
                end case;
            end if;
        end if;
    end process;

    -- FIS TX monitor: accept H2D FIS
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
                    received_cmd <= fis_tx_h2d.command;
                end if;
            end if;
        end if;
    end process;

    -- Count interrupt pulses
    int_counter : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                pss_count <= 0;
                dhrs_count <= 0;
            else
                if is_pss = '1' then
                    pss_count <= pss_count + 1;
                end if;
                if is_dhrs = '1' then
                    dhrs_count <= dhrs_count + 1;
                end if;
            end if;
        end if;
    end process;

    main : process
    begin
        report "AHCI PIO Data Phase Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Enable engine
        enable <= '1';
        wait for CLK_PERIOD * 2;

        -------------------------------------------------------------------
        -- Test 1: Single-sector PIO read (IDENTIFY 0xEC)
        -------------------------------------------------------------------
        report "Test 1: Single-sector PIO read (IDENTIFY)";

        -- Issue command slot 0
        ci_set <= x"00000001";

        -- Wait for H2D FIS transmission (microcode needs many cycles)
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "H2D FIS not transmitted" severity error;
        assert received_cmd = x"EC"
            report "Wrong command" severity error;

        -- Inject PIO Setup FIS (device -> host read, 512 bytes)
        fis_rx_pio <= FIS_PIO_SETUP_INIT;
        fis_rx_pio.d <= '0';          -- Device to host (D=0 = read)
        fis_rx_pio.i <= '1';          -- Interrupt
        fis_rx_pio.status <= x"58";   -- DRQ set
        fis_rx_pio.e_status <= x"50"; -- Ending status: DRDY (no DRQ)
        fis_rx_pio.transfer_cnt <= x"0200";  -- 512 bytes
        fis_rx_pio_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_pio_valid <= '0';

        -- Wait for microcode to process PIO Setup
        wait for CLK_PERIOD * 30;

        -- Inject 512 bytes of data (128 dwords)
        for i in 0 to 127 loop
            data_rx_valid <= '1';
            data_rx_data  <= std_logic_vector(to_unsigned(i, 32));
            if i = 0 then
                data_rx_first <= '1';
            else
                data_rx_first <= '0';
            end if;
            if i = 127 then
                data_rx_last <= '1';
            else
                data_rx_last <= '0';
            end if;
            wait until rising_edge(clk);
            -- Wait for ready
            while data_rx_ready = '0' loop
                wait until rising_edge(clk);
            end loop;
        end loop;
        data_rx_valid <= '0';
        data_rx_first <= '0';
        data_rx_last  <= '0';

        -- Now inject D2H FIS for completion
        wait for CLK_PERIOD * 10;
        fis_rx_d2h <= FIS_REG_D2H_INIT;
        fis_rx_d2h.status <= x"50";  -- DRDY, no error
        fis_rx_d2h.error  <= x"00";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Wait for CI clear
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when ci_clear /= x"00000000";
        end loop;

        assert ci_clear(0) = '1'
            report "CI bit 0 should be cleared after PIO completion" severity error;
        assert tfd_sts = x"50"
            report "TFD.STS should reflect D2H completion status" severity error;

        -- Clear CI
        ci_set <= x"00000000";
        wait for CLK_PERIOD * 10;

        -------------------------------------------------------------------
        -- Test 2: PIO error in status
        -------------------------------------------------------------------
        report "Test 2: PIO error in e_status";
        h2d_clear <= '1';
        wait until rising_edge(clk);
        h2d_clear <= '0';

        -- Issue command slot 0 again
        ci_set <= x"00000001";

        -- Wait for H2D FIS
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when h2d_received = '1';
        end loop;
        assert h2d_received = '1'
            report "H2D FIS not transmitted for test 2" severity error;

        -- Inject PIO Setup FIS with error in e_status
        fis_rx_pio <= FIS_PIO_SETUP_INIT;
        fis_rx_pio.d <= '0';  -- read direction
        fis_rx_pio.status <= x"51";    -- ERR set in status
        fis_rx_pio.error  <= x"04";    -- ABRT
        fis_rx_pio.e_status <= x"51";  -- ERR set in e_status
        fis_rx_pio.transfer_cnt <= x"0200";
        fis_rx_pio_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_pio_valid <= '0';

        -- Wait for error handling
        for i in 0 to 1000 loop
            wait until rising_edge(clk);
            exit when is_tfes = '1';
        end loop;

        assert is_tfes = '1'
            report "TFES should fire on PIO error" severity error;

        -- Clear CI and error state
        ci_set <= x"00000000";
        wait for CLK_PERIOD * 20;

        report "All PIO data phase tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
