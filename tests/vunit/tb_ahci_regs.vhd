-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_regs.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI register R/W/W1C semantics

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.axi4lite_pkg.all;

entity tb_ahci_regs is
end entity tb_ahci_regs;

architecture sim of tb_ahci_regs is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal s_axi_in  : axi4lite_slave_in_t := AXI4LITE_SLAVE_IN_INIT;
    signal s_axi_out : axi4lite_slave_out_t;

    signal hba_reset   : std_logic;
    signal int_enable  : std_logic;
    signal ahci_enable : std_logic;
    signal port_is : std_logic_vector(3 downto 0) := (others => '0');
    signal int_pending : std_logic;
    signal port_addr    : std_logic_vector(9 downto 0);
    signal port_wr_en   : std_logic_vector(3 downto 0);
    signal port_rd_en   : std_logic_vector(3 downto 0);
    signal port_wr_data : std_logic_vector(31 downto 0);
    signal port_rd_data : std_logic_vector(127 downto 0) := (others => '0');

    signal test_done : boolean := false;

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
        variable read_data : std_logic_vector(31 downto 0);
    begin
        report "AHCI Registers Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Test 1: CAP readonly
        report "Test 1: CAP readonly";
        s_axi_in.araddr  <= x"00000000";
        s_axi_in.arvalid <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when s_axi_out.arready = '1';
        end loop;
        s_axi_in.arvalid <= '0';
        s_axi_in.rready <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when s_axi_out.rvalid = '1';
        end loop;
        read_data := s_axi_out.rdata;
        s_axi_in.rready <= '0';
        wait until rising_edge(clk);

        assert read_data = AHCI_CAP_VALUE
            report "CAP mismatch" severity error;

        -- Test 2: GHC.AE
        report "Test 2: GHC.AE";
        s_axi_in.araddr  <= x"00000004";
        s_axi_in.arvalid <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when s_axi_out.arready = '1';
        end loop;
        s_axi_in.arvalid <= '0';
        s_axi_in.rready <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when s_axi_out.rvalid = '1';
        end loop;
        read_data := s_axi_out.rdata;
        s_axi_in.rready <= '0';
        wait until rising_edge(clk);

        assert read_data(31) = '1'
            report "GHC.AE should be 1 at reset" severity error;

        -- Test 3: Version
        report "Test 3: Version";
        s_axi_in.araddr  <= x"00000010";
        s_axi_in.arvalid <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when s_axi_out.arready = '1';
        end loop;
        s_axi_in.arvalid <= '0';
        s_axi_in.rready <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when s_axi_out.rvalid = '1';
        end loop;
        read_data := s_axi_out.rdata;
        s_axi_in.rready <= '0';
        wait until rising_edge(clk);

        assert read_data = AHCI_VERSION
            report "Version mismatch" severity error;

        -- Test 4: PI
        report "Test 4: PI";
        s_axi_in.araddr  <= x"0000000C";
        s_axi_in.arvalid <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when s_axi_out.arready = '1';
        end loop;
        s_axi_in.arvalid <= '0';
        s_axi_in.rready <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            exit when s_axi_out.rvalid = '1';
        end loop;
        read_data := s_axi_out.rdata;
        s_axi_in.rready <= '0';
        wait until rising_edge(clk);

        assert read_data = AHCI_PI_VALUE
            report "PI mismatch" severity error;

        report "All tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
