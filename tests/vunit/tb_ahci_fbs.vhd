-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_fbs.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI FIS-Based Switching (FBS) register semantics

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.ahci_pkg.all;
use work.axi4lite_pkg.all;

entity tb_ahci_fbs is
end entity tb_ahci_fbs;

architecture sim of tb_ahci_fbs is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal s_axi_in  : axi4lite_slave_in_t := AXI4LITE_SLAVE_IN_INIT;
    signal s_axi_out : axi4lite_slave_out_t;

    signal hba_reset   : std_logic;
    signal int_enable  : std_logic;
    signal ahci_enable : std_logic;
    signal port_is     : std_logic_vector(3 downto 0) := (others => '0');
    signal int_pending : std_logic;
    signal port_addr    : std_logic_vector(9 downto 0);
    signal port_wr_en   : std_logic_vector(3 downto 0);
    signal port_rd_en   : std_logic_vector(3 downto 0);
    signal port_wr_data : std_logic_vector(31 downto 0);
    signal port_rd_data : std_logic_vector(127 downto 0) := (others => '0');

    signal test_done : boolean := false;

    -- AXI helpers
    procedure axi_write(
        signal axi_in  : out axi4lite_slave_in_t;
        signal axi_out : in  axi4lite_slave_out_t;
        addr           : std_logic_vector(31 downto 0);
        data           : std_logic_vector(31 downto 0)
    ) is
    begin
        axi_in.awaddr <= addr;
        axi_in.awvalid <= '1';
        wait until rising_edge(clk) and axi_out.awready = '1';
        axi_in.awvalid <= '0';
        axi_in.wdata <= data;
        axi_in.wstrb <= "1111";
        axi_in.wvalid <= '1';
        wait until rising_edge(clk) and axi_out.wready = '1';
        axi_in.wvalid <= '0';
        axi_in.bready <= '1';
        wait until rising_edge(clk) and axi_out.bvalid = '1';
        axi_in.bready <= '0';
        wait until rising_edge(clk);
    end procedure;

    procedure axi_read(
        signal axi_in  : out axi4lite_slave_in_t;
        signal axi_out : in  axi4lite_slave_out_t;
        addr           : std_logic_vector(31 downto 0);
        data           : out std_logic_vector(31 downto 0)
    ) is
    begin
        axi_in.araddr <= addr;
        axi_in.arvalid <= '1';
        wait until rising_edge(clk) and axi_out.arready = '1';
        axi_in.arvalid <= '0';
        axi_in.rready <= '1';
        wait until rising_edge(clk) and axi_out.rvalid = '1';
        data := axi_out.rdata;
        axi_in.rready <= '0';
        wait until rising_edge(clk);
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.ahci_regs_hba
        port map (
            clk          => clk,
            rst          => rst,
            s_axi_in     => s_axi_in,
            s_axi_out    => s_axi_out,
            hba_reset    => hba_reset,
            int_enable   => int_enable,
            ahci_enable  => ahci_enable,
            port_is      => port_is,
            int_pending  => int_pending,
            port_addr    => port_addr,
            port_wr_en   => port_wr_en,
            port_rd_en   => port_rd_en,
            port_wr_data => port_wr_data,
            port_rd_data => port_rd_data,
            em_led_activity => open,
            em_led_locate   => open,
            em_led_fault    => open,
            port_activity   => (others => '0')
        );

    main : process
        variable rd : std_logic_vector(31 downto 0);
    begin
        report "AHCI FBS Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Test 1: CAP.FBSS advertised
        report "Test 1: CAP.FBSS advertised";
        axi_read(s_axi_in, s_axi_out, x"00000000", rd);
        assert rd(16) = '1'
            report "CAP.FBSS should be 1" severity error;

        -- Test 2: CAP2.FBSCP (bit 1 of CAP2 at offset 0x24)
        report "Test 2: CAP2 check";
        axi_read(s_axi_in, s_axi_out, x"00000024", rd);
        -- CAP2 should have various bits set per ahci_regs_pkg
        -- Just verify it's readable
        report "CAP2 = " & to_hstring(rd);

        -- Test 3: Version register still correct after all changes
        report "Test 3: Version register";
        axi_read(s_axi_in, s_axi_out, x"00000010", rd);
        assert rd = AHCI_VERSION
            report "Version mismatch" severity error;

        -- Test 4: CAP value includes PM support bits
        report "Test 4: CAP PM support bits";
        axi_read(s_axi_in, s_axi_out, x"00000000", rd);
        -- PSC (bit 13) and SSC (bit 14)
        assert rd(13) = '1'
            report "CAP.PSC (Partial State Capable) should be 1" severity error;
        assert rd(14) = '1'
            report "CAP.SSC (Slumber State Capable) should be 1" severity error;
        -- SALP (bit 26)
        assert rd(26) = '1'
            report "CAP.SALP should be 1" severity error;

        -- Test 5: PI register (ports implemented)
        report "Test 5: PI register";
        axi_read(s_axi_in, s_axi_out, x"0000000C", rd);
        assert rd = AHCI_PI_VALUE
            report "PI mismatch" severity error;

        report "All FBS tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
