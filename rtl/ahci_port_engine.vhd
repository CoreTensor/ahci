-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_port_engine.vhd
-- Standard: VHDL-2008
-- Per-port command execution coordinator
-- Integrates microcode engine (app_core), PRDT DMA engine, and width converter.
-- The app_core replaces the former hardwired FSM with an RV32I microcode engine
-- that handles command dispatch, FIS construction, NCQ tag management, and
-- error recovery in firmware.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;
use work.app_dmem_pkg.all;

entity ahci_port_engine is
    generic (
        G_PORT_NUM : natural := 0
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Enable from port FSM
        enable          : in  std_logic;
        busy            : out std_logic;

        -- Register interface
        clb_base        : in  std_logic_vector(63 downto 0);
        fb_base         : in  std_logic_vector(63 downto 0);
        ci_set          : in  std_logic_vector(31 downto 0);
        ci_clear        : out std_logic_vector(31 downto 0);
        sact_in         : in  std_logic_vector(31 downto 0);
        sact_clear      : out std_logic_vector(31 downto 0);
        current_slot    : out std_logic_vector(4 downto 0);

        -- Interrupt interface
        is_dhrs         : out std_logic;  -- D2H Register FIS received
        is_pss          : out std_logic;  -- PIO Setup FIS received
        is_dss          : out std_logic;  -- DMA Setup FIS received
        is_sdbs         : out std_logic;  -- Set Device Bits received
        is_dps          : out std_logic;  -- Descriptor Processed
        is_tfes         : out std_logic;  -- Task File Error

        -- Task File Data output
        tfd_sts         : out std_logic_vector(7 downto 0);
        tfd_err         : out std_logic_vector(7 downto 0);

        -- Device signature output
        sig_out         : out std_logic_vector(31 downto 0);

        -- SATA interface (to link layer via command execution)
        sata_link_ready : in  std_logic;

        -- FIS TX interface
        fis_tx_h2d_valid: out std_logic;
        fis_tx_h2d_ready: in  std_logic;
        fis_tx_h2d      : out fis_reg_h2d_t;

        -- FIS RX interface
        fis_rx_d2h_valid: in  std_logic;
        fis_rx_d2h      : in  fis_reg_d2h_t;
        fis_rx_pio_valid: in  std_logic;
        fis_rx_pio      : in  fis_pio_setup_t;
        fis_rx_sdb_valid: in  std_logic;
        fis_rx_sdb      : in  fis_dev_bits_t;
        fis_rx_dma_act  : in  std_logic;

        -- Raw FIS input (for unknown FIS capture)
        raw_fis_data    : in  std_logic_vector(31 downto 0);
        raw_fis_valid   : in  std_logic;
        raw_fis_first   : in  std_logic;
        raw_fis_last    : in  std_logic;

        -- Data interface (to/from SATA layer)
        data_tx_valid   : out std_logic;
        data_tx_data    : out std_logic_vector(31 downto 0);
        data_tx_last    : out std_logic;
        data_tx_ready   : in  std_logic;

        data_rx_valid   : in  std_logic;
        data_rx_data    : in  std_logic_vector(31 downto 0);
        data_rx_first   : in  std_logic;
        data_rx_last    : in  std_logic;
        data_rx_ready   : out std_logic;

        -- Port Multiplier / FBS
        pma             : in  std_logic;
        fbs_en          : in  std_logic;
        fbs_dev         : in  std_logic_vector(3 downto 0);
        fbs_sde_set     : out std_logic;
        fbs_dwe_out     : out std_logic_vector(3 downto 0);
        is_ipms         : out std_logic;

        -- Power Management
        cmd_icc         : in  std_logic_vector(3 downto 0);
        cmd_alpe        : in  std_logic;
        cmd_asp         : in  std_logic;
        cmd_apste       : in  std_logic;
        sctl_ipm_in     : in  std_logic_vector(3 downto 0);
        pm_req_type     : out std_logic_vector(1 downto 0);
        pm_req_valid    : out std_logic;
        pm_req_ack      : in  std_logic;
        pm_req_nak      : in  std_logic;
        dev_pm_req_valid: in  std_logic;
        dev_pm_req_type : in  std_logic_vector(1 downto 0);
        dev_pm_accept   : out std_logic;
        dev_pm_reject   : out std_logic;
        pm_active       : in  std_logic;
        pm_wake         : in  std_logic;
        ipm_out         : out std_logic_vector(3 downto 0);
        icc_clear       : out std_logic;

        -- DMA interface (to arbiter)
        dma_cmd_req     : out std_logic;
        dma_cmd_addr    : out std_logic_vector(63 downto 0);
        dma_cmd_len     : out std_logic_vector(7 downto 0);
        dma_cmd_grant   : in  std_logic;
        dma_cmd_data    : in  std_logic_vector(127 downto 0);
        dma_cmd_valid   : in  std_logic;
        dma_cmd_last    : in  std_logic;
        dma_cmd_rresp_err : in  std_logic;

        dma_prdt_req    : out std_logic;
        dma_prdt_addr   : out std_logic_vector(63 downto 0);
        dma_prdt_len    : out std_logic_vector(8 downto 0);
        dma_prdt_is_write: out std_logic;
        dma_prdt_wr_strb_out : out std_logic_vector(15 downto 0);
        dma_prdt_grant  : in  std_logic;
        dma_prdt_rd_data: in  std_logic_vector(127 downto 0);
        dma_prdt_rd_valid: in std_logic;
        dma_prdt_rd_last: in  std_logic;
        dma_prdt_rd_ready: out std_logic;
        dma_prdt_wr_data: out std_logic_vector(127 downto 0);
        dma_prdt_wr_valid: out std_logic;
        dma_prdt_wr_last: out std_logic;
        dma_prdt_wr_ready: in std_logic;
        dma_prdt_rresp_err : in  std_logic;
        dma_prdt_wr_bresp_valid : in  std_logic;
        dma_prdt_wr_bresp_err   : in  std_logic;

        -- DMEM DMA FIS write channel (to arbiter via top)
        dma_fis_req     : out std_logic;
        dma_fis_addr    : out std_logic_vector(63 downto 0);
        dma_fis_len     : out std_logic_vector(7 downto 0);
        dma_fis_grant   : in  std_logic;
        dma_fis_wr_data : out std_logic_vector(127 downto 0);
        dma_fis_wr_strb : out std_logic_vector(15 downto 0);
        dma_fis_wr_valid: out std_logic;
        dma_fis_wr_last : out std_logic;
        dma_fis_wr_ready: in  std_logic;
        dma_fis_wr_resp_err : in std_logic
    );
end entity ahci_port_engine;

architecture rtl of ahci_port_engine is

    -- app_core control signals
    signal core_run     : std_logic;
    signal core_halted  : std_logic;

    -- PRDT interface from app_core to PRDT engine
    signal core_prdt_start     : std_logic;
    signal core_prdt_base      : std_logic_vector(63 downto 0);
    signal core_prdt_count     : std_logic_vector(15 downto 0);
    signal core_prdt_direction : std_logic;
    signal prdt_done_i         : std_logic;
    signal prdt_error_i        : std_logic;
    signal prdt_bytes_xfrd_i   : std_logic_vector(31 downto 0);
    signal prdt_dps_pulse_i    : std_logic;

    -- DMEM DMA internal signals (app_core <-> ahci_dmem_dma)
    signal dmem_ext_rd_addr    : std_logic_vector(11 downto 0);
    signal dmem_ext_rd_data    : std_logic_vector(127 downto 0);
    signal dmem_dma_base_i     : std_logic_vector(11 downto 0);
    signal dmem_dma_trigger_i  : std_logic;
    signal dmem_dma_ready_i    : std_logic;
    signal dmem_dma_addr_i     : std_logic_vector(63 downto 0);
    signal dmem_dma_dwords_i   : std_logic_vector(4 downto 0);
    signal dmem_dma_done_i     : std_logic;
    signal dmem_dma_error_i    : std_logic;

    -- Width converter signals (128-bit PRDT <-> 32-bit SATA)
    signal cvt_wide_tx_data    : std_logic_vector(127 downto 0);
    signal cvt_wide_tx_valid   : std_logic;
    signal cvt_wide_tx_last    : std_logic;
    signal cvt_wide_tx_ready   : std_logic;
    signal cvt_wide_rx_data    : std_logic_vector(127 downto 0);
    signal cvt_wide_rx_valid   : std_logic;
    signal cvt_wide_rx_last    : std_logic;
    signal cvt_wide_rx_ready   : std_logic;

    -- app_core Data TX interface (for ATAPI ACMD send)
    signal core_data_tx_valid  : std_logic;
    signal core_data_tx_data   : std_logic_vector(31 downto 0);
    signal core_data_tx_last   : std_logic;
    signal core_data_tx_ready  : std_logic;

    -- Width converter narrow TX output (before mux)
    signal cvt_narrow_tx_valid : std_logic;
    signal cvt_narrow_tx_data  : std_logic_vector(31 downto 0);
    signal cvt_narrow_tx_last  : std_logic;
    signal cvt_narrow_tx_ready : std_logic;

begin

    -- Run the microcode engine whenever the port is enabled.
    -- The core idles efficiently via WAIT_EVT when no commands or PM events are pending.
    core_run <= enable;

    -- Busy when core is running (not halted)
    busy <= not core_halted;

    ---------------------------------------------------------------------------
    -- APP (AHCI Policy Processor) microcode engine
    ---------------------------------------------------------------------------
    u_app_core : entity work.app_core
        port map (
            clk              => clk,
            rst              => rst,
            enable           => enable,
            run              => core_run,
            halted           => core_halted,

            -- Register interface
            clb_base         => clb_base,
            fb_base          => fb_base,
            ci_set           => ci_set,
            ci_clear         => ci_clear,
            sact_in          => sact_in,
            sact_clear       => sact_clear,
            current_slot     => current_slot,

            -- Interrupt outputs
            is_dhrs          => is_dhrs,
            is_pss           => is_pss,
            is_dss           => is_dss,
            is_sdbs          => is_sdbs,
            is_dps           => is_dps,
            is_tfes          => is_tfes,
            is_ipms          => is_ipms,

            -- Task File Data
            tfd_sts          => tfd_sts,
            tfd_err          => tfd_err,
            sig_out          => sig_out,

            -- Port Multiplier / FBS
            pma              => pma,
            fbs_en           => fbs_en,
            fbs_dev          => fbs_dev,
            fbs_sde_set      => fbs_sde_set,
            fbs_dwe_out      => fbs_dwe_out,

            -- Power Management
            cmd_icc          => cmd_icc,
            cmd_alpe         => cmd_alpe,
            cmd_asp          => cmd_asp,
            cmd_apste        => cmd_apste,
            sctl_ipm_in      => sctl_ipm_in,
            pm_req_type      => pm_req_type,
            pm_req_valid     => pm_req_valid,
            pm_req_ack       => pm_req_ack,
            pm_req_nak       => pm_req_nak,
            dev_pm_req_valid => dev_pm_req_valid,
            dev_pm_req_type  => dev_pm_req_type,
            dev_pm_accept    => dev_pm_accept,
            dev_pm_reject    => dev_pm_reject,
            pm_active        => pm_active,
            pm_wake          => pm_wake,
            ipm_out          => ipm_out,
            icc_clear        => icc_clear,

            -- SATA link status
            sata_link_ready  => sata_link_ready,

            -- FIS TX
            fis_tx_h2d_valid => fis_tx_h2d_valid,
            fis_tx_h2d_ready => fis_tx_h2d_ready,
            fis_tx_h2d       => fis_tx_h2d,

            -- FIS RX
            fis_rx_d2h_valid => fis_rx_d2h_valid,
            fis_rx_d2h       => fis_rx_d2h,
            fis_rx_pio_valid => fis_rx_pio_valid,
            fis_rx_pio       => fis_rx_pio,
            fis_rx_sdb_valid => fis_rx_sdb_valid,
            fis_rx_sdb       => fis_rx_sdb,
            fis_rx_dma_act   => fis_rx_dma_act,

            -- Raw FIS input
            raw_fis_data_in  => raw_fis_data,
            raw_fis_valid_in => raw_fis_valid,
            raw_fis_first_in => raw_fis_first,
            raw_fis_last_in  => raw_fis_last,

            -- DMA command fetch interface (to arbiter)
            dma_cmd_req      => dma_cmd_req,
            dma_cmd_addr     => dma_cmd_addr,
            dma_cmd_len      => dma_cmd_len,
            dma_cmd_grant    => dma_cmd_grant,
            dma_cmd_data     => dma_cmd_data,
            dma_cmd_valid    => dma_cmd_valid,
            dma_cmd_last     => dma_cmd_last,
            dma_cmd_rresp_err => dma_cmd_rresp_err,

            -- PRDT interface (to PRDT engine below)
            prdt_start       => core_prdt_start,
            prdt_base        => core_prdt_base,
            prdt_count       => core_prdt_count,
            prdt_direction   => core_prdt_direction,
            prdt_done        => prdt_done_i,
            prdt_error       => prdt_error_i,
            prdt_bytes_xfrd  => prdt_bytes_xfrd_i,
            prdt_dps_in      => prdt_dps_pulse_i,
            dmem_ext_rd_addr => dmem_ext_rd_addr,
            dmem_ext_rd_data => dmem_ext_rd_data,
            dmem_dma_base    => dmem_dma_base_i,
            data_tx_valid    => core_data_tx_valid,
            data_tx_data     => core_data_tx_data,
            data_tx_last     => core_data_tx_last,
            data_tx_ready    => core_data_tx_ready,
            dmem_dma_trigger => dmem_dma_trigger_i,
            dmem_dma_ready   => dmem_dma_ready_i,
            dmem_dma_addr    => dmem_dma_addr_i,
            dmem_dma_dwords  => dmem_dma_dwords_i,
            dmem_dma_done    => dmem_dma_done_i,
            dmem_dma_error   => dmem_dma_error_i
        );

    ---------------------------------------------------------------------------
    -- DMEM DMA engine (DMEM -> host FIS receive area)
    ---------------------------------------------------------------------------
    u_dmem_dma : entity work.ahci_dmem_dma
        generic map (
            G_ADDR_WIDTH       => 64,
            G_DATA_WIDTH       => 128,
            G_MEM_ADDR_WIDTH   => 12,
            G_MAX_DWORDS_WIDTH => 5
        )
        port map (
            clk            => clk,
            rst            => rst,
            trigger_valid  => dmem_dma_trigger_i,
            trigger_ready  => dmem_dma_ready_i,
            trigger_addr   => dmem_dma_addr_i,
            trigger_dwords => dmem_dma_dwords_i,
            done           => dmem_dma_done_i,
            done_error     => dmem_dma_error_i,
            dmem_rd_addr   => dmem_ext_rd_addr,
            dmem_rd_data   => dmem_ext_rd_data,
            dmem_base      => dmem_dma_base_i,
            dma_req        => dma_fis_req,
            dma_addr       => dma_fis_addr,
            dma_len        => dma_fis_len,
            dma_grant      => dma_fis_grant,
            dma_wr_data    => dma_fis_wr_data,
            dma_wr_strb    => dma_fis_wr_strb,
            dma_wr_valid   => dma_fis_wr_valid,
            dma_wr_last    => dma_fis_wr_last,
            dma_wr_ready   => dma_fis_wr_ready,
            dma_wr_resp_err => dma_fis_wr_resp_err
        );

    ---------------------------------------------------------------------------
    -- PRDT scatter-gather DMA engine (hardware accelerator)
    ---------------------------------------------------------------------------
    u_prdt_engine : entity work.ahci_dma_prdt
        port map (
            clk             => clk,
            rst             => rst,

            -- Control interface (driven by app_core)
            prdt_start      => core_prdt_start,
            prdt_base       => core_prdt_base,
            prdt_count      => core_prdt_count,
            prdt_direction  => core_prdt_direction,
            prdt_done       => prdt_done_i,
            prdt_error      => prdt_error_i,
            prdt_bytes_xfrd => prdt_bytes_xfrd_i,
            prdt_dps_pulse  => prdt_dps_pulse_i,

            -- DMA interface to arbiter
            dma_req         => dma_prdt_req,
            dma_addr        => dma_prdt_addr,
            dma_len         => dma_prdt_len,
            dma_is_write    => dma_prdt_is_write,
            dma_wr_strb     => dma_prdt_wr_strb_out,
            dma_grant       => dma_prdt_grant,
            dma_rd_data     => dma_prdt_rd_data,
            dma_rd_valid    => dma_prdt_rd_valid,
            dma_rd_last     => dma_prdt_rd_last,
            dma_rd_ready    => dma_prdt_rd_ready,
            dma_rd_rresp_err => dma_prdt_rresp_err,
            dma_wr_bresp_valid => dma_prdt_wr_bresp_valid,
            dma_wr_bresp_err   => dma_prdt_wr_bresp_err,
            dma_wr_data     => dma_prdt_wr_data,
            dma_wr_valid    => dma_prdt_wr_valid,
            dma_wr_last     => dma_prdt_wr_last,
            dma_wr_ready    => dma_prdt_wr_ready,

            -- SATA data interface (128-bit side of width converter)
            sata_data_out      => cvt_wide_tx_data,
            sata_data_valid    => cvt_wide_tx_valid,
            sata_data_last     => cvt_wide_tx_last,
            sata_data_ready    => cvt_wide_tx_ready,
            sata_data_in       => cvt_wide_rx_data,
            sata_data_in_valid => cvt_wide_rx_valid,
            sata_data_in_last  => cvt_wide_rx_last,
            sata_data_in_ready => cvt_wide_rx_ready
        );

    ---------------------------------------------------------------------------
    -- Data width converter: 128-bit DMA <-> 32-bit SATA
    ---------------------------------------------------------------------------
    u_data_width_cvt : entity work.ahci_data_width_cvt
        port map (
            clk             => clk,
            rst             => rst,
            -- 128-bit side (PRDT engine)
            wide_tx_data    => cvt_wide_tx_data,
            wide_tx_valid   => cvt_wide_tx_valid,
            wide_tx_last    => cvt_wide_tx_last,
            wide_tx_ready   => cvt_wide_tx_ready,
            wide_rx_data    => cvt_wide_rx_data,
            wide_rx_valid   => cvt_wide_rx_valid,
            wide_rx_last    => cvt_wide_rx_last,
            wide_rx_ready   => cvt_wide_rx_ready,
            -- 32-bit side (via mux)
            narrow_tx_data  => cvt_narrow_tx_data,
            narrow_tx_valid => cvt_narrow_tx_valid,
            narrow_tx_last  => cvt_narrow_tx_last,
            narrow_tx_ready => cvt_narrow_tx_ready,
            narrow_rx_data  => data_rx_data,
            narrow_rx_valid => data_rx_valid,
            narrow_rx_first => data_rx_first,
            narrow_rx_last  => data_rx_last,
            narrow_rx_ready => data_rx_ready
        );

    ---------------------------------------------------------------------------
    -- Data TX mux: app_core ATAPI ACMD has priority over PRDT width converter
    -- When core_data_tx_valid=1, route core's data TX to SATA layer
    -- Otherwise, route width converter's narrow TX to SATA layer
    ---------------------------------------------------------------------------
    data_tx_valid <= core_data_tx_valid when core_data_tx_valid = '1'
                     else cvt_narrow_tx_valid;
    data_tx_data  <= core_data_tx_data  when core_data_tx_valid = '1'
                     else cvt_narrow_tx_data;
    data_tx_last  <= core_data_tx_last  when core_data_tx_valid = '1'
                     else cvt_narrow_tx_last;

    core_data_tx_ready  <= data_tx_ready when core_data_tx_valid = '1' else '0';
    cvt_narrow_tx_ready <= data_tx_ready when core_data_tx_valid = '0' else '0';

end architecture rtl;
