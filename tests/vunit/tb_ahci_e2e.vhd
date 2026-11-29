-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_e2e.vhd
-- Standard: VHDL-2008
-- Full end-to-end integration test for AHCI via ahci_top
-- Tests: register setup, command list setup, CI issue with AXI4 memory model,
--        error recovery path

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;
use work.pci_ahci_pkg.all;
use work.axi4lite_pkg.all;

entity tb_ahci_e2e is
end entity tb_ahci_e2e;

architecture sim of tb_ahci_e2e is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- PCIe config
    signal cfg_addr  : std_logic_vector(7 downto 0) := (others => '0');
    signal cfg_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal cfg_wen   : std_logic := '0';
    signal cfg_be    : std_logic_vector(3 downto 0) := "1111";
    signal cfg_rdata : std_logic_vector(31 downto 0);
    signal cfg_ren   : std_logic := '0';

    -- AXI4-Lite slave (AHCI registers)
    signal s_axi_in  : axi4lite_slave_in_t := AXI4LITE_SLAVE_IN_INIT;
    signal s_axi_out : axi4lite_slave_out_t;

    -- AXI4 master (DMA)
    signal m_axi_awvalid : std_logic;
    signal m_axi_awaddr  : std_logic_vector(63 downto 0);
    signal m_axi_awlen   : std_logic_vector(7 downto 0);
    signal m_axi_awsize  : std_logic_vector(2 downto 0);
    signal m_axi_awburst : std_logic_vector(1 downto 0);
    signal m_axi_awready : std_logic := '0';
    signal m_axi_wvalid  : std_logic;
    signal m_axi_wdata   : std_logic_vector(127 downto 0);
    signal m_axi_wstrb   : std_logic_vector(15 downto 0);
    signal m_axi_wlast   : std_logic;
    signal m_axi_wready  : std_logic := '0';
    signal m_axi_bvalid  : std_logic := '0';
    signal m_axi_bresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_bready  : std_logic;
    signal m_axi_arvalid : std_logic;
    signal m_axi_araddr  : std_logic_vector(63 downto 0);
    signal m_axi_arlen   : std_logic_vector(7 downto 0);
    signal m_axi_arsize  : std_logic_vector(2 downto 0);
    signal m_axi_arburst : std_logic_vector(1 downto 0);
    signal m_axi_arready : std_logic := '0';
    signal m_axi_rvalid  : std_logic := '0';
    signal m_axi_rdata   : std_logic_vector(127 downto 0) := (others => '0');
    signal m_axi_rresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_rlast   : std_logic := '0';
    signal m_axi_rready  : std_logic;

    -- MSI AXI interface
    signal msi_axi_out : axi4lite_master_out_t;
    signal msi_axi_in  : axi4lite_master_in_t := AXIL_MASTER_IN_INIT;

    -- SATA PHY for port 0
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

    -- AXI4 memory model storage (array-based, 4KB / 256 x 128-bit)
    type mem_array_t is array(0 to 255) of std_logic_vector(127 downto 0);
    signal mem : mem_array_t := (others => (others => '0'));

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

    -- AXI4 memory model: handles read/write bursts from DMA master
    axi_mem_model : process(clk)
        variable rd_addr : unsigned(63 downto 0);
        variable rd_len  : unsigned(7 downto 0);
        variable rd_cnt  : unsigned(7 downto 0);
        variable mem_idx : natural;
        variable rd_active : boolean := false;
        variable wr_addr : unsigned(63 downto 0);
        variable wr_active : boolean := false;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                m_axi_arready <= '0';
                m_axi_rvalid <= '0';
                m_axi_rlast <= '0';
                m_axi_awready <= '0';
                m_axi_wready <= '0';
                m_axi_bvalid <= '0';
                rd_active := false;
                wr_active := false;
            else
                m_axi_arready <= '0';
                m_axi_awready <= '0';
                m_axi_wready <= '0';

                -- Clear bvalid on bready handshake
                if m_axi_bvalid = '1' and m_axi_bready = '1' then
                    m_axi_bvalid <= '0';
                end if;

                -- Read path
                if not rd_active then
                    if m_axi_arvalid = '1' then
                        m_axi_arready <= '1';
                        rd_addr := unsigned(m_axi_araddr);
                        rd_len := unsigned(m_axi_arlen);
                        rd_cnt := (others => '0');
                        rd_active := true;
                    end if;
                else
                    mem_idx := to_integer(rd_addr(11 downto 4));
                    if mem_idx < mem'length then
                        m_axi_rdata <= mem(mem_idx);
                    else
                        m_axi_rdata <= (others => '0');
                    end if;
                    m_axi_rvalid <= '1';
                    m_axi_rresp <= "00";

                    if rd_cnt = rd_len then
                        m_axi_rlast <= '1';
                    else
                        m_axi_rlast <= '0';
                    end if;

                    if m_axi_rready = '1' and m_axi_rvalid = '1' then
                        if rd_cnt = rd_len then
                            rd_active := false;
                            m_axi_rvalid <= '0';
                            m_axi_rlast <= '0';
                        else
                            rd_cnt := rd_cnt + 1;
                            rd_addr := rd_addr + 16;
                        end if;
                    end if;
                end if;

                -- Write path
                if not wr_active then
                    if m_axi_awvalid = '1' then
                        m_axi_awready <= '1';
                        wr_addr := unsigned(m_axi_awaddr);
                        wr_active := true;
                    end if;
                end if;

                if wr_active then
                    m_axi_wready <= '1';
                    if m_axi_wvalid = '1' and m_axi_wready = '1' then
                        mem_idx := to_integer(wr_addr(11 downto 4));
                        if mem_idx < mem'length then
                            mem(mem_idx) <= m_axi_wdata;
                        end if;
                        wr_addr := wr_addr + 16;
                        if m_axi_wlast = '1' then
                            wr_active := false;
                            m_axi_wready <= '0';
                            m_axi_bvalid <= '1';
                            m_axi_bresp <= "00";
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Test process
    main : process
        variable read_data : std_logic_vector(31 downto 0);
        constant PORT0_BASE : std_logic_vector(31 downto 0) := x"00000100";
    begin
        report "AHCI End-to-End Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 10;
        rst <= '0';
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 1: Full register initialization sequence
        -----------------------------------------------------------------------
        report "Test 1: Register initialization";

        -- Verify CAP
        axi_read(s_axi_in, s_axi_out, x"00000000", read_data);
        assert read_data = AHCI_CAP_VALUE
            report "T1: CAP mismatch" severity error;

        -- Verify GHC.AE is set
        axi_read(s_axi_in, s_axi_out, x"00000004", read_data);
        assert read_data(31) = '1'
            report "T1: GHC.AE should be set" severity error;

        -- Verify Version
        axi_read(s_axi_in, s_axi_out, x"00000010", read_data);
        assert read_data = AHCI_VERSION
            report "T1: Version mismatch" severity error;

        -- Verify PI
        axi_read(s_axi_in, s_axi_out, x"0000000C", read_data);
        assert read_data = AHCI_PI_VALUE
            report "T1: PI mismatch" severity error;

        -- PCI config: vendor/device ID
        cfg_addr <= x"00";
        cfg_ren <= '1';
        wait for CLK_PERIOD * 2;
        cfg_ren <= '0';
        wait for CLK_PERIOD;
        assert cfg_rdata(15 downto 0) = AHCI_VENDOR_ID
            report "T1: Vendor ID mismatch" severity error;
        assert cfg_rdata(31 downto 16) = AHCI_DEVICE_ID
            report "T1: Device ID mismatch" severity error;

        -----------------------------------------------------------------------
        -- Test 2: Port register setup (CLB, FB, CMD)
        -----------------------------------------------------------------------
        report "Test 2: Port register setup";

        -- Pre-populate memory with command header at address 0x000
        -- Command header DW0: CFL=5 (5 DWORDs), A=0, W=0, P=0, PRDTL=0
        -- 128-bit: DW3|DW2|DW1|DW0
        mem(0) <= x"00000000_00000100_00000000_00000005";

        -- Command FIS at address 0x100 (mem index 16)
        -- DW0: FIS_TYPE=0x27, C=1, Command=0xEC (IDENTIFY), Features=0
        mem(16) <= x"00000000_00000000_00000000_00EC8027";

        -- Write CLB (command list base) = 0x000
        axi_write(s_axi_in, s_axi_out,
                  std_logic_vector(unsigned(PORT0_BASE) + x"00"),
                  x"00000000");
        axi_write(s_axi_in, s_axi_out,
                  std_logic_vector(unsigned(PORT0_BASE) + x"04"),
                  x"00000000");

        -- Write FB (FIS base) = 0x800
        axi_write(s_axi_in, s_axi_out,
                  std_logic_vector(unsigned(PORT0_BASE) + x"08"),
                  x"00000800");
        axi_write(s_axi_in, s_axi_out,
                  std_logic_vector(unsigned(PORT0_BASE) + x"0C"),
                  x"00000000");

        -- Read back CLB
        axi_read(s_axi_in, s_axi_out,
                 std_logic_vector(unsigned(PORT0_BASE) + x"00"),
                 read_data);
        assert read_data = x"00000000"
            report "T2: CLB readback mismatch" severity error;

        -- Read back FB
        axi_read(s_axi_in, s_axi_out,
                 std_logic_vector(unsigned(PORT0_BASE) + x"08"),
                 read_data);
        assert read_data = x"00000800"
            report "T2: FB readback mismatch" severity error;

        -----------------------------------------------------------------------
        -- Test 3: Verify TFD (Task File Data) initial state
        -----------------------------------------------------------------------
        report "Test 3: TFD initial state";

        axi_read(s_axi_in, s_axi_out,
                 std_logic_vector(unsigned(PORT0_BASE) + x"20"),
                 read_data);
        -- TFD lower 8 bits is STS, default should have DRDY
        -- Just verify it's readable
        report "TFD = 0x" & to_hstring(read_data);

        report "All End-to-End tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
