-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_core_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: AHCI + SATA Link Up + FIS (Phase 4)
--
-- DUT: ahci_top (G_NUM_PORTS=1) + sata_fpga_mock
-- Uses eth_bram_axi_slave (4KB) for DMA BRAM
--
-- BRAM layout:
--   0x000-0x3FF  Command List (1KB, 32 slots x 32B)
--   0x400-0x4FF  FIS Receive area (256B)
--   0x500-0x57F  Command Table 0 (CFIS 64B + PRDT)
--   0x800-0xFFF  Data region
--
-- Tests (6):
--   1: Poll PxSSTS.DET=3 (link up via OOB)
--   2: Read PxTFD.STS after device sends D2H signature (0x50 DRDY)
--   3: Pre-load CLB/FIS area/CTBA in BRAM via DA port
--   4: Set PxCLB=0, PxFB=0x400, PxCMD.FRE=1, PxCMD.ST=1 -> PxCMD.CR=1
--   5: Write PxCI bit 0 (IDENTIFY, PRDTL=0) -> poll PxIS.DHRS
--   6: Read PxTFD.STS = 0x50 (DRDY, no error)
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.axi4lite_pkg.all;
use work.axi4_pkg.all;
use work.sata_pkg.all;

entity ahci_core_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity ahci_core_test;

architecture rtl of ahci_core_test is

    -- Reset
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- AXI4-Lite to ahci_top registers
    signal s_axi_in  : axi4lite_slave_in_t  := AXIL_SLAVE_IN_INIT;
    signal s_axi_out : axi4lite_slave_out_t;

    -- AXI4 DMA (ahci_top -> BRAM)
    signal dma_m2s : axi4_m2s_t;
    signal dma_s2m : axi4_s2m_t;

    -- MSI-X sink
    signal msi_axi_out : axi4lite_master_out_t;
    signal msi_axi_in  : axi4lite_master_in_t := AXIL_MASTER_IN_INIT;

    -- SATA crossover signals (ahci_top port 0 <-> mock)
    signal sata_tx_data    : std_logic_vector(31 downto 0);
    signal sata_tx_charisk : std_logic_vector(3 downto 0);
    signal sata_tx_valid   : std_logic;
    signal sata_rx_data    : std_logic_vector(31 downto 0);
    signal sata_rx_charisk : std_logic_vector(3 downto 0);
    signal sata_rx_valid   : std_logic;
    signal oob_tx_comreset : std_logic;
    signal oob_tx_comwake  : std_logic;
    signal oob_rx_cominit  : std_logic;
    signal oob_rx_comwake  : std_logic;

    -- BRAM DA port
    signal da_addr  : std_logic_vector(11 downto 0) := (others => '0');
    signal da_wdata : std_logic_vector(7 downto 0)  := (others => '0');
    signal da_wen   : std_logic := '0';
    signal da_rdata : std_logic_vector(7 downto 0);

    -- MSI-X sink: always accept writes
    signal msi_bvalid_r : std_logic := '0';

    -- Test FSM
    type state_t is (
        ST_RESET_WAIT,
        -- AXI subroutines
        AXI_RD_AR, AXI_RD_R,
        AXI_WR_AW, AXI_WR_B,
        -- BRAM preload
        DA_WRITE,
        -- Test sequence
        T1_POLL_SSTS, T1_CHECK,
        T2_READ_TFD,  T2_CHECK,
        T3_PRELOAD,
        T4_WRITE_CLB, T4_WRITE_FB, T4_WRITE_CMD_FRE, T4_WRITE_CMD_ST,
        T4_POLL_CR,
        T5_WRITE_CI, T5_POLL_IS,
        T6_READ_TFD, T6_CHECK,
        ST_PASS, ST_FAIL
    );
    signal state     : state_t := ST_RESET_WAIT;
    signal ret_state : state_t := ST_PASS;

    signal rst_wait : unsigned(7 downto 0) := (others => '0');
    signal test_num : unsigned(6 downto 0) := (others => '0');
    signal poll_cnt : unsigned(23 downto 0) := (others => '0');

    -- AXI transaction regs
    signal axi_addr  : std_logic_vector(31 downto 0) := (others => '0');
    signal axi_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal axi_rdata : std_logic_vector(31 downto 0) := (others => '0');
    signal expected  : std_logic_vector(31 downto 0) := (others => '0');
    signal mask      : std_logic_vector(31 downto 0) := (others => '1');

    -- DA preload state
    signal da_idx : natural range 0 to 4095 := 0;

    -- Watchdog / heartbeat / knight rider
    constant WDOG_MAX : natural := 1_440_000_000 - 1;
    signal wdog_cnt : natural range 0 to WDOG_MAX := 0;
    signal hb_cnt : unsigned(24 downto 0) := (others => '0');
    signal kr_reg : std_logic_vector(6 downto 0) := "0000001";
    signal kr_cnt : unsigned(23 downto 0) := (others => '0');
    signal kr_dir : std_logic := '0';

    -- Command Header byte layout (32 bytes):
    -- Bytes 0-3: DW0: CFL=5, A=0, W=0, P=0, R=0, B=0, C=0, PRDTL=0
    -- Bytes 4-7: PRDBC (set by HW)
    -- Bytes 8-11: CTBA low = 0x500
    -- Bytes 12-15: CTBA high = 0
    -- Bytes 16-31: Reserved

    -- Command FIS (IDENTIFY): 5 dwords at CTBA (0x500):
    -- DW0: FIS type=0x27, PM=0x80 (C=1), cmd=0xEC, features=0
    -- DW1-4: zeros (LBA=0, device=0xE0, count=0)

begin

    ---------------------------------------------------------------------------
    -- Reset synchronizer
    ---------------------------------------------------------------------------
    process(sys_clk, pll_lock)
    begin
        if pll_lock = '0' then
            rst_sr <= (others => '1');
        elsif rising_edge(sys_clk) then
            rst_sr <= rst_sr(2 downto 0) & '0';
        end if;
    end process;
    rst <= rst_sr(3);

    ---------------------------------------------------------------------------
    -- DUT: ahci_top
    ---------------------------------------------------------------------------
    -- Map DMA AXI4 record signals
    dma_s2m.awready <= '0';
    dma_s2m.wready  <= '0';
    dma_s2m.bvalid  <= '0';
    dma_s2m.bresp   <= "00";
    dma_s2m.arready <= '0';
    dma_s2m.rvalid  <= '0';
    dma_s2m.rdata   <= (others => '0');
    dma_s2m.rresp   <= "00";
    dma_s2m.rlast   <= '0';

    u_ahci : entity work.ahci_top
        generic map (
            G_NUM_PORTS => 1
        )
        port map (
            clk             => sys_clk,
            rst             => rst,
            cfg_addr        => (others => '0'),
            cfg_wdata       => (others => '0'),
            cfg_wen         => '0',
            cfg_be          => (others => '0'),
            cfg_rdata       => open,
            cfg_ren         => '0',
            s_axi_in        => s_axi_in,
            s_axi_out       => s_axi_out,
            -- DMA: connect to BRAM
            m_axi_awvalid   => dma_m2s.awvalid,
            m_axi_awaddr    => dma_m2s.awaddr,
            m_axi_awlen     => dma_m2s.awlen,
            m_axi_awsize    => dma_m2s.awsize,
            m_axi_awburst   => dma_m2s.awburst,
            m_axi_awready   => dma_s2m.awready,
            m_axi_wvalid    => dma_m2s.wvalid,
            m_axi_wdata     => dma_m2s.wdata,
            m_axi_wstrb     => dma_m2s.wstrb,
            m_axi_wlast     => dma_m2s.wlast,
            m_axi_wready    => dma_s2m.wready,
            m_axi_bvalid    => dma_s2m.bvalid,
            m_axi_bresp     => dma_s2m.bresp,
            m_axi_bready    => dma_m2s.bready,
            m_axi_arvalid   => dma_m2s.arvalid,
            m_axi_araddr    => dma_m2s.araddr,
            m_axi_arlen     => dma_m2s.arlen,
            m_axi_arsize    => dma_m2s.arsize,
            m_axi_arburst   => dma_m2s.arburst,
            m_axi_arready   => dma_s2m.arready,
            m_axi_rvalid    => dma_s2m.rvalid,
            m_axi_rdata     => dma_s2m.rdata,
            m_axi_rresp     => dma_s2m.rresp,
            m_axi_rlast     => dma_s2m.rlast,
            m_axi_rready    => dma_m2s.rready,
            msi_axi_out     => msi_axi_out,
            msi_axi_in      => msi_axi_in,
            -- SATA port 0: crossover to mock
            sata0_tx_data   => sata_tx_data,
            sata0_tx_charisk=> sata_tx_charisk,
            sata0_tx_valid  => sata_tx_valid,
            sata0_rx_data   => sata_rx_data,
            sata0_rx_charisk=> sata_rx_charisk,
            sata0_rx_valid  => sata_rx_valid,
            sata0_oob_tx_comreset => oob_tx_comreset,
            sata0_oob_tx_comwake  => oob_tx_comwake,
            sata0_oob_rx_cominit  => oob_rx_cominit,
            sata0_oob_rx_comwake  => oob_rx_comwake,
            -- Unused SATA ports
            sata1_tx_data   => open, sata1_tx_charisk => open, sata1_tx_valid => open,
            sata1_rx_data   => (others => '0'), sata1_rx_charisk => (others => '0'),
            sata1_rx_valid  => '0',
            sata1_oob_tx_comreset => open, sata1_oob_tx_comwake => open,
            sata1_oob_rx_cominit => '0', sata1_oob_rx_comwake => '0',
            sata2_tx_data   => open, sata2_tx_charisk => open, sata2_tx_valid => open,
            sata2_rx_data   => (others => '0'), sata2_rx_charisk => (others => '0'),
            sata2_rx_valid  => '0',
            sata2_oob_tx_comreset => open, sata2_oob_tx_comwake => open,
            sata2_oob_rx_cominit => '0', sata2_oob_rx_comwake => '0',
            sata3_tx_data   => open, sata3_tx_charisk => open, sata3_tx_valid => open,
            sata3_rx_data   => (others => '0'), sata3_rx_charisk => (others => '0'),
            sata3_rx_valid  => '0',
            sata3_oob_tx_comreset => open, sata3_oob_tx_comwake => open,
            sata3_oob_rx_cominit => '0', sata3_oob_rx_comwake => '0',
            em_led_activity => open, em_led_locate => open, em_led_fault => open
        );

    ---------------------------------------------------------------------------
    -- DMA BRAM (4KB)
    ---------------------------------------------------------------------------
    u_bram : entity work.eth_bram_axi_slave
        generic map (
            G_ADDR_BITS => 12  -- 4KB
        )
        port map (
            clk      => sys_clk,
            rst      => rst,
            axi_in   => dma_m2s,
            axi_out  => dma_s2m,
            da_addr  => da_addr,
            da_wdata => da_wdata,
            da_wen   => da_wen,
            da_rdata => da_rdata
        );

    ---------------------------------------------------------------------------
    -- Mock SATA device
    ---------------------------------------------------------------------------
    u_mock : entity work.sata_fpga_mock
        port map (
            clk             => sys_clk,
            rst             => rst,
            host_tx_data    => sata_tx_data,
            host_tx_charisk => sata_tx_charisk,
            host_tx_valid   => sata_tx_valid,
            host_rx_data    => sata_rx_data,
            host_rx_charisk => sata_rx_charisk,
            host_rx_valid   => sata_rx_valid,
            oob_tx_comreset => oob_tx_comreset,
            oob_tx_comwake  => oob_tx_comwake,
            oob_rx_cominit  => oob_rx_cominit,
            oob_rx_comwake  => oob_rx_comwake,
            link_ready      => open,
            device_sig      => open,
            dbg_d2h_sent    => open,
            dbg_fis_state   => open,
            dbg_dev_crc_err => open,
            dbg_dev_link_err=> open
        );

    ---------------------------------------------------------------------------
    -- MSI-X sink: always accept
    ---------------------------------------------------------------------------
    msi_axi_in.awready <= '1';
    msi_axi_in.wready  <= '1';
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                msi_bvalid_r <= '0';
            elsif msi_axi_out.awvalid = '1' then
                msi_bvalid_r <= '1';
            elsif msi_axi_out.bready = '1' and msi_bvalid_r = '1' then
                msi_bvalid_r <= '0';
            end if;
        end if;
    end process;
    msi_axi_in.bvalid  <= msi_bvalid_r;
    msi_axi_in.bresp   <= "00";
    msi_axi_in.arready <= '0';
    msi_axi_in.rdata   <= (others => '0');
    msi_axi_in.rresp   <= "00";
    msi_axi_in.rvalid  <= '0';

    ---------------------------------------------------------------------------
    -- Heartbeat / Watchdog
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then hb_cnt <= (others => '0');
            else hb_cnt <= hb_cnt + 1; end if;
        end if;
    end process;

    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then wdog_cnt <= 0;
            elsif state /= ST_PASS and state /= ST_FAIL then
                if wdog_cnt < WDOG_MAX then wdog_cnt <= wdog_cnt + 1; end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Test FSM
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                state     <= ST_RESET_WAIT;
                rst_wait  <= (others => '0');
                test_num  <= (others => '0');
                s_axi_in  <= AXIL_SLAVE_IN_INIT;
                da_wen    <= '0';
                poll_cnt  <= (others => '0');
            elsif wdog_cnt >= WDOG_MAX then
                state <= ST_FAIL;
            else
                -- Defaults
                da_wen <= '0';

                case state is
                    when ST_RESET_WAIT =>
                        if rst_wait = x"FF" then
                            test_num <= "0000001";
                            poll_cnt <= (others => '0');
                            state <= T1_POLL_SSTS;
                        else
                            rst_wait <= rst_wait + 1;
                        end if;

                    -----------------------------------------------------------
                    -- Test 1: Poll PxSSTS.DET=3 (link up)
                    -----------------------------------------------------------
                    when T1_POLL_SSTS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSSTS, 32));
                        expected  <= x"00000003";  -- DET=3
                        mask      <= x"0000000F";
                        ret_state <= T1_CHECK;
                        state     <= AXI_RD_AR;

                    when T1_CHECK =>
                        if (axi_rdata and x"0000000F") = x"00000003" then
                            test_num <= "0000010";
                            state <= T2_READ_TFD;
                        else
                            poll_cnt <= poll_cnt + 1;
                            if poll_cnt >= x"FFFFFF" then
                                state <= ST_FAIL;
                            else
                                state <= T1_POLL_SSTS;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- Test 2: Read PxTFD.STS (expect 0x50 DRDY)
                    -----------------------------------------------------------
                    when T2_READ_TFD =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxTFD, 32));
                        expected  <= x"00000050";
                        mask      <= x"000000FF";
                        ret_state <= T3_PRELOAD;
                        state     <= AXI_RD_AR;

                    when T2_CHECK =>
                        null;

                    -----------------------------------------------------------
                    -- Test 3: Pre-load BRAM via DA port
                    -----------------------------------------------------------
                    when T3_PRELOAD =>
                        test_num <= "0000011";
                        da_idx <= 0;
                        state <= DA_WRITE;
                        ret_state <= T4_WRITE_CLB;

                    when DA_WRITE =>
                        -- Write one byte per cycle to BRAM DA port
                        da_addr <= std_logic_vector(to_unsigned(da_idx, 12));
                        da_wen  <= '1';
                        case da_idx is
                            -- Command Header slot 0, DW0 bytes 0-3:
                            -- CFL=5 (CFIS length in dwords), flags=0, PRDTL=0
                            when 0 =>      da_wdata <= x"05";  -- CFL=5
                            when 1 =>      da_wdata <= x"00";  -- flags
                            when 2 =>      da_wdata <= x"00";  -- PRDTL low
                            when 3 =>      da_wdata <= x"00";  -- PRDTL high
                            -- DW2 (bytes 8-11): CTBA = 0x500
                            when 8 =>      da_wdata <= x"00";  -- CTBA byte 0
                            when 9 =>      da_wdata <= x"05";  -- CTBA byte 1
                            when 10 =>     da_wdata <= x"00";
                            when 11 =>     da_wdata <= x"00";
                            -- CTBA at 0x500: CFIS (Register H2D FIS)
                            -- DW0: type=0x27, C=1|PM=0x80, cmd=0xEC, features=0
                            when 16#500# => da_wdata <= x"27";  -- FIS type
                            when 16#501# => da_wdata <= x"80";  -- C=1
                            when 16#502# => da_wdata <= x"EC";  -- IDENTIFY
                            when 16#503# => da_wdata <= x"00";  -- features
                            -- DW1: device=0xE0
                            when 16#507# => da_wdata <= x"E0";
                            when others =>  da_wdata <= x"00";
                        end case;

                        if da_idx >= 16#510# then
                            -- Done preloading
                            da_wen <= '0';
                            state <= ret_state;
                        else
                            -- Skip non-essential regions for speed
                            if da_idx < 12 then
                                da_idx <= da_idx + 1;
                            elsif da_idx < 16#500# then
                                da_idx <= 16#500#;
                            else
                                da_idx <= da_idx + 1;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- Test 4: Configure AHCI port
                    -----------------------------------------------------------
                    when T4_WRITE_CLB =>
                        test_num <= "0000100";
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCLB, 32));
                        axi_wdata <= x"00000000";  -- CLB = 0
                        ret_state <= T4_WRITE_FB;
                        state     <= AXI_WR_AW;

                    when T4_WRITE_FB =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + 16#08#, 32));  -- PxFB
                        axi_wdata <= x"00000400";  -- FB = 0x400
                        ret_state <= T4_WRITE_CMD_FRE;
                        state     <= AXI_WR_AW;

                    when T4_WRITE_CMD_FRE =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        axi_wdata <= x"00000010";  -- FRE=1 (bit 4)
                        ret_state <= T4_WRITE_CMD_ST;
                        state     <= AXI_WR_AW;

                    when T4_WRITE_CMD_ST =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        axi_wdata <= x"00000011";  -- FRE=1, ST=1 (bit 0)
                        ret_state <= T4_POLL_CR;
                        state     <= AXI_WR_AW;

                    when T4_POLL_CR =>
                        -- Poll PxCMD.CR (bit 15) = 1
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        expected  <= x"00008000";  -- CR=1
                        mask      <= x"00008000";
                        ret_state <= T5_WRITE_CI;
                        state     <= AXI_RD_AR;

                    -----------------------------------------------------------
                    -- Test 5: Issue IDENTIFY command
                    -----------------------------------------------------------
                    when T5_WRITE_CI =>
                        test_num <= "0000101";
                        -- Write PxCI bit 0
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + 16#38#, 32));  -- PxCI offset 0x38
                        axi_wdata <= x"00000001";
                        ret_state <= T5_POLL_IS;
                        state     <= AXI_WR_AW;

                    when T5_POLL_IS =>
                        -- Poll PxIS.DHRS (bit 0)
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        expected  <= x"00000001";  -- DHRS
                        mask      <= x"00000001";
                        ret_state <= T6_READ_TFD;
                        state     <= AXI_RD_AR;

                    -----------------------------------------------------------
                    -- Test 6: Verify final TFD
                    -----------------------------------------------------------
                    when T6_READ_TFD =>
                        test_num <= "0000110";
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxTFD, 32));
                        expected  <= x"00000050";
                        mask      <= x"000000FF";
                        ret_state <= ST_PASS;
                        state     <= AXI_RD_AR;

                    when T6_CHECK =>
                        null;

                    -----------------------------------------------------------
                    -- AXI Read subroutine
                    -----------------------------------------------------------
                    when AXI_RD_AR =>
                        s_axi_in.araddr  <= axi_addr;
                        s_axi_in.arvalid <= '1';
                        s_axi_in.rready  <= '1';
                        if s_axi_out.arready = '1' then
                            s_axi_in.arvalid <= '0';
                            state <= AXI_RD_R;
                        end if;

                    when AXI_RD_R =>
                        s_axi_in.rready <= '1';
                        if s_axi_out.rvalid = '1' then
                            s_axi_in.rready <= '0';
                            axi_rdata <= s_axi_out.rdata;
                            if (s_axi_out.rdata and mask) = (expected and mask) then
                                state <= ret_state;
                            else
                                -- For polling states, return to caller for retry
                                if ret_state = T1_CHECK then
                                    state <= T1_CHECK;
                                elsif ret_state = T5_POLL_IS then
                                    -- Retry poll
                                    state <= T5_POLL_IS;
                                else
                                    state <= ST_FAIL;
                                end if;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- AXI Write subroutine
                    -----------------------------------------------------------
                    when AXI_WR_AW =>
                        s_axi_in.awaddr  <= axi_addr;
                        s_axi_in.awvalid <= '1';
                        s_axi_in.wdata   <= axi_wdata;
                        s_axi_in.wstrb   <= "1111";
                        s_axi_in.wvalid  <= '1';
                        s_axi_in.bready  <= '1';
                        if s_axi_out.awready = '1' and s_axi_out.wready = '1' then
                            s_axi_in.awvalid <= '0';
                            s_axi_in.wvalid  <= '0';
                            state <= AXI_WR_B;
                        end if;

                    when AXI_WR_B =>
                        s_axi_in.bready <= '1';
                        if s_axi_out.bvalid = '1' then
                            s_axi_in.bready <= '0';
                            state <= ret_state;
                        end if;

                    when ST_PASS => null;
                    when ST_FAIL => null;
                    when others  => state <= ST_FAIL;
                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Knight rider
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                kr_reg <= "0000001"; kr_cnt <= (others => '0'); kr_dir <= '0';
            elsif state = ST_PASS then
                kr_cnt <= kr_cnt + 1;
                if kr_cnt = 0 then
                    if kr_dir = '0' then
                        kr_reg <= kr_reg(5 downto 0) & '0';
                        if kr_reg(5) = '1' then kr_dir <= '1'; end if;
                    else
                        kr_reg <= '0' & kr_reg(6 downto 1);
                        if kr_reg(1) = '1' then kr_dir <= '0'; end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- LED output
    ---------------------------------------------------------------------------
    process(state, test_num, hb_cnt, kr_reg)
    begin
        if state = ST_PASS then
            led_o <= not (hb_cnt(24) & kr_reg);
        elsif state = ST_FAIL then
            led_o <= not x"FF";
        else
            led_o <= not (hb_cnt(24) & std_logic_vector(test_num));
        end if;
    end process;

end architecture rtl;
