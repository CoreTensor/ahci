-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_top.vhd
-- Standard: VHDL-2008
-- AHCI HBA top-level integrator
-- 4-port AHCI 1.3.1 controller with PCIe interface

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;
use work.axi4lite_pkg.all;
use work.axi_dma_pkg.all;
use work.axi4_pkg.all;

entity ahci_top is
    generic (
        G_NUM_PORTS : natural := 4
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- PCIe configuration space interface
        cfg_addr        : in  std_logic_vector(7 downto 0);
        cfg_wdata       : in  std_logic_vector(31 downto 0);
        cfg_wen         : in  std_logic;
        cfg_be          : in  std_logic_vector(3 downto 0);
        cfg_rdata       : out std_logic_vector(31 downto 0);
        cfg_ren         : in  std_logic;

        -- AXI4-Lite slave interface (AHCI registers, BAR0)
        s_axi_in        : in  axi4lite_slave_in_t;
        s_axi_out       : out axi4lite_slave_out_t;

        -- AXI4 master interface (DMA, 128-bit data)
        m_axi_awvalid   : out std_logic;
        m_axi_awaddr    : out std_logic_vector(63 downto 0);
        m_axi_awlen     : out std_logic_vector(7 downto 0);
        m_axi_awsize    : out std_logic_vector(2 downto 0);
        m_axi_awburst   : out std_logic_vector(1 downto 0);
        m_axi_awready   : in  std_logic;
        m_axi_wvalid    : out std_logic;
        m_axi_wdata     : out std_logic_vector(127 downto 0);
        m_axi_wstrb     : out std_logic_vector(15 downto 0);
        m_axi_wlast     : out std_logic;
        m_axi_wready    : in  std_logic;
        m_axi_bvalid    : in  std_logic;
        m_axi_bresp     : in  std_logic_vector(1 downto 0);
        m_axi_bready    : out std_logic;
        m_axi_arvalid   : out std_logic;
        m_axi_araddr    : out std_logic_vector(63 downto 0);
        m_axi_arlen     : out std_logic_vector(7 downto 0);
        m_axi_arsize    : out std_logic_vector(2 downto 0);
        m_axi_arburst   : out std_logic_vector(1 downto 0);
        m_axi_arready   : in  std_logic;
        m_axi_rvalid    : in  std_logic;
        m_axi_rdata     : in  std_logic_vector(127 downto 0);
        m_axi_rresp     : in  std_logic_vector(1 downto 0);
        m_axi_rlast     : in  std_logic;
        m_axi_rready    : out std_logic;

        -- AXI4-Lite master interface (MSI writes)
        msi_axi_out     : out axi4lite_master_out_t;
        msi_axi_in      : in  axi4lite_master_in_t;

        -- SATA PHY interfaces (directly to transceivers or simulation)
        -- Port 0
        sata0_tx_data   : out std_logic_vector(31 downto 0);
        sata0_tx_charisk: out std_logic_vector(3 downto 0);
        sata0_tx_valid  : out std_logic;
        sata0_rx_data   : in  std_logic_vector(31 downto 0);
        sata0_rx_charisk: in  std_logic_vector(3 downto 0);
        sata0_rx_valid  : in  std_logic;
        sata0_oob_tx_comreset : out std_logic;
        sata0_oob_tx_comwake  : out std_logic;
        sata0_oob_rx_cominit  : in  std_logic;
        sata0_oob_rx_comwake  : in  std_logic;

        -- Port 1
        sata1_tx_data   : out std_logic_vector(31 downto 0);
        sata1_tx_charisk: out std_logic_vector(3 downto 0);
        sata1_tx_valid  : out std_logic;
        sata1_rx_data   : in  std_logic_vector(31 downto 0);
        sata1_rx_charisk: in  std_logic_vector(3 downto 0);
        sata1_rx_valid  : in  std_logic;
        sata1_oob_tx_comreset : out std_logic;
        sata1_oob_tx_comwake  : out std_logic;
        sata1_oob_rx_cominit  : in  std_logic;
        sata1_oob_rx_comwake  : in  std_logic;

        -- Port 2
        sata2_tx_data   : out std_logic_vector(31 downto 0);
        sata2_tx_charisk: out std_logic_vector(3 downto 0);
        sata2_tx_valid  : out std_logic;
        sata2_rx_data   : in  std_logic_vector(31 downto 0);
        sata2_rx_charisk: in  std_logic_vector(3 downto 0);
        sata2_rx_valid  : in  std_logic;
        sata2_oob_tx_comreset : out std_logic;
        sata2_oob_tx_comwake  : out std_logic;
        sata2_oob_rx_cominit  : in  std_logic;
        sata2_oob_rx_comwake  : in  std_logic;

        -- Port 3
        sata3_tx_data   : out std_logic_vector(31 downto 0);
        sata3_tx_charisk: out std_logic_vector(3 downto 0);
        sata3_tx_valid  : out std_logic;
        sata3_rx_data   : in  std_logic_vector(31 downto 0);
        sata3_rx_charisk: in  std_logic_vector(3 downto 0);
        sata3_rx_valid  : in  std_logic;
        sata3_oob_tx_comreset : out std_logic;
        sata3_oob_tx_comwake  : out std_logic;
        sata3_oob_rx_cominit  : in  std_logic;
        sata3_oob_rx_comwake  : in  std_logic;

        -- Enclosure Management LED outputs
        em_led_activity : out std_logic_vector(3 downto 0);
        em_led_locate   : out std_logic_vector(3 downto 0);
        em_led_fault    : out std_logic_vector(3 downto 0)
    );
end entity ahci_top;

architecture rtl of ahci_top is

    ---------------------------------------------------------------------------
    -- Internal signals - PCIe configuration
    ---------------------------------------------------------------------------
    signal bar0_base        : std_logic_vector(31 downto 0);
    signal pci_bar0_base_64 : std_logic_vector(63 downto 0);
    signal bar0_enabled     : std_logic;
    signal bus_master_en    : std_logic;
    signal msix_enable      : std_logic;
    signal msix_func_mask   : std_logic;

    ---------------------------------------------------------------------------
    -- Internal signals - HBA global
    ---------------------------------------------------------------------------
    signal hba_reset        : std_logic;
    signal int_enable       : std_logic;
    signal ahci_enable      : std_logic;

    -- Synchronized internal reset (combines async rst with hba_reset)
    signal rst_sync         : std_logic_vector(2 downto 0) := (others => '1');
    signal internal_rst     : std_logic := '1';

    ---------------------------------------------------------------------------
    -- Internal signals - per-port arrays
    ---------------------------------------------------------------------------
    type slv32_array_t is array (0 to 3) of std_logic_vector(31 downto 0);
    type slv64_array_t is array (0 to 3) of std_logic_vector(63 downto 0);
    type slv4_array_t  is array (0 to 3) of std_logic_vector(3 downto 0);
    type slv8_array_t  is array (0 to 3) of std_logic_vector(7 downto 0);
    type slv5_array_t  is array (0 to 3) of std_logic_vector(4 downto 0);

    -- Port register outputs
    signal clb_base         : slv64_array_t;
    signal fb_base          : slv64_array_t;
    signal cmd_start        : std_logic_vector(3 downto 0);
    signal cmd_fre          : std_logic_vector(3 downto 0);
    signal cmd_clo          : std_logic_vector(3 downto 0);
    signal cmd_pod          : std_logic_vector(3 downto 0);
    signal cmd_sud          : std_logic_vector(3 downto 0);
    signal sctl_det         : slv4_array_t;
    signal sctl_spd         : slv4_array_t;
    signal sctl_ipm         : slv4_array_t;
    signal ie_mask          : slv32_array_t;

    -- Port status inputs
    signal cmd_cr           : std_logic_vector(3 downto 0);
    signal cmd_fr           : std_logic_vector(3 downto 0);
    signal cmd_ccs          : slv5_array_t;
    signal tfd_sts          : slv8_array_t;
    signal tfd_err          : slv8_array_t;
    signal sig_in           : slv32_array_t;
    signal ssts_det         : slv4_array_t;
    signal ssts_spd         : slv4_array_t;
    signal ssts_ipm         : slv4_array_t;
    signal serr_in          : slv32_array_t;

    -- CI registers
    signal ci_set           : slv32_array_t;
    signal ci_clear         : slv32_array_t;
    signal ci_out           : slv32_array_t;

    -- SACT registers (NCQ)
    signal sact_out         : slv32_array_t;
    signal sact_clear       : slv32_array_t;

    -- Interrupt status
    signal is_set           : slv32_array_t;
    signal port_is          : std_logic_vector(3 downto 0);
    signal is_reg           : slv32_array_t;

    ---------------------------------------------------------------------------
    -- Internal signals - Port FSM
    ---------------------------------------------------------------------------
    signal fsm_oob_start    : std_logic_vector(3 downto 0);
    signal fsm_oob_done     : std_logic_vector(3 downto 0);
    signal fsm_fis_rx_en    : std_logic_vector(3 downto 0);
    signal fsm_fis_rx_run   : std_logic_vector(3 downto 0);
    signal fsm_cmd_en       : std_logic_vector(3 downto 0);
    signal fsm_cmd_busy     : std_logic_vector(3 downto 0);
    signal fsm_error_active : std_logic_vector(3 downto 0);
    signal fsm_error_clear  : std_logic_vector(3 downto 0);
    signal port_state       : slv4_array_t;
    signal fsm_pcs_set      : std_logic_vector(3 downto 0);
    signal fsm_prcs_set     : std_logic_vector(3 downto 0);
    signal fsm_clo_clear_bsy: std_logic_vector(3 downto 0);

    ---------------------------------------------------------------------------
    -- Internal signals - PHY interface
    ---------------------------------------------------------------------------
    signal phy_ready        : std_logic_vector(3 downto 0);
    signal link_up          : std_logic_vector(3 downto 0);
    signal oob_complete     : std_logic_vector(3 downto 0);
    signal phy_reset        : std_logic_vector(3 downto 0);

    -- PHY TX interface (link layer to PHY)
    signal phy_tx_data      : slv32_array_t;
    signal phy_tx_prim      : std_logic_vector(3 downto 0);
    signal phy_tx_valid     : std_logic_vector(3 downto 0);
    signal phy_tx_ready     : std_logic_vector(3 downto 0);

    -- PHY RX interface (PHY to link layer)
    signal phy_rx_data      : slv32_array_t;
    signal phy_rx_prim      : std_logic_vector(3 downto 0);
    signal phy_rx_valid     : std_logic_vector(3 downto 0);

    ---------------------------------------------------------------------------
    -- Internal signals - Link layer
    ---------------------------------------------------------------------------
    signal link_state       : link_state_t;
    signal link_error       : std_logic_vector(3 downto 0);
    signal crc_error        : std_logic_vector(3 downto 0);
    signal frame_error      : std_logic_vector(3 downto 0);

    -- Link TX FIS interface
    signal link_tx_fis_data : slv32_array_t;
    signal link_tx_fis_valid: std_logic_vector(3 downto 0);
    signal link_tx_fis_first: std_logic_vector(3 downto 0);
    signal link_tx_fis_last : std_logic_vector(3 downto 0);
    signal link_tx_fis_ready: std_logic_vector(3 downto 0);

    -- Link RX FIS interface
    signal link_rx_fis_data : slv32_array_t;
    signal link_rx_fis_valid: std_logic_vector(3 downto 0);
    signal link_rx_fis_first: std_logic_vector(3 downto 0);
    signal link_rx_fis_last : std_logic_vector(3 downto 0);
    signal link_rx_fis_ready: std_logic_vector(3 downto 0);

    ---------------------------------------------------------------------------
    -- Internal signals - Port engine
    ---------------------------------------------------------------------------
    signal engine_busy      : std_logic_vector(3 downto 0);
    signal engine_is_dhrs   : std_logic_vector(3 downto 0);
    signal engine_is_pss    : std_logic_vector(3 downto 0);
    signal engine_is_dss    : std_logic_vector(3 downto 0);
    signal engine_is_sdbs   : std_logic_vector(3 downto 0);
    signal engine_is_dps    : std_logic_vector(3 downto 0);
    signal engine_is_tfes   : std_logic_vector(3 downto 0);

    -- Engine FIS TX interface (per-port arrays)
    type fis_h2d_array_t is array (0 to 3) of fis_reg_h2d_t;
    type fis_d2h_array_t is array (0 to 3) of fis_reg_d2h_t;
    type fis_pio_array_t is array (0 to 3) of fis_pio_setup_t;
    type fis_sdb_array_t is array (0 to 3) of fis_dev_bits_t;

    signal eng_h2d_valid    : std_logic_vector(3 downto 0);
    signal eng_h2d_ready    : std_logic_vector(3 downto 0);
    signal eng_h2d_fis      : fis_h2d_array_t;

    -- Engine FIS RX interface (per-port)
    signal eng_d2h_valid    : std_logic_vector(3 downto 0);
    signal eng_d2h_fis      : fis_d2h_array_t;
    signal eng_pio_valid    : std_logic_vector(3 downto 0);
    signal eng_pio_fis      : fis_pio_array_t;
    signal eng_sdb_valid    : std_logic_vector(3 downto 0);
    signal eng_sdb_fis      : fis_sdb_array_t;
    signal eng_dma_act      : std_logic_vector(3 downto 0);

    -- FIS TXRX status (per-port)
    signal fis_tx_busy      : std_logic_vector(3 downto 0);
    signal fis_rx_busy      : std_logic_vector(3 downto 0);
    signal fis_error        : std_logic_vector(3 downto 0);

    -- Raw FIS output from sata_fis_txrx (per-port)
    signal raw_fis_data     : slv32_array_t;
    signal raw_fis_valid    : std_logic_vector(3 downto 0);
    signal raw_fis_first    : std_logic_vector(3 downto 0);
    signal raw_fis_last     : std_logic_vector(3 downto 0);

    -- Port Multiplier / FBS signals (per-port)
    signal cmd_pma          : std_logic_vector(3 downto 0);
    signal fbs_en           : std_logic_vector(3 downto 0);
    signal fbs_dev          : slv4_array_t;
    signal fbs_sde_set      : std_logic_vector(3 downto 0);
    signal fbs_dwe_out      : slv4_array_t;
    signal fbs_sde_in       : std_logic_vector(3 downto 0);
    signal fbs_dwe_in       : slv4_array_t;
    signal fbs_dec_pulse    : std_logic_vector(3 downto 0);
    signal engine_is_ipms   : std_logic_vector(3 downto 0);

    -- Power Management signals (per-port)
    signal cmd_icc          : slv4_array_t;
    signal cmd_alpe         : std_logic_vector(3 downto 0);
    signal cmd_asp          : std_logic_vector(3 downto 0);
    signal cmd_apste        : std_logic_vector(3 downto 0);
    signal icc_clear        : std_logic_vector(3 downto 0);
    signal ipm_status_in    : slv4_array_t;
    type slv2_array_t is array (0 to 3) of std_logic_vector(1 downto 0);
    signal pm_req_type      : slv2_array_t;
    signal pm_req_valid     : std_logic_vector(3 downto 0);
    signal pm_req_ack       : std_logic_vector(3 downto 0);
    signal pm_req_nak       : std_logic_vector(3 downto 0);
    signal dev_pm_req_valid : std_logic_vector(3 downto 0);
    signal dev_pm_req_type  : slv2_array_t;
    signal dev_pm_accept    : std_logic_vector(3 downto 0);
    signal dev_pm_reject    : std_logic_vector(3 downto 0);
    signal pm_active        : std_logic_vector(3 downto 0);
    signal pm_wake          : std_logic_vector(3 downto 0);
    signal ipm_out          : slv4_array_t;


    -- Error latch
    signal error_latch      : std_logic_vector(3 downto 0) := (others => '0');

    -- Engine data interface
    signal eng_data_tx_valid: std_logic_vector(3 downto 0);
    signal eng_data_tx_data : slv32_array_t;
    signal eng_data_tx_last : std_logic_vector(3 downto 0);
    signal eng_data_tx_ready: std_logic_vector(3 downto 0);
    signal eng_data_rx_valid: std_logic_vector(3 downto 0);
    signal eng_data_rx_data : slv32_array_t;
    signal eng_data_rx_first: std_logic_vector(3 downto 0);
    signal eng_data_rx_last : std_logic_vector(3 downto 0);
    signal eng_data_rx_ready: std_logic_vector(3 downto 0);

    ---------------------------------------------------------------------------
    -- Internal signals - DMA interfaces (engine to arbiter)
    ---------------------------------------------------------------------------
    -- Command fetch DMA (4 ports -> multiplexed to arbiter)
    signal dma_cmd_req      : std_logic_vector(3 downto 0);
    signal dma_cmd_addr     : slv64_array_t;
    signal dma_cmd_len      : slv8_array_t;
    signal dma_cmd_grant    : std_logic_vector(3 downto 0);
    signal dma_cmd_data     : std_logic_vector(127 downto 0);
    signal dma_cmd_valid    : std_logic_vector(3 downto 0);
    signal dma_cmd_last     : std_logic_vector(3 downto 0);

    -- FIS writer DMA (now driven by DMEM DMA in port_engine)
    type slv128_array_t is array (0 to 3) of std_logic_vector(127 downto 0);
    type slv16_array_t  is array (0 to 3) of std_logic_vector(15 downto 0);
    signal dma_fis_req      : std_logic_vector(3 downto 0);
    signal dma_fis_addr     : slv64_array_t;
    signal dma_fis_len      : slv8_array_t;
    signal dma_fis_grant    : std_logic_vector(3 downto 0);
    signal dma_fis_wr_data  : slv128_array_t;
    signal dma_fis_wr_strb  : slv16_array_t;
    signal dma_fis_wr_valid : std_logic_vector(3 downto 0);
    signal dma_fis_wr_last  : std_logic_vector(3 downto 0);
    signal dma_fis_wr_ready : std_logic_vector(3 downto 0);

    -- PRDT DMA
    type slv9_array_t is array (0 to 3) of std_logic_vector(8 downto 0);
    signal dma_prdt_req     : std_logic_vector(3 downto 0);
    signal dma_prdt_addr    : slv64_array_t;
    signal dma_prdt_len     : slv9_array_t;
    signal dma_prdt_wr_strb : slv16_array_t;
    signal dma_prdt_is_write: std_logic_vector(3 downto 0);
    signal dma_prdt_grant   : std_logic_vector(3 downto 0);
    signal dma_prdt_rd_data : std_logic_vector(127 downto 0);
    signal dma_prdt_rd_valid: std_logic_vector(3 downto 0);
    signal dma_prdt_rd_last : std_logic_vector(3 downto 0);
    signal dma_prdt_rd_ready: std_logic_vector(3 downto 0);
    signal dma_prdt_wr_data : slv128_array_t;
    signal dma_prdt_wr_valid: std_logic_vector(3 downto 0);
    signal dma_prdt_wr_last : std_logic_vector(3 downto 0);
    signal dma_prdt_wr_ready: std_logic_vector(3 downto 0);
    signal dma_prdt_wr_bresp_valid : std_logic_vector(3 downto 0);
    signal dma_prdt_wr_bresp_err   : std_logic_vector(3 downto 0);

    ---------------------------------------------------------------------------
    -- Internal signals - Arbiter record-typed signals
    ---------------------------------------------------------------------------
    signal arb_cmd_rd_req   : dma_rd_req_t := DMA_RD_REQ_INIT;
    signal arb_cmd_rd_resp  : dma_rd_resp_t;
    signal arb_fis_wr_req   : dma_wr_req_t := DMA_WR_REQ_INIT;
    signal arb_fis_wr_data  : dma_wr_data_t := DMA_WR_DATA_INIT;
    signal arb_fis_wr_resp  : dma_wr_resp_t;
    signal arb_prdt_rd_req  : dma_rd_req_t := DMA_RD_REQ_INIT;
    signal arb_prdt_rd_resp : dma_rd_resp_t;
    signal arb_prdt_wr_req  : dma_wr_req_t := DMA_WR_REQ_INIT;
    signal arb_prdt_wr_data_s : dma_wr_data_t := DMA_WR_DATA_INIT;
    signal arb_prdt_wr_resp : dma_wr_resp_t;
    signal arb_prdt_rd_data_ready : std_logic;
    signal arb_fis_wr_bresp_ready  : std_logic := '1';
    signal arb_prdt_wr_bresp_ready : std_logic := '1';

    -- DMA arbiter array + AXI record signals
    signal arb_rd_req_a  : dma_rd_req_array_t(0 to 1)  := (others => DMA_RD_REQ_INIT);
    signal arb_rd_resp_a : dma_rd_resp_array_t(0 to 1);
    signal arb_wr_req_a  : dma_wr_req_array_t(0 to 1)  := (others => DMA_WR_REQ_INIT);
    signal arb_wr_data_a : dma_wr_data_array_t(0 to 1) := (others => DMA_WR_DATA_INIT);
    signal arb_wr_resp_a : dma_wr_resp_array_t(0 to 1);
    signal arb_axi_out   : axi4_m2s_t;
    signal arb_axi_in    : axi4_s2m_t;

    -- RRESP error signals (per-port, from arbiter records)
    signal dma_cmd_rresp_err  : std_logic_vector(3 downto 0);
    signal dma_prdt_rresp_err : std_logic_vector(3 downto 0);

    ---------------------------------------------------------------------------
    -- Internal signals - Port selection for DMA multiplexing
    ---------------------------------------------------------------------------
    signal cmd_port_sel     : natural range 0 to 3;
    signal fis_port_sel     : natural range 0 to 3;
    signal prdt_port_sel    : natural range 0 to 3;

    ---------------------------------------------------------------------------
    -- Internal signals - Interrupt aggregation
    ---------------------------------------------------------------------------
    signal global_is        : std_logic_vector(31 downto 0);
    signal irq_pending      : std_logic;
    signal irq_ack          : std_logic;
    signal msix_irq_req     : std_logic_vector(0 downto 0);

    -- MSI-X table MMIO (TODO: route from BAR0 decode in Phase 7)
    signal msix_tbl_addr    : std_logic_vector(7 downto 0) := (others => '0');
    signal msix_tbl_wr_en   : std_logic := '0';
    signal msix_tbl_wr_data : std_logic_vector(31 downto 0) := (others => '0');
    signal msix_tbl_rd_data : std_logic_vector(31 downto 0);
    signal msix_pba_rd_data : std_logic_vector(31 downto 0);

    ---------------------------------------------------------------------------
    -- Internal signals - Port register interface
    ---------------------------------------------------------------------------
    signal port_addr        : std_logic_vector(9 downto 0);
    signal port_wr_en       : std_logic_vector(3 downto 0);
    signal port_rd_en       : std_logic_vector(3 downto 0);
    signal port_wr_data     : std_logic_vector(31 downto 0);
    signal port_rd_data     : std_logic_vector(127 downto 0);

    ---------------------------------------------------------------------------
    -- External SATA PHY signal arrays (for generate loops)
    ---------------------------------------------------------------------------
    type sata_phy_out_t is record
        tx_data     : std_logic_vector(31 downto 0);
        tx_charisk  : std_logic_vector(3 downto 0);
        tx_valid    : std_logic;
        oob_comreset: std_logic;
        oob_comwake : std_logic;
    end record;
    type sata_phy_in_t is record
        rx_data     : std_logic_vector(31 downto 0);
        rx_charisk  : std_logic_vector(3 downto 0);
        rx_valid    : std_logic;
        oob_cominit : std_logic;
        oob_comwake : std_logic;
    end record;
    type sata_phy_out_array_t is array (0 to 3) of sata_phy_out_t;
    type sata_phy_in_array_t is array (0 to 3) of sata_phy_in_t;
    signal sata_phy_out     : sata_phy_out_array_t;
    signal sata_phy_in      : sata_phy_in_array_t;

begin

    ----------------------------------------------------------------------------
    -- Map external SATA PHY signals to arrays
    ----------------------------------------------------------------------------
    -- Port 0
    sata0_tx_data         <= sata_phy_out(0).tx_data;
    sata0_tx_charisk      <= sata_phy_out(0).tx_charisk;
    sata0_tx_valid        <= sata_phy_out(0).tx_valid;
    sata0_oob_tx_comreset <= sata_phy_out(0).oob_comreset;
    sata0_oob_tx_comwake  <= sata_phy_out(0).oob_comwake;
    sata_phy_in(0).rx_data    <= sata0_rx_data;
    sata_phy_in(0).rx_charisk <= sata0_rx_charisk;
    sata_phy_in(0).rx_valid   <= sata0_rx_valid;
    sata_phy_in(0).oob_cominit<= sata0_oob_rx_cominit;
    sata_phy_in(0).oob_comwake<= sata0_oob_rx_comwake;

    -- Port 1
    sata1_tx_data         <= sata_phy_out(1).tx_data;
    sata1_tx_charisk      <= sata_phy_out(1).tx_charisk;
    sata1_tx_valid        <= sata_phy_out(1).tx_valid;
    sata1_oob_tx_comreset <= sata_phy_out(1).oob_comreset;
    sata1_oob_tx_comwake  <= sata_phy_out(1).oob_comwake;
    sata_phy_in(1).rx_data    <= sata1_rx_data;
    sata_phy_in(1).rx_charisk <= sata1_rx_charisk;
    sata_phy_in(1).rx_valid   <= sata1_rx_valid;
    sata_phy_in(1).oob_cominit<= sata1_oob_rx_cominit;
    sata_phy_in(1).oob_comwake<= sata1_oob_rx_comwake;

    -- Port 2
    sata2_tx_data         <= sata_phy_out(2).tx_data;
    sata2_tx_charisk      <= sata_phy_out(2).tx_charisk;
    sata2_tx_valid        <= sata_phy_out(2).tx_valid;
    sata2_oob_tx_comreset <= sata_phy_out(2).oob_comreset;
    sata2_oob_tx_comwake  <= sata_phy_out(2).oob_comwake;
    sata_phy_in(2).rx_data    <= sata2_rx_data;
    sata_phy_in(2).rx_charisk <= sata2_rx_charisk;
    sata_phy_in(2).rx_valid   <= sata2_rx_valid;
    sata_phy_in(2).oob_cominit<= sata2_oob_rx_cominit;
    sata_phy_in(2).oob_comwake<= sata2_oob_rx_comwake;

    -- Port 3
    sata3_tx_data         <= sata_phy_out(3).tx_data;
    sata3_tx_charisk      <= sata_phy_out(3).tx_charisk;
    sata3_tx_valid        <= sata_phy_out(3).tx_valid;
    sata3_oob_tx_comreset <= sata_phy_out(3).oob_comreset;
    sata3_oob_tx_comwake  <= sata_phy_out(3).oob_comwake;
    sata_phy_in(3).rx_data    <= sata3_rx_data;
    sata_phy_in(3).rx_charisk <= sata3_rx_charisk;
    sata_phy_in(3).rx_valid   <= sata3_rx_valid;
    sata_phy_in(3).oob_cominit<= sata3_oob_rx_cominit;
    sata_phy_in(3).oob_comwake<= sata3_oob_rx_comwake;

    ----------------------------------------------------------------------------
    -- Reset synchronization (async assert, sync deassert)
    -- Combines external rst with software HBA reset
    ----------------------------------------------------------------------------
    process(clk, rst)
    begin
        if rst = '1' then
            rst_sync <= (others => '1');
            internal_rst <= '1';
        elsif rising_edge(clk) then
            -- Shift in combined reset (active when either rst or hba_reset)
            rst_sync <= rst_sync(1 downto 0) & hba_reset;
            -- Synchronous deassert after 3 cycles clear
            internal_rst <= rst_sync(2) or hba_reset;
        end if;
    end process;

    ----------------------------------------------------------------------------
    -- PCIe Configuration Space
    ----------------------------------------------------------------------------
    u_pci_cfg : entity work.pci_cfg_msix
        generic map (
            G_VENDOR_ID        => x"1234",
            G_DEVICE_ID        => x"0106",
            G_REVISION         => x"01",
            G_CLASS_CODE       => x"010601",
            G_SUBSYS_VENDOR    => x"1234",
            G_SUBSYS_ID        => x"0002",
            G_BAR0_MASK        => x"FFFFF000",
            G_NUM_MSIX_VECTORS => 1,
            G_MSIX_CAP_OFFSET  => 16#50#,
            G_MSIX_TABLE_OFFSET => 16#800#,
            G_MSIX_PBA_OFFSET  => 16#C00#,
            G_HAS_PM_CAP       => true,
            G_PM_CAP_OFFSET    => 16#40#,
            G_PM_NEXT_CAP      => 16#50#,
            G_CAP_PTR          => 16#40#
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
            bar0_base      => pci_bar0_base_64,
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

    bar0_base <= pci_bar0_base_64(31 downto 0);

    ----------------------------------------------------------------------------
    -- HBA Global Registers
    ----------------------------------------------------------------------------
    u_regs_hba : entity work.ahci_regs_hba
        port map (
            clk          => clk,
            rst          => internal_rst,
            s_axi_in     => s_axi_in,
            s_axi_out    => s_axi_out,
            hba_reset    => hba_reset,
            int_enable   => int_enable,
            ahci_enable  => ahci_enable,
            port_is      => port_is,
            int_pending  => open,
            port_addr    => port_addr,
            port_wr_en   => port_wr_en,
            port_rd_en   => port_rd_en,
            port_wr_data => port_wr_data,
            port_rd_data => port_rd_data,
            em_led_activity => em_led_activity,
            em_led_locate   => em_led_locate,
            em_led_fault    => em_led_fault,
            port_activity   => engine_busy
        );

    ----------------------------------------------------------------------------
    -- Per-Port Registers (4 instances)
    ----------------------------------------------------------------------------
    gen_port_regs: for i in 0 to G_NUM_PORTS-1 generate
        u_regs_port : entity work.ahci_regs_port
            generic map (
                G_PORT_NUM => i
            )
            port map (
                clk          => clk,
                rst          => internal_rst,
                reg_addr     => port_addr(6 downto 0),
                reg_wr_en    => port_wr_en(i),
                reg_rd_en    => port_rd_en(i),
                reg_wr_data  => port_wr_data,
                reg_rd_data  => port_rd_data(i*32+31 downto i*32),
                clb_base     => clb_base(i),
                fb_base      => fb_base(i),
                cmd_start    => cmd_start(i),
                cmd_fre      => cmd_fre(i),
                cmd_clo      => cmd_clo(i),
                cmd_pod      => cmd_pod(i),
                cmd_sud      => cmd_sud(i),
                sctl_det     => sctl_det(i),
                sctl_spd     => sctl_spd(i),
                sctl_ipm     => sctl_ipm(i),
                ie_mask      => ie_mask(i),
                cmd_pma      => cmd_pma(i),
                fbs_en       => fbs_en(i),
                fbs_dev      => fbs_dev(i),
                fbs_sde_in   => fbs_sde_in(i),
                fbs_dwe_in   => fbs_dwe_in(i),
                fbs_dec_pulse=> fbs_dec_pulse(i),
                cmd_icc      => cmd_icc(i),
                cmd_alpe     => cmd_alpe(i),
                cmd_asp      => cmd_asp(i),
                cmd_apste    => cmd_apste(i),
                icc_clear    => icc_clear(i),
                ipm_status_in=> ipm_status_in(i),
                cmd_cr_in    => cmd_cr(i),
                cmd_fr_in    => cmd_fr(i),
                cmd_ccs_in   => cmd_ccs(i),
                tfd_sts_in   => tfd_sts(i),
                tfd_err_in   => tfd_err(i),
                sig_in       => sig_in(i),
                ssts_det_in  => ssts_det(i),
                ssts_spd_in  => ssts_spd(i),
                ssts_ipm_in  => ssts_ipm(i),
                serr_in      => serr_in(i),
                ci_set       => ci_set(i),
                ci_clear     => ci_clear(i),
                ci_out       => ci_out(i),
                is_set       => is_set(i),
                is_out       => port_is(i),
                is_reg_out   => is_reg(i),
                sact_clear   => sact_clear(i),
                sact_out     => sact_out(i),
                clo_clear_bsy_in => fsm_clo_clear_bsy(i)
            );
    end generate;

    ----------------------------------------------------------------------------
    -- Per-Port FSM (4 instances)
    ----------------------------------------------------------------------------
    gen_port_fsm: for i in 0 to G_NUM_PORTS-1 generate
        u_port_fsm : entity work.ahci_port_fsm
            generic map (
                G_PORT_NUM => i
            )
            port map (
                clk             => clk,
                rst             => internal_rst,
                cmd_st          => cmd_start(i),
                cmd_fre         => cmd_fre(i),
                cmd_clo         => cmd_clo(i),
                sctl_det        => sctl_det(i),
                cmd_cr          => cmd_cr(i),
                cmd_fr          => cmd_fr(i),
                phy_ready       => phy_ready(i),
                link_up         => link_up(i),
                oob_start       => phy_reset(i),
                oob_done        => oob_complete(i),
                det_status      => ssts_det(i),
                fis_rx_enable   => fsm_fis_rx_en(i),
                fis_rx_running  => fsm_fis_rx_run(i),
                cmd_engine_en   => fsm_cmd_en(i),
                cmd_engine_busy => engine_busy(i),
                pm_active       => pm_active(i),
                pm_wake         => pm_wake(i),
                error_active    => fsm_error_active(i),
                error_clear     => fsm_error_clear(i),
                pcs_set         => fsm_pcs_set(i),
                prcs_set        => fsm_prcs_set(i),
                clo_clear_bsy   => fsm_clo_clear_bsy(i),
                port_state      => port_state(i)
            );
    end generate;

    ----------------------------------------------------------------------------
    -- Per-Port PHY Interface (4 instances)
    ----------------------------------------------------------------------------
    gen_phy_if: for i in 0 to G_NUM_PORTS-1 generate
        u_phy_if : entity work.sata_phy_if
            port map (
                clk             => clk,
                rst             => internal_rst,
                phy_reset       => phy_reset(i),
                phy_enable      => '1',
                phy_ready       => phy_ready(i),
                link_up         => link_up(i),
                oob_complete    => oob_complete(i),
                speed_neg       => open,
                oob_state       => open,
                oob_error       => open,
                tx_data         => phy_tx_data(i),
                tx_primitive    => phy_tx_prim(i),
                tx_valid        => phy_tx_valid(i),
                tx_ready        => phy_tx_ready(i),
                rx_data         => phy_rx_data(i),
                rx_primitive    => phy_rx_prim(i),
                rx_valid        => phy_rx_valid(i),
                rx_align        => open,
                ext_tx_data     => sata_phy_out(i).tx_data,
                ext_tx_charisk  => sata_phy_out(i).tx_charisk,
                ext_tx_valid    => sata_phy_out(i).tx_valid,
                ext_rx_data     => sata_phy_in(i).rx_data,
                ext_rx_charisk  => sata_phy_in(i).rx_charisk,
                ext_rx_valid    => sata_phy_in(i).rx_valid,
                oob_tx_comreset => sata_phy_out(i).oob_comreset,
                oob_tx_comwake  => sata_phy_out(i).oob_comwake,
                oob_rx_cominit  => sata_phy_in(i).oob_cominit,
                oob_rx_comwake  => sata_phy_in(i).oob_comwake
            );
    end generate;

    ----------------------------------------------------------------------------
    -- Per-Port Link Layer (4 instances)
    ----------------------------------------------------------------------------
    gen_link_layer: for i in 0 to G_NUM_PORTS-1 generate
        u_link_layer : entity work.sata_link_layer
            port map (
                clk             => clk,
                rst             => internal_rst,
                phy_ready       => phy_ready(i),
                phy_tx_data     => phy_tx_data(i),
                phy_tx_primitive=> phy_tx_prim(i),
                phy_tx_valid    => phy_tx_valid(i),
                phy_tx_ready    => phy_tx_ready(i),
                phy_rx_data     => phy_rx_data(i),
                phy_rx_primitive=> phy_rx_prim(i),
                phy_rx_valid    => phy_rx_valid(i),
                tx_fis_data     => link_tx_fis_data(i),
                tx_fis_valid    => link_tx_fis_valid(i),
                tx_fis_first    => link_tx_fis_first(i),
                tx_fis_last     => link_tx_fis_last(i),
                tx_fis_ready    => link_tx_fis_ready(i),
                rx_fis_data     => link_rx_fis_data(i),
                rx_fis_valid    => link_rx_fis_valid(i),
                rx_fis_first    => link_rx_fis_first(i),
                rx_fis_last     => link_rx_fis_last(i),
                rx_fis_ready    => link_rx_fis_ready(i),
                pm_req_type     => pm_req_type(i),
                pm_req_valid    => pm_req_valid(i),
                pm_req_ack      => pm_req_ack(i),
                pm_req_nak      => pm_req_nak(i),
                dev_pm_req_type => dev_pm_req_type(i),
                dev_pm_req_valid=> dev_pm_req_valid(i),
                dev_pm_accept   => dev_pm_accept(i),
                dev_pm_reject   => dev_pm_reject(i),
                pm_active       => pm_active(i),
                pm_wake         => pm_wake(i),
                dmat_received   => open,
                link_state      => open,
                link_error      => link_error(i),
                crc_error       => crc_error(i),
                frame_error     => frame_error(i)
            );
    end generate;

    ----------------------------------------------------------------------------
    -- Per-Port FIS TX/RX (4 instances)
    -- Bridges between port_engine (FIS records) and link_layer (raw dwords)
    ----------------------------------------------------------------------------
    gen_fis_txrx: for i in 0 to G_NUM_PORTS-1 generate
        u_fis_txrx : entity work.sata_fis_txrx
            port map (
                clk             => clk,
                rst             => internal_rst,
                -- Link layer TX interface
                link_tx_data    => link_tx_fis_data(i),
                link_tx_valid   => link_tx_fis_valid(i),
                link_tx_first   => link_tx_fis_first(i),
                link_tx_last    => link_tx_fis_last(i),
                link_tx_ready   => link_tx_fis_ready(i),
                -- Link layer RX interface
                link_rx_data    => link_rx_fis_data(i),
                link_rx_valid   => link_rx_fis_valid(i),
                link_rx_first   => link_rx_fis_first(i),
                link_rx_last    => link_rx_fis_last(i),
                link_rx_ready   => link_rx_fis_ready(i),
                -- Command interface (Register H2D FIS TX)
                cmd_valid       => eng_h2d_valid(i),
                cmd_ready       => eng_h2d_ready(i),
                cmd_h2d_fis     => eng_h2d_fis(i),
                -- Data TX interface
                data_tx_valid   => eng_data_tx_valid(i),
                data_tx_data    => eng_data_tx_data(i),
                data_tx_last    => eng_data_tx_last(i),
                data_tx_ready   => eng_data_tx_ready(i),
                -- Data RX interface
                data_rx_valid   => eng_data_rx_valid(i),
                data_rx_data    => eng_data_rx_data(i),
                data_rx_first   => eng_data_rx_first(i),
                data_rx_last    => eng_data_rx_last(i),
                data_rx_ready   => eng_data_rx_ready(i),
                -- Received FIS notifications
                rx_fis_type     => open,
                rx_fis_valid    => open,
                -- Register D2H FIS received
                rx_d2h_valid    => eng_d2h_valid(i),
                rx_d2h_fis      => eng_d2h_fis(i),
                -- PIO Setup FIS received
                rx_pio_valid    => eng_pio_valid(i),
                rx_pio_fis      => eng_pio_fis(i),
                -- Set Device Bits FIS received
                rx_sdb_valid    => eng_sdb_valid(i),
                rx_sdb_fis      => eng_sdb_fis(i),
                -- DMA Activate received
                rx_dma_act      => eng_dma_act(i),
                -- Status
                tx_busy         => fis_tx_busy(i),
                rx_busy         => fis_rx_busy(i),
                fis_error       => fis_error(i),
                -- Raw FIS output (to port engine for unknown FIS capture)
                raw_fis_data    => raw_fis_data(i),
                raw_fis_valid   => raw_fis_valid(i),
                raw_fis_first   => raw_fis_first(i),
                raw_fis_last    => raw_fis_last(i)
            );
    end generate;

    ----------------------------------------------------------------------------
    -- Per-Port Engine (4 instances)
    ----------------------------------------------------------------------------
    gen_port_engine: for i in 0 to G_NUM_PORTS-1 generate
        u_port_engine : entity work.ahci_port_engine
            generic map (
                G_PORT_NUM => i
            )
            port map (
                clk             => clk,
                rst             => internal_rst,
                enable          => fsm_cmd_en(i),
                busy            => engine_busy(i),
                clb_base        => clb_base(i),
                fb_base         => fb_base(i),
                ci_set          => ci_out(i),
                ci_clear        => ci_clear(i),
                sact_in         => sact_out(i),
                sact_clear      => sact_clear(i),
                current_slot    => cmd_ccs(i),
                is_dhrs         => engine_is_dhrs(i),
                is_pss          => engine_is_pss(i),
                is_dss          => engine_is_dss(i),
                is_sdbs         => engine_is_sdbs(i),
                is_dps          => engine_is_dps(i),
                is_tfes         => engine_is_tfes(i),
                tfd_sts         => tfd_sts(i),
                tfd_err         => tfd_err(i),
                sig_out         => sig_in(i),
                pma             => cmd_pma(i),
                fbs_en          => fbs_en(i),
                fbs_dev         => fbs_dev(i),
                fbs_sde_set     => fbs_sde_set(i),
                fbs_dwe_out     => fbs_dwe_out(i),
                is_ipms         => engine_is_ipms(i),
                cmd_icc         => cmd_icc(i),
                cmd_alpe        => cmd_alpe(i),
                cmd_asp         => cmd_asp(i),
                cmd_apste       => cmd_apste(i),
                sctl_ipm_in     => sctl_ipm(i),
                pm_req_type     => pm_req_type(i),
                pm_req_valid    => pm_req_valid(i),
                pm_req_ack      => pm_req_ack(i),
                pm_req_nak      => pm_req_nak(i),
                dev_pm_req_valid=> dev_pm_req_valid(i),
                dev_pm_req_type => dev_pm_req_type(i),
                dev_pm_accept   => dev_pm_accept(i),
                dev_pm_reject   => dev_pm_reject(i),
                pm_active       => pm_active(i),
                pm_wake         => pm_wake(i),
                ipm_out         => ipm_out(i),
                icc_clear       => icc_clear(i),
                sata_link_ready => link_up(i),
                -- FIS TX interface (port_engine -> FIS TXRX)
                fis_tx_h2d_valid=> eng_h2d_valid(i),
                fis_tx_h2d_ready=> eng_h2d_ready(i),
                fis_tx_h2d      => eng_h2d_fis(i),
                -- FIS RX interface (FIS TXRX -> port_engine)
                fis_rx_d2h_valid=> eng_d2h_valid(i),
                fis_rx_d2h      => eng_d2h_fis(i),
                fis_rx_pio_valid=> eng_pio_valid(i),
                fis_rx_pio      => eng_pio_fis(i),
                fis_rx_sdb_valid=> eng_sdb_valid(i),
                fis_rx_sdb      => eng_sdb_fis(i),
                fis_rx_dma_act  => eng_dma_act(i),
                raw_fis_data    => raw_fis_data(i),
                raw_fis_valid   => raw_fis_valid(i),
                raw_fis_first   => raw_fis_first(i),
                raw_fis_last    => raw_fis_last(i),
                data_tx_valid   => eng_data_tx_valid(i),
                data_tx_data    => eng_data_tx_data(i),
                data_tx_last    => eng_data_tx_last(i),
                data_tx_ready   => eng_data_tx_ready(i),
                data_rx_valid   => eng_data_rx_valid(i),
                data_rx_data    => eng_data_rx_data(i),
                data_rx_first   => eng_data_rx_first(i),
                data_rx_last    => eng_data_rx_last(i),
                data_rx_ready   => eng_data_rx_ready(i),
                dma_cmd_req     => dma_cmd_req(i),
                dma_cmd_addr    => dma_cmd_addr(i),
                dma_cmd_len     => dma_cmd_len(i),
                dma_cmd_grant   => dma_cmd_grant(i),
                dma_cmd_data    => arb_cmd_rd_resp.data,
                dma_cmd_valid   => dma_cmd_valid(i),
                dma_cmd_last    => dma_cmd_last(i),
                dma_cmd_rresp_err => dma_cmd_rresp_err(i),
                dma_prdt_req    => dma_prdt_req(i),
                dma_prdt_addr   => dma_prdt_addr(i),
                dma_prdt_len    => dma_prdt_len(i),
                dma_prdt_is_write => dma_prdt_is_write(i),
                dma_prdt_wr_strb_out => dma_prdt_wr_strb(i),
                dma_prdt_grant  => dma_prdt_grant(i),
                dma_prdt_rd_data => arb_prdt_rd_resp.data,
                dma_prdt_rd_valid => dma_prdt_rd_valid(i),
                dma_prdt_rd_last => dma_prdt_rd_last(i),
                dma_prdt_rd_ready => dma_prdt_rd_ready(i),
                dma_prdt_wr_data => dma_prdt_wr_data(i),
                dma_prdt_wr_valid => dma_prdt_wr_valid(i),
                dma_prdt_wr_last => dma_prdt_wr_last(i),
                dma_prdt_wr_ready => dma_prdt_wr_ready(i),
                dma_prdt_rresp_err => dma_prdt_rresp_err(i),
                dma_prdt_wr_bresp_valid => dma_prdt_wr_bresp_valid(i),
                dma_prdt_wr_bresp_err   => dma_prdt_wr_bresp_err(i),
                dma_fis_req      => dma_fis_req(i),
                dma_fis_addr     => dma_fis_addr(i),
                dma_fis_len      => dma_fis_len(i),
                dma_fis_grant    => dma_fis_grant(i),
                dma_fis_wr_data  => dma_fis_wr_data(i),
                dma_fis_wr_strb  => dma_fis_wr_strb(i),
                dma_fis_wr_valid => dma_fis_wr_valid(i),
                dma_fis_wr_last  => dma_fis_wr_last(i),
                dma_fis_wr_ready => dma_fis_wr_ready(i),
                dma_fis_wr_resp_err => arb_fis_wr_resp.bresp_error
            );

        -- Generate IS bits from engine events (aggregate assignment to avoid overlapping drivers)
        is_set(i) <= (
            PxIS_DHRS => engine_is_dhrs(i),
            PxIS_PSS  => engine_is_pss(i),
            PxIS_DSS  => engine_is_dss(i),
            PxIS_SDBS => engine_is_sdbs(i),
            PxIS_DPS  => engine_is_dps(i),
            PxIS_PCS  => fsm_pcs_set(i),
            PxIS_PRCS => fsm_prcs_set(i),
            PxIS_TFES => engine_is_tfes(i),
            PxIS_IPMS => engine_is_ipms(i),
            PxIS_IFS  => link_error(i) or frame_error(i),
            PxIS_HBDS => '0',
            others    => '0'
        );

        -- Generate SERR from link errors (aggregate assignment)
        serr_in(i) <= (
            PxSERR_DIAG_N => fsm_prcs_set(i),
            PxSERR_DIAG_C => crc_error(i),
            PxSERR_ERR_T  => frame_error(i),
            PxSERR_ERR_P  => fis_error(i),
            others         => '0'
        );

        -- FBS SDE/DWE: wire engine outputs back to register inputs
        fbs_sde_in(i)  <= fbs_sde_set(i);
        fbs_dwe_in(i)  <= fbs_dwe_out(i);

        -- IPM status from microcode via engine
        ipm_status_in(i) <= ipm_out(i);

        -- Default SSTS SPD (IPM now driven by microcode)
        ssts_spd(i) <= SPD_GEN1 when link_up(i) = '1' else SPD_NO_DEVICE;
        ssts_ipm(i) <= ipm_out(i) when ipm_out(i) /= "0000" else
                       IPM_ACTIVE when link_up(i) = '1' else
                       IPM_NOT_PRESENT;

        -- FIS receive running
        fsm_fis_rx_run(i) <= fsm_fis_rx_en(i) and link_up(i);

        -- Error active driven by error latch
        fsm_error_active(i) <= error_latch(i);

        -- CI set from SW writes (already handled in regs)
        ci_set(i) <= (others => '0');  -- Set via SW register write

    end generate;

    ----------------------------------------------------------------------------
    -- Default drivers for unused ports (when G_NUM_PORTS < 4)
    -- Ensures clean simulation (no 'U') and safe synthesis
    ----------------------------------------------------------------------------
    gen_unused_ports: for i in G_NUM_PORTS to 3 generate
        sata_phy_out(i) <= (tx_data => (others => '0'),
                            tx_charisk => (others => '0'),
                            tx_valid => '0',
                            oob_comreset => '0',
                            oob_comwake => '0');
        port_rd_data((i+1)*32-1 downto i*32) <= (others => '0');
        phy_ready(i)    <= '0';
        link_up(i)      <= '0';
        oob_complete(i) <= '0';
        phy_reset(i)    <= '0';
        engine_busy(i)  <= '0';
        is_set(i)       <= (others => '0');
        is_reg(i)       <= (others => '0');
        ie_mask(i)      <= (others => '0');
        serr_in(i)      <= (others => '0');
        ci_set(i)       <= (others => '0');
        ci_clear(i)     <= (others => '0');
        sact_clear(i)   <= (others => '0');
        tfd_sts(i)      <= (others => '0');
        tfd_err(i)      <= (others => '0');
        sig_in(i)       <= (others => '0');
        ssts_det(i)     <= (others => '0');
        ssts_spd(i)     <= (others => '0');
        ssts_ipm(i)     <= (others => '0');
        cmd_cr(i)       <= '0';
        cmd_fr(i)       <= '0';
        cmd_ccs(i)      <= (others => '0');
        error_latch(i)  <= '0';
        dma_cmd_req(i)  <= '0';
        dma_fis_req(i)  <= '0';
        dma_prdt_req(i) <= '0';
        fsm_fis_rx_run(i) <= '0';
        fsm_error_active(i) <= '0';
        port_is(i)      <= '0';
    end generate;

    ----------------------------------------------------------------------------
    -- Error Latch (per-port)
    -- Latches fatal errors until cleared by port FSM error recovery
    ----------------------------------------------------------------------------
    gen_error_latch: for i in 0 to G_NUM_PORTS-1 generate
        process(clk)
        begin
            if rising_edge(clk) then
                if internal_rst = '1' or fsm_error_clear(i) = '1' then
                    error_latch(i) <= '0';
                elsif engine_is_tfes(i) = '1' or
                      link_error(i) = '1' or
                      frame_error(i) = '1' or
                      fis_error(i) = '1' then
                    error_latch(i) <= '1';
                end if;
            end if;
        end process;
    end generate;

    ----------------------------------------------------------------------------
    -- DMA Port Multiplexing (round-robin arbitration for fairness)
    ----------------------------------------------------------------------------
    process(clk)
        variable found : boolean;
        variable idx   : natural range 0 to 3;
    begin
        if rising_edge(clk) then
            if internal_rst = '1' then
                cmd_port_sel  <= 0;
                fis_port_sel  <= 0;
                prdt_port_sel <= 0;
            else
                -- Command DMA port selection (round-robin from last_sel+1)
                found := false;
                for offset in 1 to G_NUM_PORTS loop
                    if not found then
                        idx := (cmd_port_sel + offset) mod G_NUM_PORTS;
                        if dma_cmd_req(idx) = '1' then
                            cmd_port_sel <= idx;
                            found := true;
                        end if;
                    end if;
                end loop;

                -- FIS DMA port selection (round-robin)
                found := false;
                for offset in 1 to G_NUM_PORTS loop
                    if not found then
                        idx := (fis_port_sel + offset) mod G_NUM_PORTS;
                        if dma_fis_req(idx) = '1' then
                            fis_port_sel <= idx;
                            found := true;
                        end if;
                    end if;
                end loop;

                -- PRDT DMA port selection (round-robin)
                found := false;
                for offset in 1 to G_NUM_PORTS loop
                    if not found then
                        idx := (prdt_port_sel + offset) mod G_NUM_PORTS;
                        if dma_prdt_req(idx) = '1' then
                            prdt_port_sel <= idx;
                            found := true;
                        end if;
                    end if;
                end loop;
            end if;
        end if;
    end process;

    -- Aggregate DMA requests to arbiter records
    -- CMD read channel
    arb_cmd_rd_req.valid <= dma_cmd_req(cmd_port_sel);
    arb_cmd_rd_req.addr  <= dma_cmd_addr(cmd_port_sel);
    arb_cmd_rd_req.len   <= '0' & dma_cmd_len(cmd_port_sel);

    -- FIS write channel
    arb_fis_wr_req.valid <= dma_fis_req(fis_port_sel);
    arb_fis_wr_req.addr  <= dma_fis_addr(fis_port_sel);
    arb_fis_wr_req.len   <= '0' & dma_fis_len(fis_port_sel);

    -- PRDT read channel (used when prdt_is_write='0')
    arb_prdt_rd_req.valid <= dma_prdt_req(prdt_port_sel) and not dma_prdt_is_write(prdt_port_sel);
    arb_prdt_rd_req.addr  <= dma_prdt_addr(prdt_port_sel);
    arb_prdt_rd_req.len   <= dma_prdt_len(prdt_port_sel);

    -- PRDT write channel (used when prdt_is_write='1')
    arb_prdt_wr_req.valid <= dma_prdt_req(prdt_port_sel) and dma_prdt_is_write(prdt_port_sel);
    arb_prdt_wr_req.addr  <= dma_prdt_addr(prdt_port_sel);
    arb_prdt_wr_req.len   <= dma_prdt_len(prdt_port_sel);

    -- Distribute grants and data back to ports
    gen_dma_grants: for i in 0 to G_NUM_PORTS-1 generate
        dma_cmd_grant(i)  <= arb_cmd_rd_resp.ready when cmd_port_sel = i else '0';
        dma_cmd_valid(i)  <= arb_cmd_rd_resp.data_valid when cmd_port_sel = i else '0';
        dma_cmd_last(i)   <= arb_cmd_rd_resp.data_last when cmd_port_sel = i else '0';

        dma_fis_grant(i)  <= arb_fis_wr_resp.req_ready when fis_port_sel = i else '0';
        dma_fis_wr_ready(i) <= arb_fis_wr_resp.data_ready when fis_port_sel = i else '0';

        dma_prdt_grant(i) <= arb_prdt_rd_resp.ready or arb_prdt_wr_resp.req_ready when prdt_port_sel = i else '0';
        dma_prdt_rd_valid(i) <= arb_prdt_rd_resp.data_valid when prdt_port_sel = i else '0';
        dma_prdt_rd_last(i) <= arb_prdt_rd_resp.data_last when prdt_port_sel = i else '0';
        dma_prdt_wr_ready(i) <= arb_prdt_wr_resp.data_ready when prdt_port_sel = i else '0';
        dma_prdt_wr_bresp_valid(i) <= arb_prdt_wr_resp.bresp_valid when prdt_port_sel = i else '0';
        dma_prdt_wr_bresp_err(i)   <= arb_prdt_wr_resp.bresp_error when prdt_port_sel = i else '0';

        dma_cmd_rresp_err(i) <= arb_cmd_rd_resp.rresp_error when cmd_port_sel = i else '0';
        dma_prdt_rresp_err(i) <= arb_prdt_rd_resp.rresp_error when prdt_port_sel = i else '0';
    end generate;

    -- FIS DMA now driven by DMEM DMA engine inside port_engine.
    -- No separate fis_writer instantiation needed.

    -- Mux FIS write data from selected port to arbiter
    arb_fis_wr_data.data  <= dma_fis_wr_data(fis_port_sel);
    arb_fis_wr_data.strb  <= dma_fis_wr_strb(fis_port_sel);
    arb_fis_wr_data.valid <= dma_fis_wr_valid(fis_port_sel);
    arb_fis_wr_data.last  <= dma_fis_wr_last(fis_port_sel);

    -- PRDT read channel backpressure (muxed from selected port)
    arb_prdt_rd_data_ready <= dma_prdt_rd_ready(prdt_port_sel);

    -- PRDT write data (from first active port)
    arb_prdt_wr_data_s.data  <= dma_prdt_wr_data(prdt_port_sel);
    arb_prdt_wr_data_s.strb  <= dma_prdt_wr_strb(prdt_port_sel);
    arb_prdt_wr_data_s.valid <= dma_prdt_wr_valid(prdt_port_sel);
    arb_prdt_wr_data_s.last  <= dma_prdt_wr_last(prdt_port_sel);

    ----------------------------------------------------------------------------
    -- DMA Arbiter: named records → array assembly
    ----------------------------------------------------------------------------
    arb_rd_req_a(0)  <= arb_cmd_rd_req;
    arb_rd_req_a(1)  <= arb_prdt_rd_req;
    arb_cmd_rd_resp  <= arb_rd_resp_a(0);
    arb_prdt_rd_resp <= arb_rd_resp_a(1);

    arb_wr_req_a(0)  <= arb_fis_wr_req;
    arb_wr_req_a(1)  <= arb_prdt_wr_req;
    arb_wr_data_a(0) <= arb_fis_wr_data;
    arb_wr_data_a(1) <= arb_prdt_wr_data_s;
    arb_fis_wr_resp  <= arb_wr_resp_a(0);
    arb_prdt_wr_resp <= arb_wr_resp_a(1);

    u_dma_arbiter : entity work.dma_arbiter
        generic map (
            G_NUM_RD_CH   => 2,
            G_NUM_WR_CH   => 2,
            G_ROUND_ROBIN => false
        )
        port map (
            clk           => clk,
            rst           => internal_rst,
            rd_req        => arb_rd_req_a,
            rd_resp       => arb_rd_resp_a,
            rd_data_ready => ('1', arb_prdt_rd_data_ready),
            wr_req        => arb_wr_req_a,
            wr_data       => arb_wr_data_a,
            wr_resp       => arb_wr_resp_a,
            wr_bresp_ready => (arb_fis_wr_bresp_ready, arb_prdt_wr_bresp_ready),
            m_axi_out     => arb_axi_out,
            m_axi_in      => arb_axi_in,
            axi_error     => open
        );

    -- AXI record → flat output
    m_axi_awvalid <= arb_axi_out.awvalid;
    m_axi_awaddr  <= arb_axi_out.awaddr;
    m_axi_awlen   <= arb_axi_out.awlen;
    m_axi_awsize  <= arb_axi_out.awsize;
    m_axi_awburst <= arb_axi_out.awburst;
    m_axi_wvalid  <= arb_axi_out.wvalid;
    m_axi_wdata   <= arb_axi_out.wdata;
    m_axi_wstrb   <= arb_axi_out.wstrb;
    m_axi_wlast   <= arb_axi_out.wlast;
    m_axi_bready  <= arb_axi_out.bready;
    m_axi_arvalid <= arb_axi_out.arvalid;
    m_axi_araddr  <= arb_axi_out.araddr;
    m_axi_arlen   <= arb_axi_out.arlen;
    m_axi_arsize  <= arb_axi_out.arsize;
    m_axi_arburst <= arb_axi_out.arburst;
    m_axi_rready  <= arb_axi_out.rready;

    -- Flat input → AXI record
    arb_axi_in.awready <= m_axi_awready;
    arb_axi_in.wready  <= m_axi_wready;
    arb_axi_in.bvalid  <= m_axi_bvalid;
    arb_axi_in.bresp   <= m_axi_bresp;
    arb_axi_in.arready <= m_axi_arready;
    arb_axi_in.rvalid  <= m_axi_rvalid;
    arb_axi_in.rdata   <= m_axi_rdata;
    arb_axi_in.rresp   <= m_axi_rresp;
    arb_axi_in.rlast   <= m_axi_rlast;

    ----------------------------------------------------------------------------
    -- Interrupt Aggregation
    ----------------------------------------------------------------------------
    u_irq_agg : entity work.ahci_irq_agg
        generic map (
            G_NUM_PORTS => G_NUM_PORTS
        )
        port map (
            clk          => clk,
            rst          => internal_rst,
            ghc_ie       => int_enable,
            port0_is     => is_reg(0),
            port0_ie     => ie_mask(0),
            port1_is     => is_reg(1),
            port1_ie     => ie_mask(1),
            port2_is     => is_reg(2),
            port2_ie     => ie_mask(2),
            port3_is     => is_reg(3),
            port3_ie     => ie_mask(3),
            global_is    => global_is,
            irq_pending  => irq_pending
        );

    ----------------------------------------------------------------------------
    -- MSI-X Engine
    ----------------------------------------------------------------------------
    msix_irq_req(0) <= irq_pending;

    u_msix_engine : entity work.msix_engine
        generic map (
            NUM_VECTORS => 1
        )
        port map (
            clk            => clk,
            rst            => internal_rst,
            msix_enable    => msix_enable,
            msix_func_mask => msix_func_mask,
            tbl_addr       => msix_tbl_addr,
            tbl_wr_en      => msix_tbl_wr_en,
            tbl_wr_data    => msix_tbl_wr_data,
            tbl_rd_data    => msix_tbl_rd_data,
            pba_rd_data    => msix_pba_rd_data,
            irq_req        => msix_irq_req,
            irq_ack        => open,
            m_axi_out      => msi_axi_out,
            m_axi_in       => msi_axi_in
        );

end architecture rtl;
