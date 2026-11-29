-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_cap_bits.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI CAP register bit validation via AXI4-Lite

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.axi4lite_pkg.all;
use work.axi_dma_pkg.all;

entity tb_ahci_cap_bits is
end entity tb_ahci_cap_bits;

architecture sim of tb_ahci_cap_bits is
    signal clk             : std_logic := '0';
    signal rst             : std_logic := '0';

    -- AXI4-Lite signals
    signal s_axi_in        : axi4lite_slave_in_t := AXIL_SLAVE_IN_INIT;
    signal s_axi_out       : axi4lite_slave_out_t;

    -- DUT outputs
    signal hba_reset       : std_logic;
    signal int_enable      : std_logic;
    signal ahci_enable     : std_logic;
    signal port_is         : std_logic_vector(3 downto 0) := (others => '0');
    signal int_pending     : std_logic;
    signal port_addr       : std_logic_vector(9 downto 0);
    signal port_wr_en      : std_logic_vector(3 downto 0);
    signal port_rd_en      : std_logic_vector(3 downto 0);
    signal port_wr_data    : std_logic_vector(31 downto 0);
    signal port_rd_data    : std_logic_vector(127 downto 0) := (others => '0');
    signal em_led_activity : std_logic_vector(3 downto 0);
    signal em_led_locate   : std_logic_vector(3 downto 0);
    signal em_led_fault    : std_logic_vector(3 downto 0);
    signal port_activity   : std_logic_vector(3 downto 0) := (others => '0');

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    procedure axi_read(
        signal clk       : in  std_logic;
        signal s_axi_in  : out axi4lite_slave_in_t;
        signal s_axi_out : in  axi4lite_slave_out_t;
        addr             : in  natural;
        data             : out std_logic_vector(31 downto 0)
    ) is
    begin
        s_axi_in.araddr  <= std_logic_vector(to_unsigned(addr, 32));
        s_axi_in.arvalid <= '1';
        s_axi_in.rready  <= '1';
        -- Wait for arready
        wait until rising_edge(clk) and s_axi_out.arready = '1';
        s_axi_in.arvalid <= '0';
        -- Wait for rvalid
        wait until rising_edge(clk) and s_axi_out.rvalid = '1';
        data := s_axi_out.rdata;
        s_axi_in.rready <= '0';
        wait until rising_edge(clk);
    end procedure;

begin
    clk <= not clk after 5 ns;

    dut : entity work.ahci_regs_hba
        port map (
            clk             => clk,
            rst             => rst,
            s_axi_in        => s_axi_in,
            s_axi_out       => s_axi_out,
            hba_reset       => hba_reset,
            int_enable      => int_enable,
            ahci_enable     => ahci_enable,
            port_is         => port_is,
            int_pending     => int_pending,
            port_addr       => port_addr,
            port_wr_en      => port_wr_en,
            port_rd_en      => port_rd_en,
            port_wr_data    => port_wr_data,
            port_rd_data    => port_rd_data,
            em_led_activity => em_led_activity,
            em_led_locate   => em_led_locate,
            em_led_fault    => em_led_fault,
            port_activity   => port_activity
        );

    stim : process
        variable cap : std_logic_vector(31 downto 0);
    begin
        -- Initialize AXI signals
        s_axi_in <= AXIL_SLAVE_IN_INIT;

        rst <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);

        -- Read CAP register at offset 0x00
        axi_read(clk, s_axi_in, s_axi_out, AHCI_GHC_CAP, cap);

        -- 1. SAM=1 (bit 18) — AHCI-only, ABAR at any BAR
        check(cap(CAP_SAM) = '1', "CAP.SAM = 1");

        -- 2. SCLO=1 (bit 24) — Command List Override supported
        check(cap(CAP_SCLO) = '1', "CAP.SCLO = 1");

        -- 3. SSNTF=1 (bit 29) — SNotification register supported
        check(cap(CAP_SSNTF) = '1', "CAP.SSNTF = 1");

        -- 4. SNCQ=1 (bit 30) — Native Command Queuing
        check(cap(CAP_SNCQ) = '1', "CAP.SNCQ = 1");

        -- 5. S64A=1 (bit 31) — 64-bit addressing
        check(cap(CAP_S64A) = '1', "CAP.S64A = 1");

        -- 6. ISS=Gen1 (bits 23:20 = 0001)
        check(cap(CAP_ISS_HI downto CAP_ISS_LO) = ISS_GEN1,
              "CAP.ISS = Gen1 (0001)");

        -- 7. NP=3 (4 ports), NCS=31 (32 command slots)
        check(cap(CAP_NP_HI downto CAP_NP_LO) = "00011",
              "CAP.NP = 3 (4 ports)");
        check(cap(CAP_NCS_HI downto CAP_NCS_LO) = "11111",
              "CAP.NCS = 31 (32 slots)");

        -- 8. Full CAP value match
        check(cap = AHCI_CAP_VALUE,
              "Full CAP value = AHCI_CAP_VALUE");

        -- Read CAP2 register at offset 0x24
        axi_read(clk, s_axi_in, s_axi_out, AHCI_GHC_CAP2, cap);

        -- 9. CAP2.APST=1 (bit 2) — Automatic Partial to Slumber Transitions
        check(cap(CAP2_APST) = '1', "CAP2.APST = 1");

        -- 10. CAP2.BOH=0 (bit 0) — BIOS/OS Handoff not supported
        check(cap(CAP2_BOH) = '0', "CAP2.BOH = 0");

        -- 11. Full CAP2 value match
        check(cap = AHCI_CAP2_VALUE,
              "Full CAP2 value = AHCI_CAP2_VALUE");

        report "=== ALL AHCI CAP BITS TESTS PASSED ===" severity note;
        wait for 10 ns;
        std.env.stop(0);
    end process;
end architecture sim;
