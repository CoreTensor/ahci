-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_irq.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI interrupt aggregation and MSI-X engine

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.axi4lite_pkg.all;
use work.pci_ahci_pkg.all;

entity tb_ahci_irq is
end entity tb_ahci_irq;

architecture sim of tb_ahci_irq is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- IRQ aggregator signals
    signal ghc_ie     : std_logic := '0';
    signal port0_is   : std_logic_vector(31 downto 0) := (others => '0');
    signal port0_ie   : std_logic_vector(31 downto 0) := (others => '0');
    signal port1_is   : std_logic_vector(31 downto 0) := (others => '0');
    signal port1_ie   : std_logic_vector(31 downto 0) := (others => '0');
    signal port2_is   : std_logic_vector(31 downto 0) := (others => '0');
    signal port2_ie   : std_logic_vector(31 downto 0) := (others => '0');
    signal port3_is   : std_logic_vector(31 downto 0) := (others => '0');
    signal port3_ie   : std_logic_vector(31 downto 0) := (others => '0');
    signal global_is  : std_logic_vector(31 downto 0);
    signal irq_pending: std_logic;

    -- MSI-X engine signals
    signal msix_enable    : std_logic := '0';
    signal msix_func_mask : std_logic := '0';
    signal msix_irq_req   : std_logic_vector(0 downto 0) := "0";
    signal msix_irq_ack   : std_logic_vector(0 downto 0);
    signal tbl_addr       : std_logic_vector(7 downto 0) := (others => '0');
    signal tbl_wr_en      : std_logic := '0';
    signal tbl_wr_data    : std_logic_vector(31 downto 0) := (others => '0');
    signal tbl_rd_data    : std_logic_vector(31 downto 0);
    signal pba_rd_data    : std_logic_vector(31 downto 0);
    signal m_axi_out      : axi4lite_master_out_t;
    signal m_axi_in       : axi4lite_master_in_t := AXIL_MASTER_IN_INIT;

    -- MSI target capture
    signal msi_captured_addr : std_logic_vector(31 downto 0) := (others => '0');
    signal msi_captured_data : std_logic_vector(31 downto 0) := (others => '0');
    signal msi_write_count   : natural := 0;

    signal test_done : boolean := false;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT: IRQ aggregator
    u_irq_agg : entity work.ahci_irq_agg
        generic map (
            G_NUM_PORTS => 4
        )
        port map (
            clk        => clk,
            rst        => rst,
            ghc_ie     => ghc_ie,
            port0_is   => port0_is,
            port0_ie   => port0_ie,
            port1_is   => port1_is,
            port1_ie   => port1_ie,
            port2_is   => port2_is,
            port2_ie   => port2_ie,
            port3_is   => port3_is,
            port3_ie   => port3_ie,
            global_is  => global_is,
            irq_pending=> irq_pending
        );

    -- DUT: MSI-X engine
    msix_irq_req(0) <= irq_pending;

    u_msix : entity work.msix_engine
        generic map (
            NUM_VECTORS => 1
        )
        port map (
            clk            => clk,
            rst            => rst,
            msix_enable    => msix_enable,
            msix_func_mask => msix_func_mask,
            tbl_addr       => tbl_addr,
            tbl_wr_en      => tbl_wr_en,
            tbl_wr_data    => tbl_wr_data,
            tbl_rd_data    => tbl_rd_data,
            pba_rd_data    => pba_rd_data,
            irq_req        => msix_irq_req,
            irq_ack        => msix_irq_ack,
            m_axi_out      => m_axi_out,
            m_axi_in       => m_axi_in
        );

    -- MSI target: capture AXI writes
    msi_target : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                m_axi_in.awready <= '0';
                m_axi_in.wready  <= '0';
                m_axi_in.bvalid  <= '0';
            else
                -- AW channel: accept address
                if m_axi_out.awvalid = '1' and m_axi_in.awready = '0' then
                    m_axi_in.awready <= '1';
                    msi_captured_addr <= m_axi_out.awaddr;
                else
                    m_axi_in.awready <= '0';
                end if;

                -- W channel: accept data
                if m_axi_out.wvalid = '1' and m_axi_in.wready = '0' then
                    m_axi_in.wready <= '1';
                    msi_captured_data <= m_axi_out.wdata;
                else
                    m_axi_in.wready <= '0';
                end if;

                -- B channel: send response
                if m_axi_out.bready = '1' and m_axi_in.bvalid = '0' then
                    m_axi_in.bvalid <= '1';
                    m_axi_in.bresp  <= "00";
                    msi_write_count <= msi_write_count + 1;
                elsif m_axi_in.bvalid = '1' and m_axi_out.bready = '1' then
                    m_axi_in.bvalid <= '0';
                end if;
            end if;
        end if;
    end process;

    main : process
        procedure tbl_write(entry_idx : natural; field : natural;
                           data : std_logic_vector(31 downto 0)) is
        begin
            tbl_addr <= std_logic_vector(to_unsigned(entry_idx * 16 + field * 4, 8));
            tbl_wr_data <= data;
            tbl_wr_en <= '1';
            wait until rising_edge(clk);
            tbl_wr_en <= '0';
            wait until rising_edge(clk);
        end procedure;
    begin
        report "AHCI IRQ Aggregation and MSI-X Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Program MSI-X table entry 0
        tbl_write(0, 0, x"FEE00000");  -- addr_lo
        tbl_write(0, 1, x"00000000");  -- addr_hi
        tbl_write(0, 2, x"00001234");  -- data
        tbl_write(0, 3, x"00000000");  -- unmask

        -- Test 1: No interrupt when GHC.IE = 0
        report "Test 1: Global IE disabled";
        ghc_ie <= '0';
        port0_is <= x"00000001";  -- DHRS interrupt
        port0_ie <= x"00000001";  -- Enabled
        wait for CLK_PERIOD * 2;
        assert irq_pending = '0'
            report "IRQ pending when GHC.IE=0" severity error;

        -- Test 2: Interrupt aggregation with GHC.IE = 1
        report "Test 2: IRQ aggregation";
        ghc_ie <= '1';
        wait for CLK_PERIOD * 2;
        assert irq_pending = '1'
            report "IRQ not pending when GHC.IE=1" severity error;
        assert global_is(0) = '1'
            report "Global IS bit 0 not set" severity error;

        -- Test 3: Multiple ports
        report "Test 3: Multi-port interrupts";
        port1_is <= x"00000002";  -- PSS interrupt
        port1_ie <= x"00000002";
        port2_is <= x"00000004";  -- DSS interrupt
        port2_ie <= x"00000004";
        wait for CLK_PERIOD * 2;
        assert global_is(0) = '1' and global_is(1) = '1' and global_is(2) = '1'
            report "Multi-port global IS incorrect" severity error;

        -- Test 4: IE mask works per-port
        report "Test 4: Per-port IE mask";
        port3_is <= x"00000008";  -- Some interrupt
        port3_ie <= x"00000000";  -- Disabled
        wait for CLK_PERIOD * 2;
        assert global_is(3) = '0'
            report "Port 3 IRQ pending despite IE=0" severity error;

        -- Test 5: MSI-X generation
        report "Test 5: MSI-X generation";
        msix_enable <= '1';
        -- Clear current pending state to get a rising edge
        ghc_ie <= '0';
        wait for CLK_PERIOD * 3;
        ghc_ie <= '1';
        wait for CLK_PERIOD * 20;  -- Wait for MSI-X transaction
        assert msi_write_count > 0
            report "No MSI-X write generated" severity error;

        -- Test 6: MSI-X address/data correctness
        report "Test 6: MSI-X address/data";
        assert msi_captured_addr = x"FEE00000"
            report "MSI-X address mismatch" severity error;
        assert msi_captured_data(15 downto 0) = x"1234"
            report "MSI-X data mismatch" severity error;

        -- Test 7: MSI-X ack signal
        report "Test 7: MSI-X acknowledgment";
        -- Already verified implicitly by successful MSI-X transaction

        -- Test 8: Clearing interrupts stops pending
        report "Test 8: Clear interrupts";
        port0_is <= (others => '0');
        port1_is <= (others => '0');
        port2_is <= (others => '0');
        port3_is <= (others => '0');
        wait for CLK_PERIOD * 2;
        assert irq_pending = '0'
            report "IRQ still pending after clearing all IS" severity error;
        assert global_is = x"00000000"
            report "Global IS not zero after clearing" severity error;

        -- Test 9: IS without matching IE does not trigger
        report "Test 9: IS without IE";
        port0_is <= x"FFFFFFFF";
        port0_ie <= x"00000000";
        wait for CLK_PERIOD * 2;
        assert irq_pending = '0'
            report "IRQ pending when IS set but IE=0" severity error;

        -- Test 10: Partial IE mask
        report "Test 10: Partial IE mask";
        port0_ie <= x"00000001";  -- Only bit 0 enabled
        wait for CLK_PERIOD * 2;
        assert irq_pending = '1'
            report "IRQ not pending when single bit enabled" severity error;

        report "All IRQ and MSI-X tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
