-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_ahci_port_regs.vhd
-- Standard: VHDL-2008
-- Testbench for AHCI per-port register semantics (W1C, RW1S, RO fields)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;

entity tb_ahci_port_regs is
end entity tb_ahci_port_regs;

architecture sim of tb_ahci_port_regs is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Register interface
    signal reg_addr    : std_logic_vector(6 downto 0) := (others => '0');
    signal reg_wr_en   : std_logic := '0';
    signal reg_rd_en   : std_logic := '0';
    signal reg_wr_data : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_rd_data : std_logic_vector(31 downto 0);

    -- Control outputs
    signal clb_base    : std_logic_vector(63 downto 0);
    signal fb_base     : std_logic_vector(63 downto 0);
    signal cmd_start   : std_logic;
    signal cmd_fre     : std_logic;
    signal cmd_clo     : std_logic;
    signal cmd_pod     : std_logic;
    signal cmd_sud     : std_logic;
    signal sctl_det    : std_logic_vector(3 downto 0);
    signal sctl_spd    : std_logic_vector(3 downto 0);
    signal sctl_ipm    : std_logic_vector(3 downto 0);
    signal ie_mask     : std_logic_vector(31 downto 0);

    -- Status inputs
    signal cmd_cr_in   : std_logic := '0';
    signal cmd_fr_in   : std_logic := '0';
    signal cmd_ccs_in  : std_logic_vector(4 downto 0) := (others => '0');
    signal tfd_sts_in  : std_logic_vector(7 downto 0) := x"00";
    signal tfd_err_in  : std_logic_vector(7 downto 0) := x"00";
    signal sig_in      : std_logic_vector(31 downto 0) := x"FFFFFFFF";
    signal ssts_det_in : std_logic_vector(3 downto 0) := "0000";
    signal ssts_spd_in : std_logic_vector(3 downto 0) := "0000";
    signal ssts_ipm_in : std_logic_vector(3 downto 0) := "0000";
    signal serr_in     : std_logic_vector(31 downto 0) := (others => '0');

    -- CI interface
    signal ci_set      : std_logic_vector(31 downto 0) := (others => '0');
    signal ci_clear    : std_logic_vector(31 downto 0) := (others => '0');
    signal ci_out      : std_logic_vector(31 downto 0);

    -- IS interface
    signal is_set      : std_logic_vector(31 downto 0) := (others => '0');
    signal is_out      : std_logic;

    -- SACT interface
    signal sact_clear  : std_logic_vector(31 downto 0) := (others => '0');
    signal sact_out    : std_logic_vector(31 downto 0);

    -- CLO
    signal clo_clear_bsy : std_logic := '0';

    signal test_done : boolean := false;

    -- Test helpers
    procedure reg_write(
        signal addr_s  : out std_logic_vector(6 downto 0);
        signal data_s  : out std_logic_vector(31 downto 0);
        signal wr_en_s : out std_logic;
        addr           : natural;
        data           : std_logic_vector(31 downto 0)
    ) is
    begin
        addr_s  <= std_logic_vector(to_unsigned(addr, 7));
        data_s  <= data;
        wr_en_s <= '1';
        wait until rising_edge(clk);
        wr_en_s <= '0';
        wait until rising_edge(clk);
    end procedure;

    procedure reg_read(
        signal addr_s  : out std_logic_vector(6 downto 0);
        signal rd_en_s : out std_logic;
        signal rd_data : in  std_logic_vector(31 downto 0);
        addr           : natural;
        result         : out std_logic_vector(31 downto 0)
    ) is
    begin
        addr_s  <= std_logic_vector(to_unsigned(addr, 7));
        rd_en_s <= '1';
        wait until rising_edge(clk);
        rd_en_s <= '0';
        wait until rising_edge(clk);
        result := rd_data;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    u_dut : entity work.ahci_regs_port
        generic map (
            G_PORT_NUM => 0
        )
        port map (
            clk          => clk,
            rst          => rst,
            reg_addr     => reg_addr,
            reg_wr_en    => reg_wr_en,
            reg_rd_en    => reg_rd_en,
            reg_wr_data  => reg_wr_data,
            reg_rd_data  => reg_rd_data,
            clb_base     => clb_base,
            fb_base      => fb_base,
            cmd_start    => cmd_start,
            cmd_fre      => cmd_fre,
            cmd_clo      => cmd_clo,
            cmd_pod      => cmd_pod,
            cmd_sud      => cmd_sud,
            sctl_det     => sctl_det,
            sctl_spd     => sctl_spd,
            sctl_ipm     => sctl_ipm,
            ie_mask      => ie_mask,
            cmd_pma      => open,
            fbs_en       => open,
            fbs_dev      => open,
            fbs_sde_in   => '0',
            fbs_dwe_in   => "0000",
            fbs_dec_pulse=> open,
            cmd_icc      => open,
            cmd_alpe     => open,
            cmd_asp      => open,
            cmd_apste    => open,
            icc_clear    => '0',
            ipm_status_in=> "0000",
            cmd_cr_in    => cmd_cr_in,
            cmd_fr_in    => cmd_fr_in,
            cmd_ccs_in   => cmd_ccs_in,
            tfd_sts_in   => tfd_sts_in,
            tfd_err_in   => tfd_err_in,
            sig_in       => sig_in,
            ssts_det_in  => ssts_det_in,
            ssts_spd_in  => ssts_spd_in,
            ssts_ipm_in  => ssts_ipm_in,
            serr_in      => serr_in,
            ci_set       => ci_set,
            ci_clear     => ci_clear,
            ci_out       => ci_out,
            is_set       => is_set,
            is_out       => is_out,
            clo_clear_bsy_in => clo_clear_bsy,
            sact_clear   => sact_clear,
            sact_out     => sact_out
        );

    main : process
        variable read_data : std_logic_vector(31 downto 0);
    begin
        report "AHCI Per-Port Registers Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -- Test 1: PxCLB/PxCLBU (RW, 1KB aligned)
        report "Test 1: Command List Base Address";
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxCLB, x"DEADBEEF");
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxCLBU, x"12345678");
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxCLB, read_data);
        assert read_data = x"DEADBEEF"
            report "PxCLB write failed" severity error;
        -- Check alignment (lower 10 bits forced to 0 in output)
        assert clb_base(9 downto 0) = "0000000000"
            report "CLB base not 1KB aligned" severity error;

        -- Test 2: PxIS (W1C semantics)
        report "Test 2: PxIS W1C semantics";
        -- Set some IS bits via HW
        is_set <= x"0000000F";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        is_set <= (others => '0');
        wait until rising_edge(clk);
        -- Read IS
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxIS, read_data);
        assert read_data(3 downto 0) = "1111"
            report "PxIS HW set failed" severity error;
        -- Write 1 to clear bit 0 and 2
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxIS, x"00000005");
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxIS, read_data);
        assert read_data(3 downto 0) = "1010"
            report "PxIS W1C failed" severity error;

        -- Test 3: PxIE (RW)
        report "Test 3: PxIE RW";
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxIE, x"C00000FF");
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxIE, read_data);
        assert read_data = x"C00000FF"
            report "PxIE RW failed" severity error;

        -- Test 4: PxCI (RW1S / HW clear)
        report "Test 4: PxCI RW1S";
        -- Software writes 1 to set bits
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxCI, x"0000000F");
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxCI, read_data);
        assert read_data(3 downto 0) = "1111"
            report "PxCI set failed" severity error;
        -- HW clears bits 1 and 3
        ci_clear <= x"0000000A";
        wait until rising_edge(clk);
        ci_clear <= (others => '0');
        wait until rising_edge(clk);
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxCI, read_data);
        assert read_data(3 downto 0) = "0101"
            report "PxCI HW clear failed" severity error;

        -- Test 5: PxTFD (RO from HW)
        report "Test 5: PxTFD RO";
        tfd_sts_in <= x"50";  -- DRDY=1, DSC=1
        tfd_err_in <= x"AB";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxTFD, read_data);
        assert read_data(7 downto 0) = x"50"
            report "PxTFD STS mismatch" severity error;
        assert read_data(15 downto 8) = x"AB"
            report "PxTFD ERR mismatch" severity error;

        -- Test 6: PxSIG (RO from HW)
        report "Test 6: PxSIG RO";
        sig_in <= x"EB140101";  -- ATAPI signature
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxSIG, read_data);
        assert read_data = x"EB140101"
            report "PxSIG mismatch" severity error;

        -- Test 7: PxSSTS (RO from HW)
        report "Test 7: PxSSTS RO";
        ssts_det_in <= DET_DEV_PHY_COMM;  -- Device present
        ssts_spd_in <= SPD_GEN1;          -- Gen1 speed
        ssts_ipm_in <= IPM_ACTIVE;        -- Active
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxSSTS, read_data);
        assert read_data(3 downto 0) = DET_DEV_PHY_COMM
            report "PxSSTS DET mismatch" severity error;
        assert read_data(7 downto 4) = SPD_GEN1
            report "PxSSTS SPD mismatch" severity error;
        assert read_data(11 downto 8) = IPM_ACTIVE
            report "PxSSTS IPM mismatch" severity error;

        -- Test 8: PxSERR (W1C, HW can set)
        report "Test 8: PxSERR W1C";
        serr_in <= x"00010F03";  -- Set some error bits
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        serr_in <= (others => '0');
        wait until rising_edge(clk);
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxSERR, read_data);
        assert (read_data and x"00010F03") = x"00010F03"
            report "PxSERR HW set failed" severity error;
        -- W1C: clear some bits
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxSERR, x"00000F01");
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxSERR, read_data);
        assert (read_data and x"00000F01") = x"00000000"
            report "PxSERR W1C failed" severity error;

        -- Test 9: PxCMD (RW bits + RO bits)
        report "Test 9: PxCMD RW and RO";
        -- Set ST, FRE
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxCMD, x"00000011");
        assert cmd_start = '1'
            report "PxCMD.ST not set" severity error;
        assert cmd_fre = '1'
            report "PxCMD.FRE not set" severity error;
        -- Set CR and FR from HW (should appear in read)
        cmd_cr_in <= '1';
        cmd_fr_in <= '1';
        cmd_ccs_in <= "01010";  -- Command slot 10
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxCMD, read_data);
        assert read_data(PxCMD_CR) = '1'
            report "PxCMD.CR not reflected" severity error;
        assert read_data(PxCMD_FR) = '1'
            report "PxCMD.FR not reflected" severity error;
        assert read_data(PxCMD_CCS_HI downto PxCMD_CCS_LO) = "01010"
            report "PxCMD.CCS mismatch" severity error;

        -- Test 10: is_out interrupt pending logic
        report "Test 10: Interrupt pending";
        -- Set IS bit with matching IE -> interrupt should be pending
        is_set <= x"00000001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        is_set <= (others => '0');
        wait until rising_edge(clk);
        -- IE already has bit 0 set from earlier test (x"C00000FF")
        assert is_out = '1'
            report "Interrupt not pending when IS and IE match" severity error;
        -- Clear IE bit 0
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxIE, x"C00000FE");
        wait until rising_edge(clk);
        assert is_out = '0'
            report "Interrupt still pending after IE cleared" severity error;

        -- Test 11: CLO clears BSY/DRQ in TFD and self-clears CLO
        report "Test 11: CLO clears BSY/DRQ";
        -- Set TFD with BSY and DRQ set
        tfd_sts_in <= x"88";  -- BSY=1, DRQ=1 (bits 7 and 3)
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxTFD, read_data);
        assert read_data(7) = '1'
            report "TFD.BSY should be set before CLO" severity error;
        assert read_data(3) = '1'
            report "TFD.DRQ should be set before CLO" severity error;

        -- Write CLO bit in PxCMD (bit 3)
        reg_write(reg_addr, reg_wr_data, reg_wr_en, AHCI_PxCMD, x"00000008");
        -- Assert clo_clear_bsy from FSM
        clo_clear_bsy <= '1';
        wait until rising_edge(clk);
        clo_clear_bsy <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Verify BSY and DRQ cleared in TFD
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxTFD, read_data);
        assert read_data(7) = '0'
            report "TFD.BSY should be cleared by CLO" severity error;
        assert read_data(3) = '0'
            report "TFD.DRQ should be cleared by CLO" severity error;

        -- Verify CLO self-cleared in PxCMD
        reg_read(reg_addr, reg_rd_en, reg_rd_data, AHCI_PxCMD, read_data);
        assert read_data(3) = '0'
            report "CLO should self-clear after assertion" severity error;

        report "All per-port register tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
