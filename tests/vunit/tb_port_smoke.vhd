-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_port_smoke.vhd
-- Standard: VHDL-2008
-- Smoke test for AHCI top-level register access

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;
use work.pci_ahci_pkg.all;
use work.axi4lite_pkg.all;

entity tb_port_smoke is
end entity tb_port_smoke;

architecture sim of tb_port_smoke is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- PCIe config (directly wired)
    signal cfg_addr  : std_logic_vector(7 downto 0) := (others => '0');
    signal cfg_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal cfg_wen   : std_logic := '0';
    signal cfg_be    : std_logic_vector(3 downto 0) := "1111";
    signal cfg_rdata : std_logic_vector(31 downto 0);
    signal cfg_ren   : std_logic := '0';

    -- AXI4-Lite slave (AHCI registers)
    signal s_axi_in  : axi4lite_slave_in_t := AXI4LITE_SLAVE_IN_INIT;
    signal s_axi_out : axi4lite_slave_out_t;

    -- AXI4 master (DMA) - stub
    signal m_axi_awvalid : std_logic;
    signal m_axi_awaddr  : std_logic_vector(63 downto 0);
    signal m_axi_awlen   : std_logic_vector(7 downto 0);
    signal m_axi_awsize  : std_logic_vector(2 downto 0);
    signal m_axi_awburst : std_logic_vector(1 downto 0);
    signal m_axi_awready : std_logic := '1';
    signal m_axi_wvalid  : std_logic;
    signal m_axi_wdata   : std_logic_vector(127 downto 0);
    signal m_axi_wstrb   : std_logic_vector(15 downto 0);
    signal m_axi_wlast   : std_logic;
    signal m_axi_wready  : std_logic := '1';
    signal m_axi_bvalid  : std_logic := '0';
    signal m_axi_bresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_bready  : std_logic;
    signal m_axi_arvalid : std_logic;
    signal m_axi_araddr  : std_logic_vector(63 downto 0);
    signal m_axi_arlen   : std_logic_vector(7 downto 0);
    signal m_axi_arsize  : std_logic_vector(2 downto 0);
    signal m_axi_arburst : std_logic_vector(1 downto 0);
    signal m_axi_arready : std_logic := '1';
    signal m_axi_rvalid  : std_logic := '0';
    signal m_axi_rdata   : std_logic_vector(127 downto 0) := (others => '0');
    signal m_axi_rresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_rlast   : std_logic := '0';
    signal m_axi_rready  : std_logic;

    -- MSI AXI interface
    signal msi_axi_out : axi4lite_master_out_t;
    signal msi_axi_in  : axi4lite_master_in_t := AXIL_MASTER_IN_INIT;

    -- SATA PHY for port 0 (others tied off)
    signal sata0_tx_data     : std_logic_vector(31 downto 0);
    signal sata0_tx_charisk  : std_logic_vector(3 downto 0);
    signal sata0_tx_valid    : std_logic;
    signal sata0_rx_data     : std_logic_vector(31 downto 0) := (others => '0');
    signal sata0_rx_charisk  : std_logic_vector(3 downto 0) := (others => '0');
    signal sata0_rx_valid    : std_logic := '0';
    signal sata0_oob_tx_comreset : std_logic;
    signal sata0_oob_tx_comwake  : std_logic;
    signal sata0_oob_rx_cominit  : std_logic := '0';
    signal sata0_oob_rx_comwake  : std_logic := '0';

    -- Stubs for ports 1-3
    signal sata_stub_tx_data    : std_logic_vector(31 downto 0);
    signal sata_stub_tx_charisk : std_logic_vector(3 downto 0);
    signal sata_stub_tx_valid   : std_logic;
    signal sata_stub_oob_comreset : std_logic;
    signal sata_stub_oob_comwake  : std_logic;

    -- Test control
    signal test_done : boolean := false;

    -- Test helpers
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

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT
    u_dut : entity work.ahci_top
        generic map (
            G_NUM_PORTS => 4
        )
        port map (
            clk             => clk,
            rst             => rst,
            cfg_addr        => cfg_addr,
            cfg_wdata       => cfg_wdata,
            cfg_wen         => cfg_wen,
            cfg_be          => cfg_be,
            cfg_rdata       => cfg_rdata,
            cfg_ren         => cfg_ren,
            s_axi_in        => s_axi_in,
            s_axi_out       => s_axi_out,
            m_axi_awvalid   => m_axi_awvalid,
            m_axi_awaddr    => m_axi_awaddr,
            m_axi_awlen     => m_axi_awlen,
            m_axi_awsize    => m_axi_awsize,
            m_axi_awburst   => m_axi_awburst,
            m_axi_awready   => m_axi_awready,
            m_axi_wvalid    => m_axi_wvalid,
            m_axi_wdata     => m_axi_wdata,
            m_axi_wstrb     => m_axi_wstrb,
            m_axi_wlast     => m_axi_wlast,
            m_axi_wready    => m_axi_wready,
            m_axi_bvalid    => m_axi_bvalid,
            m_axi_bresp     => m_axi_bresp,
            m_axi_bready    => m_axi_bready,
            m_axi_arvalid   => m_axi_arvalid,
            m_axi_araddr    => m_axi_araddr,
            m_axi_arlen     => m_axi_arlen,
            m_axi_arsize    => m_axi_arsize,
            m_axi_arburst   => m_axi_arburst,
            m_axi_arready   => m_axi_arready,
            m_axi_rvalid    => m_axi_rvalid,
            m_axi_rdata     => m_axi_rdata,
            m_axi_rresp     => m_axi_rresp,
            m_axi_rlast     => m_axi_rlast,
            m_axi_rready    => m_axi_rready,
            msi_axi_out     => msi_axi_out,
            msi_axi_in      => msi_axi_in,
            -- Port 0
            sata0_tx_data   => sata0_tx_data,
            sata0_tx_charisk=> sata0_tx_charisk,
            sata0_tx_valid  => sata0_tx_valid,
            sata0_rx_data   => sata0_rx_data,
            sata0_rx_charisk=> sata0_rx_charisk,
            sata0_rx_valid  => sata0_rx_valid,
            sata0_oob_tx_comreset => sata0_oob_tx_comreset,
            sata0_oob_tx_comwake  => sata0_oob_tx_comwake,
            sata0_oob_rx_cominit  => sata0_oob_rx_cominit,
            sata0_oob_rx_comwake  => sata0_oob_rx_comwake,
            -- Ports 1-3 (stub)
            sata1_tx_data   => sata_stub_tx_data,
            sata1_tx_charisk=> sata_stub_tx_charisk,
            sata1_tx_valid  => sata_stub_tx_valid,
            sata1_rx_data   => (others => '0'),
            sata1_rx_charisk=> (others => '0'),
            sata1_rx_valid  => '0',
            sata1_oob_tx_comreset => sata_stub_oob_comreset,
            sata1_oob_tx_comwake  => sata_stub_oob_comwake,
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
            -- Enclosure Management LED outputs
            em_led_activity => open,
            em_led_locate   => open,
            em_led_fault    => open
        );

    -- MSI target stub
    msi_axi_in.awready <= '1';
    msi_axi_in.wready <= '1';
    msi_axi_in.bvalid <= msi_axi_out.awvalid or msi_axi_out.wvalid;
    msi_axi_in.bresp <= "00";

    -- Test process
    main : process
        variable read_data : std_logic_vector(31 downto 0);
    begin
        report "AHCI Port Smoke Test Starting";

        rst <= '1';
        wait for CLK_PERIOD * 10;
        rst <= '0';
        wait for CLK_PERIOD * 10;

        -- Read CAP register (offset 0x00)
        report "Testing CAP register";
        axi_read(s_axi_in, s_axi_out, x"00000000", read_data);
        assert read_data = AHCI_CAP_VALUE
            report "CAP value mismatch" severity error;

        -- Read GHC register (offset 0x04)
        report "Testing GHC register";
        axi_read(s_axi_in, s_axi_out, x"00000004", read_data);
        assert read_data(31) = '1'
            report "GHC.AE should be set" severity error;

        -- Read VS register (offset 0x10)
        report "Testing VS register";
        axi_read(s_axi_in, s_axi_out, x"00000010", read_data);
        assert read_data = AHCI_VERSION
            report "Version mismatch" severity error;

        -- Read PCI config vendor/device
        report "Testing PCI config";
        cfg_addr <= x"00";
        cfg_ren <= '1';
        wait for CLK_PERIOD * 2;
        cfg_ren <= '0';
        wait for CLK_PERIOD;

        assert cfg_rdata(15 downto 0) = AHCI_VENDOR_ID
            report "Vendor ID mismatch" severity error;
        assert cfg_rdata(31 downto 16) = AHCI_DEVICE_ID
            report "Device ID mismatch" severity error;

        report "All tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
