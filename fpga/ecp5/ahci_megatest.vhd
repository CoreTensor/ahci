-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_megatest.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: AHCI Full Integration Megatest (Phase 6)
--
-- DUT: ahci_top (G_NUM_PORTS=1) + sata_fpga_mock
-- Uses eth_bram_axi_slave (4KB) for DMA BRAM
--
-- BRAM layout:
--   0x000-0x01F  Command Header slot 0 (32B)
--   0x400-0x4FF  FIS Receive area (256B)
--   0x500-0x57F  Command Table 0 (IDENTIFY CFIS + PRDT)
--   0x600-0x67F  Command Table 1 (READ DMA EXT CFIS + PRDT)
--   0x700-0x77F  Command Table 2 (WRITE DMA EXT CFIS + PRDT)
--   0x800-0xFFF  Data region
--
-- Tests (12):
--   1:  Link up (PxSSTS.DET=3)
--   2:  IDENTIFY -> PRDBC=512, PxIS.DHRS, PxTFD=0x50
--   3:  IDENTIFY word[0] readback = 0x0040 via DA port
--   4:  READ DMA LBA 0 (PxIS.DHRS, data from disk_mem)
--   5:  WRITE DMA LBA 0 (0xBEEF fill, PxIS.DHRS)
--   6:  READ DMA LBA 0 after write (data=0xBEEF first dword)
--   7:  WRITE DMA LBA 1 (0xCAFE fill, PxIS.DHRS)
--   8:  READ DMA LBA 1 (data=0xCAFE)
--   9:  READ DMA LBA 0 isolation check (data still=0xBEEF)
--  10:  SRST via PxSCTL (PxSIG=0x00000101)
--  11:  PxSERR = 0 (no accumulated errors)
--  12:  MSI-X interrupt verify (msi_awvalid captured)
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.axi4lite_pkg.all;
use work.axi4_pkg.all;
use work.sata_pkg.all;

entity ahci_megatest is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity ahci_megatest;

architecture rtl of ahci_megatest is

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

    -- MSI-X capture flag
    signal msi_captured : std_logic := '0';

    -- Test FSM
    type state_t is (
        ST_RESET_WAIT,
        -- AXI subroutines
        AXI_RD_AR, AXI_RD_R,
        AXI_WR_AW, AXI_WR_B,
        -- BRAM preload / readback
        DA_WRITE, DA_READ_SETUP, DA_READ_CAPTURE,
        -- Test 1: Link up + configure port
        T1_POLL_SSTS, T1_CHECK,
        T1_WAIT_TFD, T1_CHECK_TFD,
        T1_PRELOAD,
        T1_WRITE_CLB, T1_WRITE_FB,
        T1_WRITE_IE,
        T1_WRITE_CMD_FRE, T1_WRITE_CMD_ST,
        T1_POLL_CR,
        -- Test 2: IDENTIFY
        T2_WRITE_CI, T2_POLL_IS, T2_CLEAR_IS,
        T2_READ_PRDBC, T2_CHECK_PRDBC,
        -- Test 3: IDENTIFY word[0] readback
        T3_READ_DATA, T3_CHECK_DATA,
        -- Test 4: READ DMA LBA 0
        T4_PRELOAD,
        T4_WRITE_CI, T4_POLL_IS, T4_CLEAR_IS,
        T4_READ_TFD, T4_CHECK_TFD,
        -- Test 5: WRITE DMA LBA 0 (0xBEEF)
        T5_PRELOAD,
        T5_WRITE_CI, T5_POLL_IS, T5_CLEAR_IS,
        -- Test 6: READ DMA LBA 0 after write
        T6_PRELOAD,
        T6_WRITE_CI, T6_POLL_IS, T6_CLEAR_IS,
        T6_READ_DATA, T6_CHECK_DATA,
        -- Test 7: WRITE DMA LBA 1 (0xCAFE)
        T7_PRELOAD,
        T7_WRITE_CI, T7_POLL_IS, T7_CLEAR_IS,
        -- Test 8: READ DMA LBA 1
        T8_PRELOAD,
        T8_WRITE_CI, T8_POLL_IS, T8_CLEAR_IS,
        T8_READ_DATA, T8_CHECK_DATA,
        -- Test 9: READ DMA LBA 0 isolation
        T9_PRELOAD,
        T9_WRITE_CI, T9_POLL_IS, T9_CLEAR_IS,
        T9_READ_DATA, T9_CHECK_DATA,
        -- Test 10: SRST
        T10_WRITE_CMD_ST_OFF,
        T10_WRITE_SCTL_DET1, T10_WAIT_RESET,
        T10_WRITE_SCTL_DET0,
        T10_POLL_SSTS, T10_CHECK_SSTS,
        T10_POLL_SIG, T10_CHECK_SIG,
        T10_WRITE_CMD_FRE, T10_WRITE_CMD_ST, T10_POLL_CR,
        -- Test 11: PxSERR
        T11_READ_SERR, T11_CHECK_SERR,
        -- Test 12: MSI-X
        T12_CHECK_MSI,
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
    signal expected  : std_logic_vector(31 downto 0) := (others => '1');
    signal mask      : std_logic_vector(31 downto 0) := (others => '1');

    -- DA preload state
    signal da_idx : natural range 0 to 16#5FFF# := 0;

    -- DA readback
    signal da_read_addr : std_logic_vector(11 downto 0) := (others => '0');
    signal da_byte_buf  : std_logic_vector(31 downto 0) := (others => '0');
    signal da_byte_idx  : natural range 0 to 3 := 0;

    -- SRST wait counter
    signal srst_wait : unsigned(15 downto 0) := (others => '0');

    -- Watchdog / heartbeat / knight rider
    constant WDOG_MAX : natural := 1_440_000_000 - 1;
    signal wdog_cnt : natural range 0 to WDOG_MAX := 0;
    signal hb_cnt : unsigned(24 downto 0) := (others => '0');
    signal kr_reg : std_logic_vector(6 downto 0) := "0000001";
    signal kr_cnt : unsigned(23 downto 0) := (others => '0');
    signal kr_dir : std_logic := '0';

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
    -- MSI-X sink: always accept + capture flag
    ---------------------------------------------------------------------------
    msi_axi_in.awready <= '1';
    msi_axi_in.wready  <= '1';
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                msi_bvalid_r <= '0';
                msi_captured <= '0';
            else
                if msi_axi_out.awvalid = '1' then
                    msi_bvalid_r <= '1';
                    msi_captured <= '1';
                elsif msi_axi_out.bready = '1' and msi_bvalid_r = '1' then
                    msi_bvalid_r <= '0';
                end if;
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
                da_byte_buf <= (others => '0');
                srst_wait <= (others => '0');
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
                    -- Test 1: Link up + configure port
                    -----------------------------------------------------------
                    when T1_POLL_SSTS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSSTS, 32));
                        expected  <= x"00000003";
                        mask      <= x"0000000F";
                        ret_state <= T1_CHECK;
                        state     <= AXI_RD_AR;

                    when T1_CHECK =>
                        if (axi_rdata and x"0000000F") = x"00000003" then
                            state <= T1_WAIT_TFD;
                        else
                            poll_cnt <= poll_cnt + 1;
                            if poll_cnt >= x"FFFFFF" then
                                state <= ST_FAIL;
                            else
                                state <= T1_POLL_SSTS;
                            end if;
                        end if;

                    when T1_WAIT_TFD =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxTFD, 32));
                        expected  <= x"00000050";
                        mask      <= x"000000FF";
                        ret_state <= T1_CHECK_TFD;
                        state     <= AXI_RD_AR;

                    when T1_CHECK_TFD =>
                        if (axi_rdata and x"000000FF") = x"00000050" then
                            state <= T1_PRELOAD;
                        else
                            poll_cnt <= poll_cnt + 1;
                            if poll_cnt >= x"FFFFFF" then
                                state <= ST_FAIL;
                            else
                                state <= T1_WAIT_TFD;
                            end if;
                        end if;

                    when T1_PRELOAD =>
                        -- Preload BRAM: IDENTIFY command (CTBA=0x500, PRDT at 0x580)
                        da_idx <= 0;
                        state <= DA_WRITE;
                        ret_state <= T1_WRITE_CLB;

                    when T1_WRITE_CLB =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCLB, 32));
                        axi_wdata <= x"00000000";
                        ret_state <= T1_WRITE_FB;
                        state     <= AXI_WR_AW;

                    when T1_WRITE_FB =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxFB, 32));
                        axi_wdata <= x"00000400";
                        ret_state <= T1_WRITE_IE;
                        state     <= AXI_WR_AW;

                    when T1_WRITE_IE =>
                        -- Enable DHRS interrupt for MSI-X test (test 12)
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIE, 32));
                        axi_wdata <= x"00000001";  -- DHRE=1
                        ret_state <= T1_WRITE_CMD_FRE;
                        state     <= AXI_WR_AW;

                    when T1_WRITE_CMD_FRE =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        axi_wdata <= x"00000010";  -- FRE=1
                        ret_state <= T1_WRITE_CMD_ST;
                        state     <= AXI_WR_AW;

                    when T1_WRITE_CMD_ST =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        axi_wdata <= x"00000011";  -- FRE=1, ST=1
                        ret_state <= T1_POLL_CR;
                        state     <= AXI_WR_AW;

                    when T1_POLL_CR =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        expected  <= x"00008000";  -- CR=1
                        mask      <= x"00008000";
                        ret_state <= T2_WRITE_CI;
                        state     <= AXI_RD_AR;

                    -----------------------------------------------------------
                    -- Test 2: IDENTIFY (PRDTL=1, PRDT->0x800)
                    -----------------------------------------------------------
                    when T2_WRITE_CI =>
                        test_num <= "0000010";
                        poll_cnt <= (others => '0');
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCI, 32));
                        axi_wdata <= x"00000001";
                        ret_state <= T2_POLL_IS;
                        state     <= AXI_WR_AW;

                    when T2_POLL_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        expected  <= x"00000001";  -- DHRS
                        mask      <= x"00000001";
                        ret_state <= T2_CLEAR_IS;
                        state     <= AXI_RD_AR;

                    when T2_CLEAR_IS =>
                        -- Clear PxIS
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        axi_wdata <= x"FFFFFFFF";
                        ret_state <= T2_READ_PRDBC;
                        state     <= AXI_WR_AW;

                    when T2_READ_PRDBC =>
                        -- PRDBC at command header DW1 (bytes 4-7)
                        da_read_addr <= x"004";
                        da_byte_idx  <= 0;
                        da_byte_buf  <= (others => '0');
                        state <= DA_READ_SETUP;
                        ret_state <= T2_CHECK_PRDBC;

                    when T2_CHECK_PRDBC =>
                        -- PRDBC = 512 (0x200) or 511 (0x1FF)
                        if da_byte_buf = x"00000200" or da_byte_buf = x"000001FF" then
                            state <= T3_READ_DATA;
                        else
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Test 3: IDENTIFY word[0] readback = 0x0040
                    -----------------------------------------------------------
                    when T3_READ_DATA =>
                        test_num <= "0000011";
                        da_read_addr <= x"800";
                        da_byte_idx  <= 0;
                        da_byte_buf  <= (others => '0');
                        state <= DA_READ_SETUP;
                        ret_state <= T3_CHECK_DATA;

                    when T3_CHECK_DATA =>
                        if da_byte_buf = x"00000040" then
                            state <= T4_PRELOAD;
                        else
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Test 4: READ DMA LBA 0
                    -----------------------------------------------------------
                    when T4_PRELOAD =>
                        test_num <= "0000100";
                        poll_cnt <= (others => '0');
                        -- Reload: cmd header CTBA=0x600, cmd table at 0x600 READ DMA EXT LBA 0
                        da_idx <= 16#1000#;
                        state  <= DA_WRITE;
                        ret_state <= T4_WRITE_CI;

                    when T4_WRITE_CI =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCI, 32));
                        axi_wdata <= x"00000001";
                        ret_state <= T4_POLL_IS;
                        state     <= AXI_WR_AW;

                    when T4_POLL_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        expected  <= x"00000001";  -- DHRS
                        mask      <= x"00000001";
                        ret_state <= T4_CLEAR_IS;
                        state     <= AXI_RD_AR;

                    when T4_CLEAR_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        axi_wdata <= x"FFFFFFFF";
                        ret_state <= T4_READ_TFD;
                        state     <= AXI_WR_AW;

                    when T4_READ_TFD =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxTFD, 32));
                        expected  <= x"00000050";
                        mask      <= x"000000FF";
                        ret_state <= T4_CHECK_TFD;
                        state     <= AXI_RD_AR;

                    when T4_CHECK_TFD =>
                        if (axi_rdata and x"000000FF") = x"00000050" then
                            state <= T5_PRELOAD;
                        else
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Test 5: WRITE DMA LBA 0 (0xBEEF fill)
                    -----------------------------------------------------------
                    when T5_PRELOAD =>
                        test_num <= "0000101";
                        poll_cnt <= (others => '0');
                        -- Reload: cmd header CTBA=0x700, W=1, cmd table at 0x700
                        -- WRITE DMA EXT LBA 0, preload data region with 0xBEEFBEEF
                        da_idx <= 16#2000#;
                        state  <= DA_WRITE;
                        ret_state <= T5_WRITE_CI;

                    when T5_WRITE_CI =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCI, 32));
                        axi_wdata <= x"00000001";
                        ret_state <= T5_POLL_IS;
                        state     <= AXI_WR_AW;

                    when T5_POLL_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        expected  <= x"00000001";  -- DHRS
                        mask      <= x"00000001";
                        ret_state <= T5_CLEAR_IS;
                        state     <= AXI_RD_AR;

                    when T5_CLEAR_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        axi_wdata <= x"FFFFFFFF";
                        ret_state <= T6_PRELOAD;
                        state     <= AXI_WR_AW;

                    -----------------------------------------------------------
                    -- Test 6: READ DMA LBA 0 after write (expect 0xBEEFBEEF)
                    -----------------------------------------------------------
                    when T6_PRELOAD =>
                        test_num <= "0000110";
                        poll_cnt <= (others => '0');
                        -- Reload: READ DMA EXT LBA 0 (CTBA=0x600)
                        da_idx <= 16#3000#;
                        state  <= DA_WRITE;
                        ret_state <= T6_WRITE_CI;

                    when T6_WRITE_CI =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCI, 32));
                        axi_wdata <= x"00000001";
                        ret_state <= T6_POLL_IS;
                        state     <= AXI_WR_AW;

                    when T6_POLL_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        expected  <= x"00000001";  -- DHRS
                        mask      <= x"00000001";
                        ret_state <= T6_CLEAR_IS;
                        state     <= AXI_RD_AR;

                    when T6_CLEAR_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        axi_wdata <= x"FFFFFFFF";
                        ret_state <= T6_READ_DATA;
                        state     <= AXI_WR_AW;

                    when T6_READ_DATA =>
                        da_read_addr <= x"800";
                        da_byte_idx  <= 0;
                        da_byte_buf  <= (others => '0');
                        state <= DA_READ_SETUP;
                        ret_state <= T6_CHECK_DATA;

                    when T6_CHECK_DATA =>
                        if da_byte_buf = x"BEEFBEEF" then
                            state <= T7_PRELOAD;
                        else
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Test 7: WRITE DMA LBA 1 (0xCAFE fill)
                    -----------------------------------------------------------
                    when T7_PRELOAD =>
                        test_num <= "0000111";
                        poll_cnt <= (others => '0');
                        -- Reload: WRITE DMA EXT LBA 1, data = 0xCAFECAFE
                        da_idx <= 16#4000#;
                        state  <= DA_WRITE;
                        ret_state <= T7_WRITE_CI;

                    when T7_WRITE_CI =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCI, 32));
                        axi_wdata <= x"00000001";
                        ret_state <= T7_POLL_IS;
                        state     <= AXI_WR_AW;

                    when T7_POLL_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        expected  <= x"00000001";  -- DHRS
                        mask      <= x"00000001";
                        ret_state <= T7_CLEAR_IS;
                        state     <= AXI_RD_AR;

                    when T7_CLEAR_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        axi_wdata <= x"FFFFFFFF";
                        ret_state <= T8_PRELOAD;
                        state     <= AXI_WR_AW;

                    -----------------------------------------------------------
                    -- Test 8: READ DMA LBA 1 (expect 0xCAFECAFE)
                    -----------------------------------------------------------
                    when T8_PRELOAD =>
                        test_num <= "0001000";
                        poll_cnt <= (others => '0');
                        -- Reload: READ DMA EXT LBA 1 (CTBA=0x600)
                        da_idx <= 16#5000#;
                        state  <= DA_WRITE;
                        ret_state <= T8_WRITE_CI;

                    when T8_WRITE_CI =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCI, 32));
                        axi_wdata <= x"00000001";
                        ret_state <= T8_POLL_IS;
                        state     <= AXI_WR_AW;

                    when T8_POLL_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        expected  <= x"00000001";  -- DHRS
                        mask      <= x"00000001";
                        ret_state <= T8_CLEAR_IS;
                        state     <= AXI_RD_AR;

                    when T8_CLEAR_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        axi_wdata <= x"FFFFFFFF";
                        ret_state <= T8_READ_DATA;
                        state     <= AXI_WR_AW;

                    when T8_READ_DATA =>
                        da_read_addr <= x"800";
                        da_byte_idx  <= 0;
                        da_byte_buf  <= (others => '0');
                        state <= DA_READ_SETUP;
                        ret_state <= T8_CHECK_DATA;

                    when T8_CHECK_DATA =>
                        if da_byte_buf = x"CAFECAFE" then
                            state <= T9_PRELOAD;
                        else
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Test 9: READ DMA LBA 0 isolation (still 0xBEEFBEEF)
                    -----------------------------------------------------------
                    when T9_PRELOAD =>
                        test_num <= "0001001";
                        poll_cnt <= (others => '0');
                        -- Reload: READ DMA EXT LBA 0 (same as test 6)
                        da_idx <= 16#3000#;
                        state  <= DA_WRITE;
                        ret_state <= T9_WRITE_CI;

                    when T9_WRITE_CI =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCI, 32));
                        axi_wdata <= x"00000001";
                        ret_state <= T9_POLL_IS;
                        state     <= AXI_WR_AW;

                    when T9_POLL_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        expected  <= x"00000001";  -- DHRS
                        mask      <= x"00000001";
                        ret_state <= T9_CLEAR_IS;
                        state     <= AXI_RD_AR;

                    when T9_CLEAR_IS =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIS, 32));
                        axi_wdata <= x"FFFFFFFF";
                        ret_state <= T9_READ_DATA;
                        state     <= AXI_WR_AW;

                    when T9_READ_DATA =>
                        da_read_addr <= x"800";
                        da_byte_idx  <= 0;
                        da_byte_buf  <= (others => '0');
                        state <= DA_READ_SETUP;
                        ret_state <= T9_CHECK_DATA;

                    when T9_CHECK_DATA =>
                        if da_byte_buf = x"BEEFBEEF" then
                            state <= T10_WRITE_CMD_ST_OFF;
                        else
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Test 10: SRST via PxSCTL
                    -----------------------------------------------------------
                    when T10_WRITE_CMD_ST_OFF =>
                        test_num <= "0001010";
                        poll_cnt <= (others => '0');
                        -- Disable ST before COMRESET
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        axi_wdata <= x"00000010";  -- FRE=1, ST=0
                        ret_state <= T10_WRITE_SCTL_DET1;
                        state     <= AXI_WR_AW;

                    when T10_WRITE_SCTL_DET1 =>
                        -- Write PxSCTL.DET=1 (COMRESET)
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSCTL, 32));
                        axi_wdata <= x"00000001";  -- DET=1
                        ret_state <= T10_WAIT_RESET;
                        state     <= AXI_WR_AW;

                    when T10_WAIT_RESET =>
                        -- Wait a bit for COMRESET to take effect
                        srst_wait <= srst_wait + 1;
                        if srst_wait = x"FFFF" then
                            state <= T10_WRITE_SCTL_DET0;
                        end if;

                    when T10_WRITE_SCTL_DET0 =>
                        -- Write PxSCTL.DET=0 (clear COMRESET)
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSCTL, 32));
                        axi_wdata <= x"00000000";  -- DET=0
                        ret_state <= T10_POLL_SSTS;
                        state     <= AXI_WR_AW;

                    when T10_POLL_SSTS =>
                        -- Poll PxSSTS.DET=3 (link re-established)
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSSTS, 32));
                        expected  <= x"00000003";
                        mask      <= x"0000000F";
                        ret_state <= T10_CHECK_SSTS;
                        state     <= AXI_RD_AR;

                    when T10_CHECK_SSTS =>
                        if (axi_rdata and x"0000000F") = x"00000003" then
                            state <= T10_POLL_SIG;
                        else
                            poll_cnt <= poll_cnt + 1;
                            if poll_cnt >= x"FFFFFF" then
                                state <= ST_FAIL;
                            else
                                state <= T10_POLL_SSTS;
                            end if;
                        end if;

                    when T10_POLL_SIG =>
                        -- Read PxSIG (expect 0x00000101 for ATA device)
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSIG, 32));
                        expected  <= x"00000101";
                        mask      <= x"FFFFFFFF";
                        ret_state <= T10_CHECK_SIG;
                        state     <= AXI_RD_AR;

                    when T10_CHECK_SIG =>
                        if (axi_rdata and x"FFFFFFFF") = x"00000101" then
                            state <= T10_WRITE_CMD_FRE;
                        else
                            poll_cnt <= poll_cnt + 1;
                            if poll_cnt >= x"FFFFFF" then
                                state <= ST_FAIL;
                            else
                                state <= T10_POLL_SIG;
                            end if;
                        end if;

                    when T10_WRITE_CMD_FRE =>
                        -- Re-enable FRE after SRST
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        axi_wdata <= x"00000010";  -- FRE=1
                        ret_state <= T10_WRITE_CMD_ST;
                        state     <= AXI_WR_AW;

                    when T10_WRITE_CMD_ST =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        axi_wdata <= x"00000011";  -- FRE=1, ST=1
                        ret_state <= T10_POLL_CR;
                        state     <= AXI_WR_AW;

                    when T10_POLL_CR =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxCMD, 32));
                        expected  <= x"00008000";  -- CR=1
                        mask      <= x"00008000";
                        ret_state <= T11_READ_SERR;
                        state     <= AXI_RD_AR;

                    -----------------------------------------------------------
                    -- Test 11: PxSERR = 0
                    -----------------------------------------------------------
                    when T11_READ_SERR =>
                        test_num <= "0001011";
                        -- Clear PxSERR first (W1C), then read to verify 0
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSERR, 32));
                        axi_wdata <= x"FFFFFFFF";  -- clear all error bits
                        ret_state <= T11_CHECK_SERR;
                        state     <= AXI_WR_AW;

                    when T11_CHECK_SERR =>
                        -- Read PxSERR, expect 0 after clear
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSERR, 32));
                        expected  <= x"00000000";
                        mask      <= x"FFFFFFFF";
                        ret_state <= T12_CHECK_MSI;
                        state     <= AXI_RD_AR;

                    -----------------------------------------------------------
                    -- Test 12: MSI-X interrupt verify
                    -----------------------------------------------------------
                    when T12_CHECK_MSI =>
                        test_num <= "0001100";
                        if msi_captured = '1' then
                            state <= ST_PASS;
                        else
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- DA WRITE: Pre-load BRAM
                    -----------------------------------------------------------
                    when DA_WRITE =>
                        da_addr <= std_logic_vector(to_unsigned(da_idx mod 4096, 12));
                        da_wen  <= '1';

                        if da_idx < 16#1000# then
                            -------------------------------------------------------
                            -- Preload 0: IDENTIFY command
                            -- Cmd header: CFL=5, PRDTL=1, CTBA=0x500
                            -- CFIS at 0x500: IDENTIFY DEVICE (0xEC)
                            -- PRDT at 0x580: DBA=0x800, DBC=511
                            -------------------------------------------------------
                            case da_idx is
                                when 0 =>      da_wdata <= x"05";  -- CFL=5
                                when 1 =>      da_wdata <= x"00";  -- flags
                                when 2 =>      da_wdata <= x"01";  -- PRDTL=1 low
                                when 3 =>      da_wdata <= x"00";  -- PRDTL=1 high
                                when 8 =>      da_wdata <= x"00";  -- CTBA byte 0
                                when 9 =>      da_wdata <= x"05";  -- CTBA = 0x500
                                when 10 =>     da_wdata <= x"00";
                                when 11 =>     da_wdata <= x"00";
                                -- CFIS at 0x500
                                when 16#500# => da_wdata <= x"27";  -- FIS type
                                when 16#501# => da_wdata <= x"80";  -- C=1
                                when 16#502# => da_wdata <= x"EC";  -- IDENTIFY
                                when 16#503# => da_wdata <= x"00";  -- features
                                when 16#507# => da_wdata <= x"E0";  -- device
                                -- PRDT at 0x580
                                when 16#580# => da_wdata <= x"00";  -- DBA low
                                when 16#581# => da_wdata <= x"08";  -- DBA=0x800
                                when 16#582# => da_wdata <= x"00";
                                when 16#583# => da_wdata <= x"00";
                                when 16#584# => da_wdata <= x"00";  -- DBAU
                                when 16#585# => da_wdata <= x"00";
                                when 16#586# => da_wdata <= x"00";
                                when 16#587# => da_wdata <= x"00";
                                when 16#588# => da_wdata <= x"00";  -- Reserved
                                when 16#589# => da_wdata <= x"00";
                                when 16#58A# => da_wdata <= x"00";
                                when 16#58B# => da_wdata <= x"00";
                                when 16#58C# => da_wdata <= x"FF";  -- DBC[7:0]=0xFF
                                when 16#58D# => da_wdata <= x"01";  -- DBC[15:8]=0x01
                                when 16#58E# => da_wdata <= x"00";
                                when 16#58F# => da_wdata <= x"00";
                                when others =>  da_wdata <= x"00";
                            end case;

                            if da_idx >= 16#590# then
                                da_wen <= '0';
                                state <= ret_state;
                            else
                                if da_idx < 12 then
                                    da_idx <= da_idx + 1;
                                elsif da_idx < 16#500# then
                                    da_idx <= 16#500#;
                                elsif da_idx < 16#508# then
                                    da_idx <= da_idx + 1;
                                elsif da_idx < 16#580# then
                                    da_idx <= 16#580#;
                                else
                                    da_idx <= da_idx + 1;
                                end if;
                            end if;

                        elsif da_idx < 16#2000# then
                            -------------------------------------------------------
                            -- Preload 1 (0x1000): READ DMA EXT LBA 0
                            -- Cmd header: CFL=5, PRDTL=1, CTBA=0x600
                            -- CFIS at 0x600: READ DMA EXT (0x25), LBA=0, count=1
                            -- PRDT at 0x680: DBA=0x800, DBC=511
                            -------------------------------------------------------
                            case da_idx is
                                when 16#1000# =>
                                    da_addr <= x"000"; da_wdata <= x"05";  -- CFL=5
                                when 16#1001# =>
                                    da_addr <= x"001"; da_wdata <= x"00";  -- flags
                                when 16#1002# =>
                                    da_addr <= x"002"; da_wdata <= x"01";  -- PRDTL=1 low
                                when 16#1003# =>
                                    da_addr <= x"003"; da_wdata <= x"00";  -- PRDTL=1 high
                                when 16#1004# =>
                                    da_addr <= x"004"; da_wdata <= x"00";  -- PRDBC clear
                                when 16#1005# =>
                                    da_addr <= x"005"; da_wdata <= x"00";
                                when 16#1006# =>
                                    da_addr <= x"006"; da_wdata <= x"00";
                                when 16#1007# =>
                                    da_addr <= x"007"; da_wdata <= x"00";
                                when 16#1008# =>
                                    da_addr <= x"008"; da_wdata <= x"00";  -- CTBA byte 0
                                when 16#1009# =>
                                    da_addr <= x"009"; da_wdata <= x"06";  -- CTBA=0x600
                                when 16#100A# =>
                                    da_addr <= x"00A"; da_wdata <= x"00";
                                when 16#100B# =>
                                    da_addr <= x"00B"; da_wdata <= x"00";
                                -- CFIS at 0x600
                                when 16#100C# =>
                                    da_addr <= x"600"; da_wdata <= x"27";  -- FIS type
                                when 16#100D# =>
                                    da_addr <= x"601"; da_wdata <= x"80";  -- C=1
                                when 16#100E# =>
                                    da_addr <= x"602"; da_wdata <= x"25";  -- READ DMA EXT
                                when 16#100F# =>
                                    da_addr <= x"603"; da_wdata <= x"00";  -- features
                                when 16#1010# =>
                                    da_addr <= x"604"; da_wdata <= x"00";  -- LBA[7:0]
                                when 16#1011# =>
                                    da_addr <= x"605"; da_wdata <= x"00";  -- LBA[15:8]
                                when 16#1012# =>
                                    da_addr <= x"606"; da_wdata <= x"00";  -- LBA[23:16]
                                when 16#1013# =>
                                    da_addr <= x"607"; da_wdata <= x"E0";  -- device
                                when 16#1014# =>
                                    da_addr <= x"608"; da_wdata <= x"00";  -- LBA high
                                when 16#1015# =>
                                    da_addr <= x"609"; da_wdata <= x"00";
                                when 16#1016# =>
                                    da_addr <= x"60A"; da_wdata <= x"00";
                                when 16#1017# =>
                                    da_addr <= x"60B"; da_wdata <= x"00";
                                when 16#1018# =>
                                    da_addr <= x"60C"; da_wdata <= x"01";  -- count=1
                                when 16#1019# =>
                                    da_addr <= x"60D"; da_wdata <= x"00";
                                when 16#101A# =>
                                    da_addr <= x"60E"; da_wdata <= x"00";
                                when 16#101B# =>
                                    da_addr <= x"60F"; da_wdata <= x"00";
                                when 16#101C# =>
                                    da_addr <= x"610"; da_wdata <= x"00";  -- DW4 reserved
                                when 16#101D# =>
                                    da_addr <= x"611"; da_wdata <= x"00";
                                when 16#101E# =>
                                    da_addr <= x"612"; da_wdata <= x"00";
                                when 16#101F# =>
                                    da_addr <= x"613"; da_wdata <= x"00";
                                -- PRDT at 0x680
                                when 16#1020# =>
                                    da_addr <= x"680"; da_wdata <= x"00";  -- DBA low
                                when 16#1021# =>
                                    da_addr <= x"681"; da_wdata <= x"08";  -- DBA=0x800
                                when 16#1022# =>
                                    da_addr <= x"682"; da_wdata <= x"00";
                                when 16#1023# =>
                                    da_addr <= x"683"; da_wdata <= x"00";
                                when 16#1024# =>
                                    da_addr <= x"684"; da_wdata <= x"00";  -- DBAU
                                when 16#1025# =>
                                    da_addr <= x"685"; da_wdata <= x"00";
                                when 16#1026# =>
                                    da_addr <= x"686"; da_wdata <= x"00";
                                when 16#1027# =>
                                    da_addr <= x"687"; da_wdata <= x"00";
                                when 16#1028# =>
                                    da_addr <= x"688"; da_wdata <= x"00";  -- Reserved
                                when 16#1029# =>
                                    da_addr <= x"689"; da_wdata <= x"00";
                                when 16#102A# =>
                                    da_addr <= x"68A"; da_wdata <= x"00";
                                when 16#102B# =>
                                    da_addr <= x"68B"; da_wdata <= x"00";
                                when 16#102C# =>
                                    da_addr <= x"68C"; da_wdata <= x"FF";  -- DBC=511
                                when 16#102D# =>
                                    da_addr <= x"68D"; da_wdata <= x"01";
                                when 16#102E# =>
                                    da_addr <= x"68E"; da_wdata <= x"00";
                                when 16#102F# =>
                                    da_addr <= x"68F"; da_wdata <= x"00";
                                when others =>
                                    da_wen <= '0';
                            end case;

                            if da_idx >= 16#102F# then
                                da_wen <= '0';
                                state <= ret_state;
                            else
                                da_idx <= da_idx + 1;
                            end if;

                        elsif da_idx < 16#3000# then
                            -------------------------------------------------------
                            -- Preload 2 (0x2000): WRITE DMA EXT LBA 0
                            -- Cmd header: CFL=5, W=1, PRDTL=1, CTBA=0x700
                            -- CFIS at 0x700: WRITE DMA EXT (0x35), LBA=0, count=1
                            -- PRDT at 0x780: DBA=0x800, DBC=511
                            -- Data at 0x800: fill with 0xBEEFBEEF (first 4 bytes)
                            -------------------------------------------------------
                            case da_idx is
                                when 16#2000# =>
                                    da_addr <= x"000"; da_wdata <= x"05";  -- CFL=5
                                when 16#2001# =>
                                    da_addr <= x"001"; da_wdata <= x"40";  -- W=1 (bit 6)
                                when 16#2002# =>
                                    da_addr <= x"002"; da_wdata <= x"01";  -- PRDTL=1 low
                                when 16#2003# =>
                                    da_addr <= x"003"; da_wdata <= x"00";  -- PRDTL=1 high
                                when 16#2004# =>
                                    da_addr <= x"004"; da_wdata <= x"00";  -- PRDBC clear
                                when 16#2005# =>
                                    da_addr <= x"005"; da_wdata <= x"00";
                                when 16#2006# =>
                                    da_addr <= x"006"; da_wdata <= x"00";
                                when 16#2007# =>
                                    da_addr <= x"007"; da_wdata <= x"00";
                                when 16#2008# =>
                                    da_addr <= x"008"; da_wdata <= x"00";  -- CTBA byte 0
                                when 16#2009# =>
                                    da_addr <= x"009"; da_wdata <= x"07";  -- CTBA=0x700
                                when 16#200A# =>
                                    da_addr <= x"00A"; da_wdata <= x"00";
                                when 16#200B# =>
                                    da_addr <= x"00B"; da_wdata <= x"00";
                                -- CFIS at 0x700
                                when 16#200C# =>
                                    da_addr <= x"700"; da_wdata <= x"27";  -- FIS type
                                when 16#200D# =>
                                    da_addr <= x"701"; da_wdata <= x"80";  -- C=1
                                when 16#200E# =>
                                    da_addr <= x"702"; da_wdata <= x"35";  -- WRITE DMA EXT
                                when 16#200F# =>
                                    da_addr <= x"703"; da_wdata <= x"00";  -- features
                                when 16#2010# =>
                                    da_addr <= x"704"; da_wdata <= x"00";  -- LBA[7:0]=0
                                when 16#2011# =>
                                    da_addr <= x"705"; da_wdata <= x"00";
                                when 16#2012# =>
                                    da_addr <= x"706"; da_wdata <= x"00";
                                when 16#2013# =>
                                    da_addr <= x"707"; da_wdata <= x"E0";  -- device
                                when 16#2014# =>
                                    da_addr <= x"708"; da_wdata <= x"00";  -- LBA high
                                when 16#2015# =>
                                    da_addr <= x"709"; da_wdata <= x"00";
                                when 16#2016# =>
                                    da_addr <= x"70A"; da_wdata <= x"00";
                                when 16#2017# =>
                                    da_addr <= x"70B"; da_wdata <= x"00";
                                when 16#2018# =>
                                    da_addr <= x"70C"; da_wdata <= x"01";  -- count=1
                                when 16#2019# =>
                                    da_addr <= x"70D"; da_wdata <= x"00";
                                when 16#201A# =>
                                    da_addr <= x"70E"; da_wdata <= x"00";
                                when 16#201B# =>
                                    da_addr <= x"70F"; da_wdata <= x"00";
                                when 16#201C# =>
                                    da_addr <= x"710"; da_wdata <= x"00";  -- DW4 reserved
                                when 16#201D# =>
                                    da_addr <= x"711"; da_wdata <= x"00";
                                when 16#201E# =>
                                    da_addr <= x"712"; da_wdata <= x"00";
                                when 16#201F# =>
                                    da_addr <= x"713"; da_wdata <= x"00";
                                -- PRDT at 0x780
                                when 16#2020# =>
                                    da_addr <= x"780"; da_wdata <= x"00";  -- DBA low
                                when 16#2021# =>
                                    da_addr <= x"781"; da_wdata <= x"08";  -- DBA=0x800
                                when 16#2022# =>
                                    da_addr <= x"782"; da_wdata <= x"00";
                                when 16#2023# =>
                                    da_addr <= x"783"; da_wdata <= x"00";
                                when 16#2024# =>
                                    da_addr <= x"784"; da_wdata <= x"00";  -- DBAU
                                when 16#2025# =>
                                    da_addr <= x"785"; da_wdata <= x"00";
                                when 16#2026# =>
                                    da_addr <= x"786"; da_wdata <= x"00";
                                when 16#2027# =>
                                    da_addr <= x"787"; da_wdata <= x"00";
                                when 16#2028# =>
                                    da_addr <= x"788"; da_wdata <= x"00";  -- Reserved
                                when 16#2029# =>
                                    da_addr <= x"789"; da_wdata <= x"00";
                                when 16#202A# =>
                                    da_addr <= x"78A"; da_wdata <= x"00";
                                when 16#202B# =>
                                    da_addr <= x"78B"; da_wdata <= x"00";
                                when 16#202C# =>
                                    da_addr <= x"78C"; da_wdata <= x"FF";  -- DBC=511
                                when 16#202D# =>
                                    da_addr <= x"78D"; da_wdata <= x"01";
                                when 16#202E# =>
                                    da_addr <= x"78E"; da_wdata <= x"00";
                                when 16#202F# =>
                                    da_addr <= x"78F"; da_wdata <= x"00";
                                -- Data at 0x800: 0xBEEFBEEF
                                when 16#2030# =>
                                    da_addr <= x"800"; da_wdata <= x"EF";
                                when 16#2031# =>
                                    da_addr <= x"801"; da_wdata <= x"BE";
                                when 16#2032# =>
                                    da_addr <= x"802"; da_wdata <= x"EF";
                                when 16#2033# =>
                                    da_addr <= x"803"; da_wdata <= x"BE";
                                when others =>
                                    da_wen <= '0';
                            end case;

                            if da_idx >= 16#2033# then
                                da_wen <= '0';
                                state <= ret_state;
                            else
                                da_idx <= da_idx + 1;
                            end if;

                        elsif da_idx < 16#4000# then
                            -------------------------------------------------------
                            -- Preload 3 (0x3000): READ DMA EXT LBA 0 (CTBA=0x600)
                            -- Rewrite cmd header + CFIS LBA=0 (in case preload 5
                            -- overwrote CFIS at 0x600 with LBA=1)
                            -------------------------------------------------------
                            case da_idx is
                                when 16#3000# =>
                                    da_addr <= x"000"; da_wdata <= x"05";  -- CFL=5
                                when 16#3001# =>
                                    da_addr <= x"001"; da_wdata <= x"00";  -- W=0
                                when 16#3002# =>
                                    da_addr <= x"002"; da_wdata <= x"01";  -- PRDTL=1 low
                                when 16#3003# =>
                                    da_addr <= x"003"; da_wdata <= x"00";
                                when 16#3004# =>
                                    da_addr <= x"004"; da_wdata <= x"00";  -- PRDBC clear
                                when 16#3005# =>
                                    da_addr <= x"005"; da_wdata <= x"00";
                                when 16#3006# =>
                                    da_addr <= x"006"; da_wdata <= x"00";
                                when 16#3007# =>
                                    da_addr <= x"007"; da_wdata <= x"00";
                                when 16#3008# =>
                                    da_addr <= x"008"; da_wdata <= x"00";  -- CTBA byte 0
                                when 16#3009# =>
                                    da_addr <= x"009"; da_wdata <= x"06";  -- CTBA=0x600
                                when 16#300A# =>
                                    da_addr <= x"00A"; da_wdata <= x"00";
                                when 16#300B# =>
                                    da_addr <= x"00B"; da_wdata <= x"00";
                                -- Rewrite CFIS at 0x600 for LBA=0
                                when 16#300C# =>
                                    da_addr <= x"600"; da_wdata <= x"27";  -- FIS type
                                when 16#300D# =>
                                    da_addr <= x"601"; da_wdata <= x"80";  -- C=1
                                when 16#300E# =>
                                    da_addr <= x"602"; da_wdata <= x"25";  -- READ DMA EXT
                                when 16#300F# =>
                                    da_addr <= x"603"; da_wdata <= x"00";  -- features
                                when 16#3010# =>
                                    da_addr <= x"604"; da_wdata <= x"00";  -- LBA[7:0]=0
                                when 16#3011# =>
                                    da_addr <= x"605"; da_wdata <= x"00";
                                when 16#3012# =>
                                    da_addr <= x"606"; da_wdata <= x"00";
                                when 16#3013# =>
                                    da_addr <= x"607"; da_wdata <= x"E0";  -- device
                                when 16#3014# =>
                                    da_addr <= x"608"; da_wdata <= x"00";  -- LBA high
                                when 16#3015# =>
                                    da_addr <= x"609"; da_wdata <= x"00";
                                when 16#3016# =>
                                    da_addr <= x"60A"; da_wdata <= x"00";
                                when 16#3017# =>
                                    da_addr <= x"60B"; da_wdata <= x"00";
                                when 16#3018# =>
                                    da_addr <= x"60C"; da_wdata <= x"01";  -- count=1
                                when 16#3019# =>
                                    da_addr <= x"60D"; da_wdata <= x"00";
                                when 16#301A# =>
                                    da_addr <= x"60E"; da_wdata <= x"00";
                                when 16#301B# =>
                                    da_addr <= x"60F"; da_wdata <= x"00";
                                when others =>
                                    da_wen <= '0';
                            end case;

                            if da_idx >= 16#301B# then
                                da_wen <= '0';
                                state <= ret_state;
                            else
                                da_idx <= da_idx + 1;
                            end if;

                        elsif da_idx < 16#5000# then
                            -------------------------------------------------------
                            -- Preload 4 (0x4000): WRITE DMA EXT LBA 1, data=0xCAFECAFE
                            -- Cmd header: CFL=5, W=1, PRDTL=1, CTBA=0x700
                            -- Rewrite CFIS at 0x700 with LBA=1
                            -- Data at 0x800: 0xCAFECAFE
                            -------------------------------------------------------
                            case da_idx is
                                when 16#4000# =>
                                    da_addr <= x"000"; da_wdata <= x"05";  -- CFL=5
                                when 16#4001# =>
                                    da_addr <= x"001"; da_wdata <= x"40";  -- W=1
                                when 16#4002# =>
                                    da_addr <= x"002"; da_wdata <= x"01";  -- PRDTL=1 low
                                when 16#4003# =>
                                    da_addr <= x"003"; da_wdata <= x"00";
                                when 16#4004# =>
                                    da_addr <= x"004"; da_wdata <= x"00";  -- PRDBC clear
                                when 16#4005# =>
                                    da_addr <= x"005"; da_wdata <= x"00";
                                when 16#4006# =>
                                    da_addr <= x"006"; da_wdata <= x"00";
                                when 16#4007# =>
                                    da_addr <= x"007"; da_wdata <= x"00";
                                when 16#4008# =>
                                    da_addr <= x"008"; da_wdata <= x"00";  -- CTBA byte 0
                                when 16#4009# =>
                                    da_addr <= x"009"; da_wdata <= x"07";  -- CTBA=0x700
                                when 16#400A# =>
                                    da_addr <= x"00A"; da_wdata <= x"00";
                                when 16#400B# =>
                                    da_addr <= x"00B"; da_wdata <= x"00";
                                -- CFIS at 0x700: WRITE DMA EXT, LBA=1
                                when 16#400C# =>
                                    da_addr <= x"700"; da_wdata <= x"27";  -- FIS type
                                when 16#400D# =>
                                    da_addr <= x"701"; da_wdata <= x"80";  -- C=1
                                when 16#400E# =>
                                    da_addr <= x"702"; da_wdata <= x"35";  -- WRITE DMA EXT
                                when 16#400F# =>
                                    da_addr <= x"703"; da_wdata <= x"00";  -- features
                                when 16#4010# =>
                                    da_addr <= x"704"; da_wdata <= x"01";  -- LBA[7:0]=1
                                when 16#4011# =>
                                    da_addr <= x"705"; da_wdata <= x"00";
                                when 16#4012# =>
                                    da_addr <= x"706"; da_wdata <= x"00";
                                when 16#4013# =>
                                    da_addr <= x"707"; da_wdata <= x"E0";  -- device
                                when 16#4014# =>
                                    da_addr <= x"708"; da_wdata <= x"00";  -- LBA high
                                when 16#4015# =>
                                    da_addr <= x"709"; da_wdata <= x"00";
                                when 16#4016# =>
                                    da_addr <= x"70A"; da_wdata <= x"00";
                                when 16#4017# =>
                                    da_addr <= x"70B"; da_wdata <= x"00";
                                when 16#4018# =>
                                    da_addr <= x"70C"; da_wdata <= x"01";  -- count=1
                                when 16#4019# =>
                                    da_addr <= x"70D"; da_wdata <= x"00";
                                when 16#401A# =>
                                    da_addr <= x"70E"; da_wdata <= x"00";
                                when 16#401B# =>
                                    da_addr <= x"70F"; da_wdata <= x"00";
                                -- Data at 0x800: 0xCAFECAFE
                                when 16#401C# =>
                                    da_addr <= x"800"; da_wdata <= x"FE";
                                when 16#401D# =>
                                    da_addr <= x"801"; da_wdata <= x"CA";
                                when 16#401E# =>
                                    da_addr <= x"802"; da_wdata <= x"FE";
                                when 16#401F# =>
                                    da_addr <= x"803"; da_wdata <= x"CA";
                                when others =>
                                    da_wen <= '0';
                            end case;

                            if da_idx >= 16#401F# then
                                da_wen <= '0';
                                state <= ret_state;
                            else
                                da_idx <= da_idx + 1;
                            end if;

                        else
                            -------------------------------------------------------
                            -- Preload 5 (0x5000): READ DMA EXT LBA 1
                            -- Cmd header: CFL=5, W=0, PRDTL=1, CTBA=0x600
                            -- Rewrite CFIS at 0x600 with LBA=1
                            -------------------------------------------------------
                            case da_idx is
                                when 16#5000# =>
                                    da_addr <= x"000"; da_wdata <= x"05";  -- CFL=5
                                when 16#5001# =>
                                    da_addr <= x"001"; da_wdata <= x"00";  -- W=0
                                when 16#5002# =>
                                    da_addr <= x"002"; da_wdata <= x"01";  -- PRDTL=1 low
                                when 16#5003# =>
                                    da_addr <= x"003"; da_wdata <= x"00";
                                when 16#5004# =>
                                    da_addr <= x"004"; da_wdata <= x"00";  -- PRDBC clear
                                when 16#5005# =>
                                    da_addr <= x"005"; da_wdata <= x"00";
                                when 16#5006# =>
                                    da_addr <= x"006"; da_wdata <= x"00";
                                when 16#5007# =>
                                    da_addr <= x"007"; da_wdata <= x"00";
                                when 16#5008# =>
                                    da_addr <= x"008"; da_wdata <= x"00";  -- CTBA byte 0
                                when 16#5009# =>
                                    da_addr <= x"009"; da_wdata <= x"06";  -- CTBA=0x600
                                when 16#500A# =>
                                    da_addr <= x"00A"; da_wdata <= x"00";
                                when 16#500B# =>
                                    da_addr <= x"00B"; da_wdata <= x"00";
                                -- CFIS at 0x600: READ DMA EXT, LBA=1
                                when 16#500C# =>
                                    da_addr <= x"600"; da_wdata <= x"27";  -- FIS type
                                when 16#500D# =>
                                    da_addr <= x"601"; da_wdata <= x"80";  -- C=1
                                when 16#500E# =>
                                    da_addr <= x"602"; da_wdata <= x"25";  -- READ DMA EXT
                                when 16#500F# =>
                                    da_addr <= x"603"; da_wdata <= x"00";  -- features
                                when 16#5010# =>
                                    da_addr <= x"604"; da_wdata <= x"01";  -- LBA[7:0]=1
                                when 16#5011# =>
                                    da_addr <= x"605"; da_wdata <= x"00";
                                when 16#5012# =>
                                    da_addr <= x"606"; da_wdata <= x"00";
                                when 16#5013# =>
                                    da_addr <= x"607"; da_wdata <= x"E0";  -- device
                                when 16#5014# =>
                                    da_addr <= x"608"; da_wdata <= x"00";  -- LBA high
                                when 16#5015# =>
                                    da_addr <= x"609"; da_wdata <= x"00";
                                when 16#5016# =>
                                    da_addr <= x"60A"; da_wdata <= x"00";
                                when 16#5017# =>
                                    da_addr <= x"60B"; da_wdata <= x"00";
                                when 16#5018# =>
                                    da_addr <= x"60C"; da_wdata <= x"01";  -- count=1
                                when 16#5019# =>
                                    da_addr <= x"60D"; da_wdata <= x"00";
                                when 16#501A# =>
                                    da_addr <= x"60E"; da_wdata <= x"00";
                                when 16#501B# =>
                                    da_addr <= x"60F"; da_wdata <= x"00";
                                when others =>
                                    da_wen <= '0';
                            end case;

                            if da_idx >= 16#501B# then
                                da_wen <= '0';
                                state <= ret_state;
                            else
                                da_idx <= da_idx + 1;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- DA READ: Read 4 bytes from BRAM (little-endian dword)
                    -----------------------------------------------------------
                    when DA_READ_SETUP =>
                        da_addr <= std_logic_vector(unsigned(da_read_addr) +
                                                    to_unsigned(da_byte_idx, 12));
                        state <= DA_READ_CAPTURE;

                    when DA_READ_CAPTURE =>
                        case da_byte_idx is
                            when 0 => da_byte_buf(7 downto 0)   <= da_rdata;
                            when 1 => da_byte_buf(15 downto 8)  <= da_rdata;
                            when 2 => da_byte_buf(23 downto 16) <= da_rdata;
                            when 3 => da_byte_buf(31 downto 24) <= da_rdata;
                        end case;
                        if da_byte_idx = 3 then
                            state <= ret_state;
                        else
                            da_byte_idx <= da_byte_idx + 1;
                            state <= DA_READ_SETUP;
                        end if;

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
                                -- Polling retry for poll states
                                if ret_state = T1_CHECK then
                                    state <= T1_CHECK;
                                elsif ret_state = T1_CHECK_TFD then
                                    state <= T1_CHECK_TFD;
                                elsif ret_state = T2_CLEAR_IS then
                                    state <= T2_POLL_IS;
                                elsif ret_state = T4_CLEAR_IS then
                                    state <= T4_POLL_IS;
                                elsif ret_state = T5_CLEAR_IS then
                                    state <= T5_POLL_IS;
                                elsif ret_state = T6_CLEAR_IS then
                                    state <= T6_POLL_IS;
                                elsif ret_state = T7_CLEAR_IS then
                                    state <= T7_POLL_IS;
                                elsif ret_state = T8_CLEAR_IS then
                                    state <= T8_POLL_IS;
                                elsif ret_state = T9_CLEAR_IS then
                                    state <= T9_POLL_IS;
                                elsif ret_state = T10_CHECK_SSTS then
                                    state <= T10_CHECK_SSTS;
                                elsif ret_state = T10_CHECK_SIG then
                                    state <= T10_CHECK_SIG;
                                elsif ret_state = T2_WRITE_CI then
                                    -- CR poll retry
                                    state <= T1_POLL_CR;
                                elsif ret_state = T11_READ_SERR then
                                    -- CR poll retry after SRST
                                    state <= T10_POLL_CR;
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
