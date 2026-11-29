-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_regs_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: AHCI Register Smoke (Phase 3)
--
-- DUT: ahci_top (G_NUM_PORTS=1)
-- SATA port inputs tied low (no device)
-- Test FSM drives AXI4-Lite reads/writes
--
-- Tests (6):
--   1: Read CAP (0x000) = AHCI_CAP_VALUE
--   2: Read VS  (0x010) = 0x00010301
--   3: Read PI  (0x00C) = 0x0000000F (hardcoded, fix later)
--   4: Write GHC.IE=1, read back (0x004) bit 1 set
--   5: Read PxSSTS (0x128) DET=0 (no device)
--   6: Write PxIE, read back (0x114) match
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.axi4lite_pkg.all;
use work.axi4_pkg.all;
use work.sata_pkg.all;

entity ahci_regs_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity ahci_regs_test;

architecture rtl of ahci_regs_test is

    -- Reset
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- AXI4-Lite to ahci_top
    signal s_axi_in  : axi4lite_slave_in_t  := AXIL_SLAVE_IN_INIT;
    signal s_axi_out : axi4lite_slave_out_t;

    -- PCIe config (unused but required)
    signal cfg_rdata : std_logic_vector(31 downto 0);

    -- DMA AXI4 (tie off)
    signal m_axi_awready_s : std_logic := '0';
    signal m_axi_wready_s  : std_logic := '0';
    signal m_axi_bvalid_s  : std_logic := '0';
    signal m_axi_arready_s : std_logic := '0';
    signal m_axi_rvalid_s  : std_logic := '0';

    -- MSI-X (tie off)
    signal msi_axi_out : axi4lite_master_out_t;
    signal msi_axi_in  : axi4lite_master_in_t := AXIL_MASTER_IN_INIT;

    -- Test FSM
    type state_t is (
        ST_RESET_WAIT,
        -- AXI read: AR phase, R phase
        AXI_RD_AR, AXI_RD_R,
        -- AXI write: AW+W phase, B phase
        AXI_WR_AW, AXI_WR_B,
        -- Test sequence
        T1_READ_CAP, T1_CHECK,
        T2_READ_VS,  T2_CHECK,
        T3_READ_PI,  T3_CHECK,
        T4_WRITE_GHC, T4_READ_GHC, T4_CHECK,
        T5_READ_SSTS, T5_CHECK,
        T6_WRITE_IE, T6_READ_IE, T6_CHECK,
        ST_PASS, ST_FAIL
    );
    signal state    : state_t := ST_RESET_WAIT;
    signal ret_state: state_t := ST_PASS;

    signal rst_wait : unsigned(7 downto 0) := (others => '0');
    signal test_num : unsigned(6 downto 0) := (others => '0');

    -- AXI transaction registers
    signal axi_addr  : std_logic_vector(31 downto 0) := (others => '0');
    signal axi_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal axi_rdata : std_logic_vector(31 downto 0) := (others => '0');

    -- Expected value for check
    signal expected  : std_logic_vector(31 downto 0) := (others => '0');
    signal mask      : std_logic_vector(31 downto 0) := (others => '1');

    -- Watchdog
    constant WDOG_MAX : natural := 1_440_000_000 - 1;
    signal wdog_cnt   : natural range 0 to WDOG_MAX := 0;

    -- Heartbeat / Knight rider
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
    -- DUT: ahci_top (G_NUM_PORTS=1)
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
            cfg_rdata       => cfg_rdata,
            cfg_ren         => '0',
            s_axi_in        => s_axi_in,
            s_axi_out       => s_axi_out,
            -- DMA master (tied off)
            m_axi_awvalid   => open,
            m_axi_awaddr    => open,
            m_axi_awlen     => open,
            m_axi_awsize    => open,
            m_axi_awburst   => open,
            m_axi_awready   => '0',
            m_axi_wvalid    => open,
            m_axi_wdata     => open,
            m_axi_wstrb     => open,
            m_axi_wlast     => open,
            m_axi_wready    => '0',
            m_axi_bvalid    => '0',
            m_axi_bresp     => "00",
            m_axi_bready    => open,
            m_axi_arvalid   => open,
            m_axi_araddr    => open,
            m_axi_arlen     => open,
            m_axi_arsize    => open,
            m_axi_arburst   => open,
            m_axi_arready   => '0',
            m_axi_rvalid    => '0',
            m_axi_rdata     => (others => '0'),
            m_axi_rresp     => "00",
            m_axi_rlast     => '0',
            m_axi_rready    => open,
            -- MSI-X
            msi_axi_out     => msi_axi_out,
            msi_axi_in      => msi_axi_in,
            -- SATA port 0 (tied off — no device)
            sata0_tx_data   => open,
            sata0_tx_charisk=> open,
            sata0_tx_valid  => open,
            sata0_rx_data   => (others => '0'),
            sata0_rx_charisk=> (others => '0'),
            sata0_rx_valid  => '0',
            sata0_oob_tx_comreset => open,
            sata0_oob_tx_comwake  => open,
            sata0_oob_rx_cominit  => '0',
            sata0_oob_rx_comwake  => '0',
            -- SATA ports 1-3 (unused)
            sata1_tx_data   => open,
            sata1_tx_charisk=> open,
            sata1_tx_valid  => open,
            sata1_rx_data   => (others => '0'),
            sata1_rx_charisk=> (others => '0'),
            sata1_rx_valid  => '0',
            sata1_oob_tx_comreset => open,
            sata1_oob_tx_comwake  => open,
            sata1_oob_rx_cominit  => '0',
            sata1_oob_rx_comwake  => '0',
            sata2_tx_data   => open,
            sata2_tx_charisk=> open,
            sata2_tx_valid  => open,
            sata2_rx_data   => (others => '0'),
            sata2_rx_charisk=> (others => '0'),
            sata2_rx_valid  => '0',
            sata2_oob_tx_comreset => open,
            sata2_oob_tx_comwake  => open,
            sata2_oob_rx_cominit  => '0',
            sata2_oob_rx_comwake  => '0',
            sata3_tx_data   => open,
            sata3_tx_charisk=> open,
            sata3_tx_valid  => open,
            sata3_rx_data   => (others => '0'),
            sata3_rx_charisk=> (others => '0'),
            sata3_rx_valid  => '0',
            sata3_oob_tx_comreset => open,
            sata3_oob_tx_comwake  => open,
            sata3_oob_rx_cominit  => '0',
            sata3_oob_rx_comwake  => '0',
            -- EM LEDs
            em_led_activity => open,
            em_led_locate   => open,
            em_led_fault    => open
        );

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
    -- Test FSM (with AXI read/write subroutines)
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                state     <= ST_RESET_WAIT;
                rst_wait  <= (others => '0');
                test_num  <= (others => '0');
                s_axi_in  <= AXIL_SLAVE_IN_INIT;
            elsif wdog_cnt >= WDOG_MAX then
                state <= ST_FAIL;
            else
                case state is
                    when ST_RESET_WAIT =>
                        if rst_wait = x"FF" then
                            test_num <= "0000001";
                            state <= T1_READ_CAP;
                        else
                            rst_wait <= rst_wait + 1;
                        end if;

                    -----------------------------------------------------------
                    -- Test 1: Read CAP
                    -----------------------------------------------------------
                    when T1_READ_CAP =>
                        axi_addr  <= std_logic_vector(to_unsigned(AHCI_GHC_CAP, 32));
                        expected  <= AHCI_CAP_VALUE;
                        mask      <= (others => '1');
                        ret_state <= T2_READ_VS;
                        state     <= AXI_RD_AR;

                    when T1_CHECK =>
                        null;  -- handled by AXI_RD_R -> ret_state

                    -----------------------------------------------------------
                    -- Test 2: Read VS
                    -----------------------------------------------------------
                    when T2_READ_VS =>
                        test_num  <= "0000010";
                        axi_addr  <= std_logic_vector(to_unsigned(AHCI_GHC_VS, 32));
                        expected  <= AHCI_VERSION;
                        mask      <= (others => '1');
                        ret_state <= T3_READ_PI;
                        state     <= AXI_RD_AR;

                    when T2_CHECK =>
                        null;

                    -----------------------------------------------------------
                    -- Test 3: Read PI
                    -----------------------------------------------------------
                    when T3_READ_PI =>
                        test_num  <= "0000011";
                        axi_addr  <= std_logic_vector(to_unsigned(AHCI_GHC_PI, 32));
                        expected  <= AHCI_PI_VALUE;
                        mask      <= (others => '1');
                        ret_state <= T4_WRITE_GHC;
                        state     <= AXI_RD_AR;

                    when T3_CHECK =>
                        null;

                    -----------------------------------------------------------
                    -- Test 4: Write GHC.IE=1, read back
                    -----------------------------------------------------------
                    when T4_WRITE_GHC =>
                        test_num  <= "0000100";
                        axi_addr  <= std_logic_vector(to_unsigned(AHCI_GHC_GHC, 32));
                        axi_wdata <= x"80000002";  -- AE=1 (RO), IE=1
                        ret_state <= T4_READ_GHC;
                        state     <= AXI_WR_AW;

                    when T4_READ_GHC =>
                        axi_addr  <= std_logic_vector(to_unsigned(AHCI_GHC_GHC, 32));
                        expected  <= x"80000002";  -- AE + IE
                        mask      <= x"80000002";
                        ret_state <= T5_READ_SSTS;
                        state     <= AXI_RD_AR;

                    when T4_CHECK =>
                        null;

                    -----------------------------------------------------------
                    -- Test 5: Read PxSSTS (no device -> DET=0)
                    -----------------------------------------------------------
                    when T5_READ_SSTS =>
                        test_num  <= "0000101";
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxSSTS, 32));
                        expected  <= (others => '0');
                        mask      <= x"0000000F";  -- Only check DET field
                        ret_state <= T6_WRITE_IE;
                        state     <= AXI_RD_AR;

                    when T5_CHECK =>
                        null;

                    -----------------------------------------------------------
                    -- Test 6: Write PxIE, read back
                    -----------------------------------------------------------
                    when T6_WRITE_IE =>
                        test_num  <= "0000110";
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIE, 32));
                        axi_wdata <= x"7DC0007F";  -- Various IE bits
                        ret_state <= T6_READ_IE;
                        state     <= AXI_WR_AW;

                    when T6_READ_IE =>
                        axi_addr  <= std_logic_vector(to_unsigned(
                            AHCI_PORT_BASE + AHCI_PxIE, 32));
                        expected  <= x"7DC0007F";
                        mask      <= x"7DC000FF";
                        ret_state <= ST_PASS;
                        state     <= AXI_RD_AR;

                    when T6_CHECK =>
                        null;

                    -----------------------------------------------------------
                    -- AXI Read subroutine: AR phase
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
                            -- Check result
                            if (s_axi_out.rdata and mask) = (expected and mask) then
                                state <= ret_state;
                            else
                                state <= ST_FAIL;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- AXI Write subroutine: AW+W phase, B phase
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

                    -----------------------------------------------------------
                    -- Result states
                    -----------------------------------------------------------
                    when ST_PASS =>
                        null;

                    when ST_FAIL =>
                        null;

                    when others =>
                        state <= ST_FAIL;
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
