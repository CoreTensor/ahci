-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_em.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI Enclosure Management (EM) register logic

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.axi4lite_pkg.all;

entity tb_ahci_em is
end entity tb_ahci_em;

architecture sim of tb_ahci_em is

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

    signal em_led_activity : std_logic_vector(3 downto 0);
    signal em_led_locate   : std_logic_vector(3 downto 0);
    signal em_led_fault    : std_logic_vector(3 downto 0);
    signal port_activity   : std_logic_vector(3 downto 0) := (others => '0');

    signal test_done : boolean := false;

    -- AXI helper procedures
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
            em_led_activity => em_led_activity,
            em_led_locate   => em_led_locate,
            em_led_fault    => em_led_fault,
            port_activity   => port_activity
        );

    main : process
        variable rd : std_logic_vector(31 downto 0);
    begin
        report "AHCI Enclosure Management Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Test 1: CAP.EMS advertised
        report "Test 1: CAP.EMS advertised";
        axi_read(s_axi_in, s_axi_out, x"00000000", rd);
        assert rd(6) = '1'
            report "CAP.EMS should be 1" severity error;

        -- Test 2: EM_LOC reads correctly
        report "Test 2: EM_LOC reads correctly";
        axi_read(s_axi_in, s_axi_out, x"0000001C", rd);
        assert rd = AHCI_EM_LOC_VALUE
            report "EM_LOC mismatch, got " & to_hstring(rd) severity error;

        -- Test 3: EM_CTL attribute bits
        report "Test 3: EM_CTL attribute bits";
        axi_read(s_axi_in, s_axi_out, x"00000020", rd);
        -- LED=1 (bit 16), XMT=1 (bit 25), ALHD=1 (bit 26), SMB=0 (bit 24)
        assert rd(EM_CTL_LED) = '1'
            report "EM_CTL.LED should be 1" severity error;
        assert rd(EM_CTL_XMT) = '1'
            report "EM_CTL.XMT should be 1" severity error;
        assert rd(EM_CTL_ALHD) = '1'
            report "EM_CTL.ALHD should be 1" severity error;
        assert rd(EM_CTL_SMB) = '0'
            report "EM_CTL.SMB should be 0" severity error;

        -- Test 4: EM buffer write/read round-trip
        report "Test 4: EM buffer write/read";
        axi_write(s_axi_in, s_axi_out, x"00000040", x"DEADBEEF");
        axi_read(s_axi_in, s_axi_out, x"00000040", rd);
        assert rd = x"DEADBEEF"
            report "EM buffer[0] write/read mismatch" severity error;

        axi_write(s_axi_in, s_axi_out, x"00000044", x"CAFEBABE");
        axi_read(s_axi_in, s_axi_out, x"00000044", rd);
        assert rd = x"CAFEBABE"
            report "EM buffer[1] write/read mismatch" severity error;

        -- Test 5: Transmit (TM) latches LEDs
        report "Test 5: EM transmit";
        -- Write LED message: port 0 locate=1 (bit 17), port 1 fault=1 (bit 18)
        axi_write(s_axi_in, s_axi_out, x"00000040", x"00020000");  -- port 0: locate=1
        axi_write(s_axi_in, s_axi_out, x"00000044", x"00040000");  -- port 1: fault=1
        axi_write(s_axi_in, s_axi_out, x"00000048", x"00000000");  -- port 2: none
        axi_write(s_axi_in, s_axi_out, x"0000004C", x"00000000");  -- port 3: none
        -- Set TM (bit 8) in EM_CTL
        axi_write(s_axi_in, s_axi_out, x"00000020", x"00000100");
        wait for CLK_PERIOD * 3;
        -- Check LED outputs
        assert em_led_locate = "0001"
            report "Locate LED should be port 0 only" severity error;
        assert em_led_fault = "0010"
            report "Fault LED should be port 1 only" severity error;

        -- Test 6: TM auto-clears
        report "Test 6: TM auto-clears";
        axi_read(s_axi_in, s_axi_out, x"00000020", rd);
        assert rd(EM_CTL_CTL_TM) = '0'
            report "TM should auto-clear after transmit" severity error;

        -- Test 7: Activity LED tracks port_activity
        report "Test 7: Activity LED tracks port_activity";
        port_activity <= "1010";
        wait for CLK_PERIOD * 2;
        assert em_led_activity = "1010"
            report "Activity LED should track port_activity" severity error;
        port_activity <= "0000";
        wait for CLK_PERIOD * 2;

        -- Test 8: EM Reset clears LEDs and buffer
        report "Test 8: EM Reset";
        -- Set RST (bit 9) in EM_CTL
        axi_write(s_axi_in, s_axi_out, x"00000020", x"00000200");
        wait for CLK_PERIOD * 3;
        assert em_led_locate = "0000"
            report "Locate LED should be cleared after reset" severity error;
        assert em_led_fault = "0000"
            report "Fault LED should be cleared after reset" severity error;
        -- Check buffer cleared
        axi_read(s_axi_in, s_axi_out, x"00000040", rd);
        assert rd = x"00000000"
            report "EM buffer should be cleared after reset" severity error;
        -- RST auto-clears
        axi_read(s_axi_in, s_axi_out, x"00000020", rd);
        assert rd(EM_CTL_CTL_RST) = '0'
            report "RST should auto-clear" severity error;

        -- Test 9: EM_LOC is read-only
        report "Test 9: EM_LOC read-only";
        axi_write(s_axi_in, s_axi_out, x"0000001C", x"FFFFFFFF");
        axi_read(s_axi_in, s_axi_out, x"0000001C", rd);
        assert rd = AHCI_EM_LOC_VALUE
            report "EM_LOC should be read-only" severity error;

        report "All EM tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
