-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_dmem_dma.vhd
-- Standard: VHDL-2008
-- Thin wrapper around dmem_dma_engine for AHCI FIS writes.
-- Translates dword-based trigger to max_idx-based trigger.
-- No burst splitter, WSTRB support enabled.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.app_dmem_pkg.all;

entity ahci_dmem_dma is
    generic (
        G_ADDR_WIDTH       : positive := 64;
        G_DATA_WIDTH       : positive := 128;
        G_MEM_ADDR_WIDTH   : positive := 12;
        G_MAX_DWORDS_WIDTH : positive := 5
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Trigger interface (from app_core)
        trigger_valid   : in  std_logic;
        trigger_ready   : out std_logic;
        trigger_addr    : in  std_logic_vector(G_ADDR_WIDTH-1 downto 0);
        trigger_dwords  : in  std_logic_vector(G_MAX_DWORDS_WIDTH-1 downto 0);

        -- Done pulse (to app_core)
        done            : out std_logic;
        done_error      : out std_logic;

        -- DMEM read port (from app_core)
        dmem_rd_addr    : out std_logic_vector(G_MEM_ADDR_WIDTH-1 downto 0);
        dmem_rd_data    : in  std_logic_vector(G_DATA_WIDTH-1 downto 0);
        dmem_base       : in  std_logic_vector(G_MEM_ADDR_WIDTH-1 downto 0);

        -- DMA arbiter FIS write channel
        dma_req         : out std_logic;
        dma_addr        : out std_logic_vector(G_ADDR_WIDTH-1 downto 0);
        dma_len         : out std_logic_vector(7 downto 0);
        dma_grant       : in  std_logic;
        dma_wr_data     : out std_logic_vector(G_DATA_WIDTH-1 downto 0);
        dma_wr_strb     : out std_logic_vector(G_DATA_WIDTH/8-1 downto 0);
        dma_wr_valid    : out std_logic;
        dma_wr_last     : out std_logic;
        dma_wr_ready    : in  std_logic;

        -- Write response error (from arbiter BRESP)
        dma_wr_resp_err : in  std_logic
    );
end entity ahci_dmem_dma;

architecture rtl of ahci_dmem_dma is

    -- Pass trigger_dwords directly as trigger_max_idx.
    -- With G_IDX_IS_DWORDS=true, the engine interprets this as a dword count
    -- and computes beats = ceil(dwords/4), WSTRB from dwords(1:0).

begin

    u_engine : entity work.dmem_dma_engine
        generic map (
            G_ADDR_WIDTH         => G_ADDR_WIDTH,
            G_DATA_WIDTH         => G_DATA_WIDTH,
            G_MEM_ADDR_WIDTH     => G_MEM_ADDR_WIDTH,
            G_MAX_IDX_WIDTH      => G_MAX_DWORDS_WIDTH,
            G_USE_BURST_SPLITTER => false,
            G_IDX_IS_DWORDS      => true
        )
        port map (
            clk             => clk,
            rst             => rst,
            trigger_valid   => trigger_valid,
            trigger_ready   => trigger_ready,
            trigger_addr    => trigger_addr,
            trigger_max_idx => trigger_dwords,
            done            => done,
            done_error      => done_error,
            dmem_rd_addr    => dmem_rd_addr,
            dmem_rd_data    => dmem_rd_data,
            dmem_base       => dmem_base,
            -- req/grant interface (active)
            dma_req         => dma_req,
            dma_addr        => dma_addr,
            dma_len         => dma_len,
            dma_grant       => dma_grant,
            dma_wr_data     => dma_wr_data,
            dma_wr_strb     => dma_wr_strb,
            dma_wr_valid    => dma_wr_valid,
            dma_wr_last     => dma_wr_last,
            dma_wr_ready    => dma_wr_ready,
            dma_wr_resp_err => dma_wr_resp_err,
            -- burst splitter interface (tied off internally)
            dma_req_valid   => open,
            dma_req_addr    => open,
            dma_req_len     => open,
            dma_req_ready   => '0',
            dma_data_valid  => open,
            dma_data        => open,
            dma_data_last   => open,
            dma_data_ready  => '0',
            dma_bresp_valid => '0',
            dma_bresp_error => '0',
            dma_bresp_ready => open
        );

end architecture rtl;
