-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- app_dmem_pkg.vhd
-- Standard: VHDL-2008
-- APP DMEM region constants and elaboration-time initialization
-- FIS Receive Area layout matches AHCI 1.3.1 Section 4.2.1 byte offsets / 4
-- Pattern: npp_dmem_pkg.vhd

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.safe_numeric_pkg.all;

package app_dmem_pkg is

    constant APP_DMEM_SIZE_WORDS : positive := 4096;  -- 16KB = 4096 x 32-bit

    -- DMEM region base addresses (32-bit word addresses = AHCI byte offset / 4)
    constant DMEM_DSFIS_BASE   : natural := 16#0000#;  -- DMA Setup FIS, offset 0x00, 7 dwords
    constant DMEM_PSFIS_BASE   : natural := 16#0008#;  -- PIO Setup FIS, offset 0x20, 5 dwords
    constant DMEM_RFIS_BASE    : natural := 16#0010#;  -- D2H Register FIS, offset 0x40, 5 dwords
    constant DMEM_SDBFIS_BASE  : natural := 16#0016#;  -- Set Device Bits, offset 0x58, 2 dwords
    constant DMEM_UFIS_BASE    : natural := 16#0018#;  -- Unknown FIS, offset 0x60, 16 dwords
    constant DMEM_SCRATCH_BASE : natural := 16#0028#;  -- General workspace

    type dmem_t is array (0 to APP_DMEM_SIZE_WORDS-1) of std_logic_vector(31 downto 0);

    function init_app_dmem return dmem_t;

    -- Safe integer conversion for GHDL delta-0 metavalue safety
    function safe_to_int(v : unsigned) return natural;
    function safe_to_int(v : std_logic_vector) return natural;

end package app_dmem_pkg;

package body app_dmem_pkg is

    function init_app_dmem return dmem_t is
        variable mem : dmem_t := (others => (others => '0'));
    begin
        return mem;
    end function;

    function safe_to_int(v : unsigned) return natural is
    begin
        return safe_to_nat(v);
    end function;

    function safe_to_int(v : std_logic_vector) return natural is
    begin
        return safe_to_nat(v);
    end function;

end package body app_dmem_pkg;
