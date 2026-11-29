-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_pci_ahci_cfg.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI PCI config space: cap pointer chain, PM, MSI-X, BAR0

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pci_ahci_pkg.all;

entity tb_pci_ahci_cfg is
end entity tb_pci_ahci_cfg;

architecture sim of tb_pci_ahci_cfg is
    signal clk           : std_logic := '0';
    signal rst           : std_logic := '0';
    signal cfg_addr      : std_logic_vector(7 downto 0) := (others => '0');
    signal cfg_wdata     : std_logic_vector(31 downto 0) := (others => '0');
    signal cfg_wen       : std_logic := '0';
    signal cfg_be        : std_logic_vector(3 downto 0) := (others => '0');
    signal cfg_rdata     : std_logic_vector(31 downto 0);
    signal cfg_ren       : std_logic := '0';
    signal bar0_base_64  : std_logic_vector(63 downto 0);
    signal bar0_base     : std_logic_vector(31 downto 0);
    signal bar0_enabled  : std_logic;
    signal bus_master_en : std_logic;
    signal msix_enable    : std_logic;
    signal msix_func_mask : std_logic;
    signal irq_pending   : std_logic := '0';

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    procedure cfg_read(
        signal clk      : in  std_logic;
        signal cfg_addr : out std_logic_vector(7 downto 0);
        signal cfg_ren  : out std_logic;
        addr            : in  natural;
        signal cfg_rdata: in  std_logic_vector(31 downto 0);
        data            : out std_logic_vector(31 downto 0)
    ) is
    begin
        cfg_addr <= std_logic_vector(to_unsigned(addr, 8));
        cfg_ren  <= '1';
        wait until rising_edge(clk);
        cfg_ren  <= '0';
        wait until rising_edge(clk);
        data := cfg_rdata;
    end procedure;

    procedure cfg_write(
        signal clk       : in  std_logic;
        signal cfg_addr  : out std_logic_vector(7 downto 0);
        signal cfg_wdata : out std_logic_vector(31 downto 0);
        signal cfg_be    : out std_logic_vector(3 downto 0);
        signal cfg_wen   : out std_logic;
        addr             : in  natural;
        data             : in  std_logic_vector(31 downto 0);
        be               : in  std_logic_vector(3 downto 0)
    ) is
    begin
        cfg_addr  <= std_logic_vector(to_unsigned(addr, 8));
        cfg_wdata <= data;
        cfg_be    <= be;
        cfg_wen   <= '1';
        wait until rising_edge(clk);
        cfg_wen   <= '0';
        cfg_be    <= (others => '0');
        wait until rising_edge(clk);
    end procedure;

begin
    clk <= not clk after 5 ns;

    bar0_base <= bar0_base_64(31 downto 0);

    dut : entity work.pci_cfg_msix
        generic map (
            G_VENDOR_ID         => x"1234",
            G_DEVICE_ID         => x"0106",
            G_REVISION          => x"01",
            G_CLASS_CODE        => x"010601",
            G_SUBSYS_VENDOR     => x"1234",
            G_SUBSYS_ID         => x"0002",
            G_BAR0_MASK         => x"FFFFF000",
            G_NUM_MSIX_VECTORS  => 1,
            G_MSIX_CAP_OFFSET   => 16#50#,
            G_MSIX_TABLE_OFFSET => 16#800#,
            G_MSIX_PBA_OFFSET   => 16#C00#,
            G_HAS_PM_CAP        => true,
            G_PM_CAP_OFFSET     => 16#40#,
            G_PM_NEXT_CAP       => 16#50#,
            G_CAP_PTR           => 16#40#
        )
        port map (
            clk            => clk,
            rst            => rst,
            cfg_addr       => cfg_addr,
            cfg_wdata      => cfg_wdata,
            cfg_wen        => cfg_wen,
            cfg_ren        => cfg_ren,
            cfg_be         => cfg_be,
            cfg_rdata      => cfg_rdata,
            bar0_base      => bar0_base_64,
            bar0_enabled   => bar0_enabled,
            bar2_base      => open,
            bar2_enabled   => open,
            cmd_mem_en     => open,
            bus_master_en  => bus_master_en,
            intx_disable   => open,
            msix_enable    => msix_enable,
            msix_func_mask => msix_func_mask,
            irq_pending    => irq_pending
        );

    stim : process
        variable rd : std_logic_vector(31 downto 0);
    begin
        rst <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);

        -- 1. Vendor/Device ID
        cfg_read(clk, cfg_addr, cfg_ren, 16#00#, cfg_rdata, rd);
        check(rd(15 downto 0) = AHCI_VENDOR_ID, "Vendor ID = 0x1234");
        check(rd(31 downto 16) = AHCI_DEVICE_ID, "Device ID = 0x0106");

        -- 2. Class Code
        cfg_read(clk, cfg_addr, cfg_ren, 16#08#, cfg_rdata, rd);
        check(rd(31 downto 8) = AHCI_CLASS_CODE, "Class = 0x010601");
        check(rd(7 downto 0) = AHCI_REV_ID, "Rev ID = 0x01");

        -- 3. Capability Pointer = 0x40 (PM)
        cfg_read(clk, cfg_addr, cfg_ren, 16#34#, cfg_rdata, rd);
        check(rd(7 downto 0) = x"40", "CAP_PTR = 0x40 (PM)");

        -- 4. PM Capability (0x40): ID=0x01, Next=0x50, PMC=0x0003
        cfg_read(clk, cfg_addr, cfg_ren, 16#40#, cfg_rdata, rd);
        check(rd(7 downto 0) = x"01", "PM Cap ID = 0x01");
        check(rd(15 downto 8) = x"50", "PM Next = 0x50 (MSI-X)");
        check(rd(31 downto 16) = x"0003", "PMC = 0x0003");

        -- 5. PMCSR (0x44): default = 0 (D0)
        cfg_read(clk, cfg_addr, cfg_ren, 16#44#, cfg_rdata, rd);
        check(rd = x"00000000", "PMCSR default = D0");

        -- 6. Write PMCSR PowerState=11 (D3hot)
        cfg_write(clk, cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  16#44#, x"00000003", "0001");
        cfg_read(clk, cfg_addr, cfg_ren, 16#44#, cfg_rdata, rd);
        check(rd(1 downto 0) = "11", "PMCSR PowerState = D3hot");

        -- 7. Write PMCSR PowerState=00 (D0)
        cfg_write(clk, cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  16#44#, x"00000000", "0001");
        cfg_read(clk, cfg_addr, cfg_ren, 16#44#, cfg_rdata, rd);
        check(rd(1 downto 0) = "00", "PMCSR PowerState = D0");

        -- 8. MSI-X Capability (0x50): ID=0x11, Next=0x00
        cfg_read(clk, cfg_addr, cfg_ren, 16#50#, cfg_rdata, rd);
        check(rd(7 downto 0) = x"11", "MSI-X Cap ID = 0x11");
        check(rd(15 downto 8) = x"00", "MSI-X Next = 0x00 (end)");
        check(rd(26 downto 16) = std_logic_vector(to_unsigned(AHCI_MSIX_TABLE_SIZE - 1, 11)),
              "MSI-X table size");

        -- 8b. MSI-X Table Offset/BIR
        cfg_read(clk, cfg_addr, cfg_ren, 16#54#, cfg_rdata, rd);
        check(rd(2 downto 0) = "000", "MSI-X Table BIR = BAR0");

        -- 8c. MSI-X PBA Offset/BIR
        cfg_read(clk, cfg_addr, cfg_ren, 16#58#, cfg_rdata, rd);
        check(rd(2 downto 0) = "000", "MSI-X PBA BIR = BAR0");

        -- 9. BAR0 sizing: write 0xFFFFFFFF, read back mask
        cfg_write(clk, cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  16#10#, x"FFFFFFFF", "1111");
        cfg_read(clk, cfg_addr, cfg_ren, 16#10#, cfg_rdata, rd);
        check(rd = AHCI_BAR0_MASK, "BAR0 mask = 0xFFFFF000");

        -- 10. BAR0 address assignment
        cfg_write(clk, cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  16#10#, x"82000000", "1111");
        cfg_read(clk, cfg_addr, cfg_ren, 16#10#, cfg_rdata, rd);
        check(rd(31 downto 12) = x"82000", "BAR0 addr = 0x82000xxx");

        -- 11. Command register: enable MEM + Bus Master
        cfg_write(clk, cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  16#04#, x"00000006", "0011");
        check(bar0_enabled = '1', "bar0_enabled after MEM_EN");
        check(bus_master_en = '1', "bus_master_en after BM_EN");

        -- 12. MSI-X enable + function mask
        check(msix_enable = '0', "MSI-X disabled initially");
        cfg_write(clk, cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  16#50#, x"80000000", "1000");  -- MSI-X enable (bit 31)
        check(msix_enable = '1', "MSI-X enabled");
        check(msix_func_mask = '0', "Function mask clear");

        -- 12b. MSI-X function mask
        cfg_write(clk, cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  16#50#, x"C0000000", "1000");  -- enable + func_mask
        check(msix_func_mask = '1', "Function mask set");

        report "=== ALL PCI AHCI CFG TESTS PASSED ===" severity note;
        wait for 10 ns;
        std.env.stop(0);
    end process;
end architecture sim;
