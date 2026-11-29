-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_oob_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: SATA OOB + Link Up (Phase 1)
--
-- DUT: sata_phy_if (standalone, no AHCI)
-- Mock: sata_fpga_oob_resp
--
-- Tests (2):
--   1: Assert phy_reset, then phy_enable=1 -> OOB completes, link_up='1'
--   2: After link up, verify ALIGN exchange stable for 1000 cycles
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS
-- Watchdog: 60s at 24 MHz

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity sata_oob_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity sata_oob_test;

architecture rtl of sata_oob_test is

    -- Reset synchronizer
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- DUT signals
    signal phy_reset    : std_logic := '1';
    signal phy_enable   : std_logic := '0';
    signal phy_ready    : std_logic;
    signal link_up      : std_logic;
    signal oob_complete : std_logic;
    signal oob_error    : std_logic;
    signal oob_state    : oob_state_t;

    -- DUT <-> mock PHY interface
    signal ext_tx_data    : std_logic_vector(31 downto 0);
    signal ext_tx_charisk : std_logic_vector(3 downto 0);
    signal ext_tx_valid   : std_logic;
    signal ext_rx_data    : std_logic_vector(31 downto 0);
    signal ext_rx_charisk : std_logic_vector(3 downto 0);
    signal ext_rx_valid   : std_logic;

    -- OOB sideband
    signal oob_tx_comreset : std_logic;
    signal oob_tx_comwake  : std_logic;
    signal oob_rx_cominit  : std_logic;
    signal oob_rx_comwake  : std_logic;

    -- Link layer TX (stub — no link layer in Phase 1)
    signal tx_data      : std_logic_vector(31 downto 0) := SATA_PRIM_SYNC;
    signal tx_primitive : std_logic := '1';
    signal tx_valid     : std_logic := '0';
    signal tx_ready     : std_logic;

    -- Test FSM
    type state_t is (
        ST_RESET_WAIT,
        ST_PHY_ENABLE,
        ST_PHY_DEASSERT_RST,
        ST_WAIT_LINKUP,
        ST_ALIGN_STABLE,
        ST_PASS, ST_FAIL
    );
    signal state : state_t := ST_RESET_WAIT;

    signal rst_wait  : unsigned(7 downto 0) := (others => '0');
    signal test_num  : unsigned(6 downto 0) := (others => '0');
    signal stable_cnt: unsigned(11 downto 0) := (others => '0');

    -- Watchdog (60s at 24 MHz)
    constant WDOG_MAX : natural := 1_440_000_000 - 1;
    signal wdog_cnt   : natural range 0 to WDOG_MAX := 0;

    -- Heartbeat
    signal hb_cnt : unsigned(24 downto 0) := (others => '0');

    -- Knight rider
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
    -- DUT: sata_phy_if
    ---------------------------------------------------------------------------
    u_phy : entity work.sata_phy_if
        port map (
            clk             => sys_clk,
            rst             => rst,
            phy_reset       => phy_reset,
            phy_enable      => phy_enable,
            phy_ready       => phy_ready,
            link_up         => link_up,
            oob_complete    => oob_complete,
            speed_neg       => open,
            oob_state       => oob_state,
            oob_error       => oob_error,
            tx_data         => tx_data,
            tx_primitive    => tx_primitive,
            tx_valid        => tx_valid,
            tx_ready        => tx_ready,
            rx_data         => open,
            rx_primitive    => open,
            rx_valid        => open,
            rx_align        => open,
            ext_tx_data     => ext_tx_data,
            ext_tx_charisk  => ext_tx_charisk,
            ext_tx_valid    => ext_tx_valid,
            ext_rx_data     => ext_rx_data,
            ext_rx_charisk  => ext_rx_charisk,
            ext_rx_valid    => ext_rx_valid,
            oob_tx_comreset => oob_tx_comreset,
            oob_tx_comwake  => oob_tx_comwake,
            oob_rx_cominit  => oob_rx_cominit,
            oob_rx_comwake  => oob_rx_comwake
        );

    ---------------------------------------------------------------------------
    -- Mock: OOB responder
    ---------------------------------------------------------------------------
    u_oob_resp : entity work.sata_fpga_oob_resp
        port map (
            clk             => sys_clk,
            rst             => rst,
            oob_tx_comreset => oob_tx_comreset,
            oob_tx_comwake  => oob_tx_comwake,
            oob_rx_cominit  => oob_rx_cominit,
            oob_rx_comwake  => oob_rx_comwake,
            ext_rx_data     => ext_rx_data,
            ext_rx_charisk  => ext_rx_charisk,
            ext_rx_valid    => ext_rx_valid,
            oob_done        => open
        );

    ---------------------------------------------------------------------------
    -- Heartbeat
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                hb_cnt <= (others => '0');
            else
                hb_cnt <= hb_cnt + 1;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Watchdog
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                wdog_cnt <= 0;
            elsif state /= ST_PASS and state /= ST_FAIL then
                if wdog_cnt >= WDOG_MAX then
                    wdog_cnt <= WDOG_MAX;  -- Saturate
                else
                    wdog_cnt <= wdog_cnt + 1;
                end if;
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
                state      <= ST_RESET_WAIT;
                rst_wait   <= (others => '0');
                test_num   <= (others => '0');
                phy_reset  <= '1';
                phy_enable <= '0';
                stable_cnt <= (others => '0');
                tx_valid   <= '0';
            elsif wdog_cnt >= WDOG_MAX then
                state <= ST_FAIL;
            else
                case state is
                    when ST_RESET_WAIT =>
                        if rst_wait = x"FF" then
                            state <= ST_PHY_ENABLE;
                        else
                            rst_wait <= rst_wait + 1;
                        end if;

                    when ST_PHY_ENABLE =>
                        -- Test 1: OOB completes, link up
                        -- Enable PHY with phy_reset still asserted so OOB FSM
                        -- sees phy_reset='1' on first enabled cycle
                        test_num   <= "0000001";
                        phy_enable <= '1';
                        -- phy_reset stays '1' (initial value)
                        state      <= ST_PHY_DEASSERT_RST;

                    when ST_PHY_DEASSERT_RST =>
                        -- OOB FSM has now seen phy_reset='1' while enabled;
                        -- deassert to let OOB sequence proceed
                        phy_reset  <= '0';
                        state      <= ST_WAIT_LINKUP;

                    when ST_WAIT_LINKUP =>
                        if link_up = '1' and oob_complete = '1' then
                            -- Test 1 PASS, start test 2
                            test_num   <= "0000010";
                            stable_cnt <= (others => '0');
                            -- Feed SYNC to TX so PHY stays happy
                            tx_valid   <= '1';
                            state      <= ST_ALIGN_STABLE;
                        elsif oob_error = '1' then
                            state <= ST_FAIL;
                        end if;

                    when ST_ALIGN_STABLE =>
                        -- Test 2: Verify phy_ready stays '1' for 1000 cycles
                        if phy_ready = '0' then
                            state <= ST_FAIL;
                        elsif stable_cnt >= to_unsigned(1000, 12) then
                            state <= ST_PASS;
                        else
                            stable_cnt <= stable_cnt + 1;
                        end if;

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
    -- Knight rider (PASS only)
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                kr_reg <= "0000001";
                kr_cnt <= (others => '0');
                kr_dir <= '0';
            elsif state = ST_PASS then
                kr_cnt <= kr_cnt + 1;
                if kr_cnt = 0 then
                    if kr_dir = '0' then
                        kr_reg <= kr_reg(5 downto 0) & '0';
                        if kr_reg(5) = '1' then
                            kr_dir <= '1';
                        end if;
                    else
                        kr_reg <= '0' & kr_reg(6 downto 1);
                        if kr_reg(1) = '1' then
                            kr_dir <= '0';
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- LED output (active low)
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
