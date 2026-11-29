-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_irq_agg.vhd
-- Standard: VHDL-2008
-- Interrupt aggregation: IS/PxIS to single MSI output

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;

entity ahci_irq_agg is
    generic (
        G_NUM_PORTS : natural := 4
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Global interrupt enable
        ghc_ie          : in  std_logic;

        -- Per-port interrupt status (from port registers)
        port0_is        : in  std_logic_vector(31 downto 0);
        port0_ie        : in  std_logic_vector(31 downto 0);
        port1_is        : in  std_logic_vector(31 downto 0);
        port1_ie        : in  std_logic_vector(31 downto 0);
        port2_is        : in  std_logic_vector(31 downto 0);
        port2_ie        : in  std_logic_vector(31 downto 0);
        port3_is        : in  std_logic_vector(31 downto 0);
        port3_ie        : in  std_logic_vector(31 downto 0);

        -- Global IS register (for reading)
        global_is       : out std_logic_vector(31 downto 0);

        -- Aggregated interrupt output to MSI engine
        irq_pending     : out std_logic
    );
end entity ahci_irq_agg;

architecture rtl of ahci_irq_agg is

    -- Per-port interrupt pending
    signal port0_pending : std_logic := '0';
    signal port1_pending : std_logic := '0';
    signal port2_pending : std_logic := '0';
    signal port3_pending : std_logic := '0';

    -- Global IS register
    signal global_is_r   : std_logic_vector(31 downto 0) := (others => '0');

    -- Aggregated pending
    signal any_pending   : std_logic := '0';

begin

    -- Output assignments
    global_is   <= global_is_r;
    irq_pending <= any_pending and ghc_ie;

    -- Interrupt aggregation
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                port0_pending <= '0';
                port1_pending <= '0';
                port2_pending <= '0';
                port3_pending <= '0';
                global_is_r   <= (others => '0');
                any_pending   <= '0';
            else
                -- Per-port: IS bits that have corresponding IE bits set
                port0_pending <= '1' when (port0_is and port0_ie) /= x"00000000" else '0';
                port1_pending <= '1' when (port1_is and port1_ie) /= x"00000000" else '0';
                port2_pending <= '1' when (port2_is and port2_ie) /= x"00000000" else '0';
                port3_pending <= '1' when (port3_is and port3_ie) /= x"00000000" else '0';

                -- Build global IS (one bit per port)
                global_is_r <= (others => '0');
                global_is_r(0) <= port0_pending;
                global_is_r(1) <= port1_pending;
                global_is_r(2) <= port2_pending;
                global_is_r(3) <= port3_pending;

                -- Any port has pending interrupt
                any_pending <= port0_pending or port1_pending or port2_pending or port3_pending;
            end if;
        end if;
    end process;

end architecture rtl;
