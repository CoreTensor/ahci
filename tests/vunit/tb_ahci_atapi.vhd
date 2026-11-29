-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_atapi.vhd
-- Standard: VHDL-2008
-- Testbench for ATAPI (PACKET) command handling
-- Tests: A-bit in command header triggers ATAPI path:
--   1. H2D FIS with PACKET (0xA0) command
--   2. PIO Setup from device (D=1, host-to-device)
--   3. ACMD fetched from CTBA+0x40 and sent as Data FIS
--   4. D2H completion

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;
use work.app_isa_pkg.all;

entity tb_ahci_atapi is
end entity tb_ahci_atapi;

architecture sim of tb_ahci_atapi is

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

    -- Data TX interface (ATAPI ACMD output)
    signal data_tx_valid    : std_logic;
    signal data_tx_data     : std_logic_vector(31 downto 0);
    signal data_tx_last     : std_logic;
    signal data_tx_ready    : std_logic := '0';

    -- Test tracking
    signal test_done        : boolean := false;
    signal h2d_count        : natural := 0;
    signal last_h2d_cmd     : std_logic_vector(7 downto 0) := (others => '0');
    signal dma_phase        : natural := 0;
    signal acmd_dwords_rx   : natural := 0;
    signal acmd_dw0         : std_logic_vector(31 downto 0) := (others => '0');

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
            data_tx_valid    => data_tx_valid,
            data_tx_data     => data_tx_data,
            data_tx_last     => data_tx_last,
            data_tx_ready    => data_tx_ready,
            dmem_dma_trigger => dmem_dma_trigger,
            dmem_dma_ready   => dmem_dma_ready,
            dmem_dma_addr    => dmem_dma_addr,
            dmem_dma_dwords  => dmem_dma_dwords,
            dmem_dma_done    => dmem_dma_done,
            dmem_dma_error   => dmem_dma_error
        );

    -- DMA responder: serves command header, command FIS, and ACMD
    dma_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_cmd_grant <= '0';
                dma_cmd_valid <= '0';
                dma_cmd_last <= '0';
                dma_phase <= 0;
            else
                if dma_cmd_req = '1' and dma_cmd_grant = '0' and dma_cmd_valid = '0' then
                    dma_cmd_grant <= '1';
                elsif dma_cmd_grant = '1' then
                    dma_cmd_grant <= '0';
                    if dma_phase = 0 then
                        -- Phase 0: Command header (8 dwords)
                        -- A=1 (bit 5), CFL=5, W=0, PRDTL=1 (one PRDT entry for data phase)
                        dma_cmd_data <= x"00000000" &  -- DW3: CTBA_HI
                                        x"00300000" &  -- DW2: CTBA_LO
                                        x"00000000" &  -- DW1: PRDBC
                                        x"00010025";   -- DW0: PRDTL=1(bits31:16), A=1(bit5), CFL=5
                        dma_cmd_valid <= '1';
                        dma_cmd_last <= '1';
                        dma_phase <= 1;
                    elsif dma_phase = 1 then
                        -- Phase 1: Command FIS (5 dwords)
                        -- type=0x27, C=1, cmd=0xA1 (IDENTIFY PACKET DEVICE)
                        -- Microcode will override cmd to 0xA0 (PACKET)
                        dma_cmd_data <= x"00000000" &  -- DW3: count=0
                                        x"00000000" &  -- DW2: lba_hi=0
                                        x"00000000" &  -- DW1: lba_lo=0
                                        x"00A18027";   -- DW0: type=0x27, C=1, cmd=0xA1
                        dma_cmd_valid <= '1';
                        dma_cmd_last <= '1';
                        dma_phase <= 2;
                    elsif dma_phase = 2 then
                        -- Phase 2: ACMD fetch (4 dwords from CTBA+0x40)
                        -- SCSI INQUIRY command: 0x12, 0x00, 0x00, 0x00, 0xFF, 0x00...
                        dma_cmd_data <= x"0000FF00" &  -- DW3: alloc_len=0xFF, etc
                                        x"00000000" &  -- DW2: zeros
                                        x"00000000" &  -- DW1: zeros
                                        x"00000012";   -- DW0: INQUIRY opcode=0x12
                        dma_cmd_valid <= '1';
                        dma_cmd_last <= '1';
                        dma_phase <= 3;
                    else
                        -- Any further DMA: return zeros
                        dma_cmd_data <= (others => '0');
                        dma_cmd_valid <= '1';
                        dma_cmd_last <= '1';
                    end if;
                elsif dma_cmd_valid = '1' and dma_cmd_last = '1' then
                    dma_cmd_valid <= '0';
                    dma_cmd_last <= '0';
                end if;
            end if;
        end if;
    end process;

    -- FIS TX responder: accept H2D FIS, capture command byte
    fis_tx_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fis_tx_h2d_ready <= '0';
                h2d_count <= 0;
            elsif fis_tx_h2d_valid = '1' and fis_tx_h2d_ready = '0' then
                fis_tx_h2d_ready <= '1';
                h2d_count <= h2d_count + 1;
                last_h2d_cmd <= fis_tx_h2d.command;
            elsif fis_tx_h2d_ready = '1' then
                fis_tx_h2d_ready <= '0';
            end if;
        end if;
    end process;

    -- Data TX responder: accept ACMD dwords, capture first dword
    data_tx_responder : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                data_tx_ready <= '0';
                acmd_dwords_rx <= 0;
            else
                -- Always ready to accept data
                data_tx_ready <= '1';
                if data_tx_valid = '1' and data_tx_ready = '1' then
                    acmd_dwords_rx <= acmd_dwords_rx + 1;
                    if acmd_dwords_rx = 0 then
                        acmd_dw0 <= data_tx_data;
                    end if;
                end if;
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

    main : process
    begin
        report "ATAPI Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: ATAPI PACKET command flow
        -- Command header A=1 → microcode overrides cmd to 0xA0
        -- → PIO Setup from device → ACMD sent as Data FIS → D2H completion
        -----------------------------------------------------------------------
        report "Test 1: ATAPI PACKET command";

        enable <= '1';
        run    <= '1';
        wait until rising_edge(clk);

        -- Issue slot 0 (A=1)
        ci_set <= x"00000001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Wait for H2D FIS to be sent
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when h2d_count >= 1;
        end loop;

        assert h2d_count >= 1
            report "T1: Should have sent H2D FIS" severity error;

        -- Verify command byte was overridden to PACKET (0xA0)
        assert last_h2d_cmd = x"A0"
            report "T1: Command should be PACKET (0xA0), got 0x" &
                   integer'image(to_integer(unsigned(last_h2d_cmd)))
            severity error;

        -- Device sends PIO Setup (D=1, host→device write for ACMD)
        fis_rx_pio <= FIS_PIO_SETUP_INIT;
        fis_rx_pio.d <= '1';             -- host→device
        fis_rx_pio.status <= x"58";       -- DRQ=1
        fis_rx_pio.transfer_cnt <= x"0010"; -- 16 bytes
        fis_rx_pio_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_pio_valid <= '0';

        -- Wait for ACMD to be sent as Data FIS (4 dwords)
        for i in 0 to 2000 loop
            wait until rising_edge(clk);
            exit when acmd_dwords_rx >= 4;
        end loop;

        assert acmd_dwords_rx >= 4
            report "T1: Should have sent 4 ACMD dwords, got " &
                   integer'image(acmd_dwords_rx)
            severity error;

        -- Verify first ACMD dword is INQUIRY (0x12)
        assert acmd_dw0 = x"00000012"
            report "T1: First ACMD dword should be 0x00000012 (INQUIRY)"
            severity error;

        -- Device sends D2H FIS (completion)
        fis_rx_d2h <= FIS_REG_D2H_INIT;
        fis_rx_d2h.status <= x"50";  -- DRDY, no error
        fis_rx_d2h.error  <= x"00";
        fis_rx_d2h_valid <= '1';
        wait until rising_edge(clk);
        fis_rx_d2h_valid <= '0';

        -- Wait for completion: CI clear + DHRS
        for i in 0 to 500 loop
            wait until rising_edge(clk);
            exit when is_dhrs = '1';
        end loop;

        assert is_dhrs = '1'
            report "T1: DHRS interrupt should have been posted" severity error;

        assert tfd_sts = x"50"
            report "T1: TFD STS should be 0x50, got 0x" &
                   integer'image(to_integer(unsigned(tfd_sts)))
            severity error;

        report "All ATAPI tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
