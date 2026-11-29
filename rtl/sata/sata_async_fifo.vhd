-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_async_fifo.vhd
-- Standard: VHDL-2008
-- Async FIFO for PHY RX clock domain crossing
-- Uses gray-coded pointers for safe CDC

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.safe_numeric_pkg.all;

entity sata_async_fifo is
    generic (
        G_DATA_WIDTH : natural := 37;     -- 32 data + 4 charisk + 1 valid
        G_DEPTH_LOG2 : natural := 4       -- 16 entries
    );
    port (
        -- Write side (PHY RX clock domain)
        wr_clk      : in  std_logic;
        wr_rst      : in  std_logic;
        wr_en       : in  std_logic;
        wr_data     : in  std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        wr_full     : out std_logic;

        -- Read side (system clock domain)
        rd_clk      : in  std_logic;
        rd_rst      : in  std_logic;
        rd_en       : in  std_logic;
        rd_data     : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        rd_empty    : out std_logic
    );
end entity sata_async_fifo;

architecture rtl of sata_async_fifo is

    constant DEPTH : natural := 2 ** G_DEPTH_LOG2;

    -- Memory
    type mem_t is array (0 to DEPTH - 1) of std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal mem : mem_t := (others => (others => '0'));

    -- Write pointer (binary and gray)
    signal wr_ptr_bin   : unsigned(G_DEPTH_LOG2 downto 0) := (others => '0');
    signal wr_ptr_gray  : std_logic_vector(G_DEPTH_LOG2 downto 0) := (others => '0');

    -- Read pointer (binary and gray)
    signal rd_ptr_bin   : unsigned(G_DEPTH_LOG2 downto 0) := (others => '0');
    signal rd_ptr_gray  : std_logic_vector(G_DEPTH_LOG2 downto 0) := (others => '0');

    -- Synchronized pointers (2FF CDC)
    signal wr_ptr_gray_rd_sync : std_logic_vector(G_DEPTH_LOG2 downto 0) := (others => '0');
    signal wr_ptr_gray_rd_meta : std_logic_vector(G_DEPTH_LOG2 downto 0) := (others => '0');
    signal rd_ptr_gray_wr_sync : std_logic_vector(G_DEPTH_LOG2 downto 0) := (others => '0');
    signal rd_ptr_gray_wr_meta : std_logic_vector(G_DEPTH_LOG2 downto 0) := (others => '0');

    -- Full/empty flags
    signal full_i  : std_logic := '0';
    signal empty_i : std_logic := '1';

    -- Synthesis attributes for synchronizer registers
    attribute ASYNC_REG : string;
    attribute ASYNC_REG of wr_ptr_gray_rd_meta : signal is "TRUE";
    attribute ASYNC_REG of wr_ptr_gray_rd_sync : signal is "TRUE";
    attribute ASYNC_REG of rd_ptr_gray_wr_meta : signal is "TRUE";
    attribute ASYNC_REG of rd_ptr_gray_wr_sync : signal is "TRUE";

    -- Binary to gray conversion
    function bin_to_gray(b : unsigned) return std_logic_vector is
    begin
        return std_logic_vector(b xor shift_right(b, 1));
    end function;

begin

    wr_full  <= full_i;
    rd_empty <= empty_i;

    -- Write side logic
    process(wr_clk)
    begin
        if rising_edge(wr_clk) then
            if wr_rst = '1' then
                wr_ptr_bin  <= (others => '0');
                wr_ptr_gray <= (others => '0');
            else
                if wr_en = '1' and full_i = '0' then
                    mem(safe_to_nat(wr_ptr_bin(G_DEPTH_LOG2 - 1 downto 0))) <= wr_data;
                    wr_ptr_bin  <= wr_ptr_bin + 1;
                    wr_ptr_gray <= bin_to_gray(wr_ptr_bin + 1);
                end if;
            end if;
        end if;
    end process;

    -- Read side logic
    process(rd_clk)
    begin
        if rising_edge(rd_clk) then
            if rd_rst = '1' then
                rd_ptr_bin  <= (others => '0');
                rd_ptr_gray <= (others => '0');
            else
                if rd_en = '1' and empty_i = '0' then
                    rd_ptr_bin  <= rd_ptr_bin + 1;
                    rd_ptr_gray <= bin_to_gray(rd_ptr_bin + 1);
                end if;
            end if;
        end if;
    end process;

    -- Read data (combinational, registered by consumer)
    rd_data <= mem(safe_to_nat(rd_ptr_bin(G_DEPTH_LOG2 - 1 downto 0)));

    -- Synchronize write pointer to read domain (2FF)
    process(rd_clk)
    begin
        if rising_edge(rd_clk) then
            if rd_rst = '1' then
                wr_ptr_gray_rd_meta <= (others => '0');
                wr_ptr_gray_rd_sync <= (others => '0');
            else
                wr_ptr_gray_rd_meta <= wr_ptr_gray;
                wr_ptr_gray_rd_sync <= wr_ptr_gray_rd_meta;
            end if;
        end if;
    end process;

    -- Synchronize read pointer to write domain (2FF)
    process(wr_clk)
    begin
        if rising_edge(wr_clk) then
            if wr_rst = '1' then
                rd_ptr_gray_wr_meta <= (others => '0');
                rd_ptr_gray_wr_sync <= (others => '0');
            else
                rd_ptr_gray_wr_meta <= rd_ptr_gray;
                rd_ptr_gray_wr_sync <= rd_ptr_gray_wr_meta;
            end if;
        end if;
    end process;

    -- Full detection (write domain): both MSBs individually differ, rest same
    -- (standard Cummings gray-code FIFO full check)
    full_i <= '1' when wr_ptr_gray(G_DEPTH_LOG2) /= rd_ptr_gray_wr_sync(G_DEPTH_LOG2) and
                        wr_ptr_gray(G_DEPTH_LOG2 - 1) /= rd_ptr_gray_wr_sync(G_DEPTH_LOG2 - 1) and
                        wr_ptr_gray(G_DEPTH_LOG2 - 2 downto 0) =
                        rd_ptr_gray_wr_sync(G_DEPTH_LOG2 - 2 downto 0)
              else '0';

    -- Empty detection (read domain): pointers equal in gray code
    empty_i <= '1' when rd_ptr_gray = wr_ptr_gray_rd_sync else '0';

end architecture rtl;
