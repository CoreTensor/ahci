-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- app_core.vhd
-- Standard: VHDL-2008
-- APP (AHCI Policy Processor): RV32I subset + AHCI-specific extensions
-- Pattern: npp_core.vhd (NVMe Policy Processor)
-- Reference: app_isa_pkg.vhd for instruction encodings

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;
use work.sata_pkg.all;
use work.app_isa_pkg.all;
use work.rv32i_base_pkg.all;
use work.app_ucode_pkg.all;
use work.app_dmem_pkg.all;
use work.safe_numeric_pkg.all;

entity app_core is
    generic (
        IMEM_SIZE_WORDS : positive := 768;
        DMEM_SIZE_WORDS : positive := APP_DMEM_SIZE_WORDS;
        G_WDT_TIMEOUT   : natural  := 2**24 - 1
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Control
        enable          : in  std_logic;
        run             : in  std_logic;
        halted          : out std_logic;

        -- Register interface (from ahci_regs_port)
        clb_base        : in  std_logic_vector(63 downto 0);
        fb_base         : in  std_logic_vector(63 downto 0);
        ci_set          : in  std_logic_vector(31 downto 0);
        ci_clear        : out std_logic_vector(31 downto 0);
        sact_in         : in  std_logic_vector(31 downto 0);
        sact_clear      : out std_logic_vector(31 downto 0);
        current_slot    : out std_logic_vector(4 downto 0);

        -- Interrupt outputs (single-cycle pulses)
        is_dhrs         : out std_logic;
        is_pss          : out std_logic;
        is_dss          : out std_logic;
        is_sdbs         : out std_logic;
        is_dps          : out std_logic;
        is_tfes         : out std_logic;
        is_ipms         : out std_logic;  -- Incorrect Port Multiplier Status

        -- Task File Data output
        tfd_sts         : out std_logic_vector(7 downto 0);
        tfd_err         : out std_logic_vector(7 downto 0);

        -- Device signature output
        sig_out         : out std_logic_vector(31 downto 0);

        -- Port Multiplier / FBS status inputs
        pma             : in  std_logic;  -- PxCMD.PMA
        fbs_en          : in  std_logic;  -- PxFBS.EN
        fbs_dev         : in  std_logic_vector(3 downto 0);  -- PxFBS.DEV

        -- FBS error outputs
        fbs_sde_set     : out std_logic;
        fbs_dwe_out     : out std_logic_vector(3 downto 0);

        -- Power Management inputs
        cmd_icc         : in  std_logic_vector(3 downto 0);  -- PxCMD.ICC
        cmd_alpe        : in  std_logic;  -- PxCMD.ALPE
        cmd_asp         : in  std_logic;  -- PxCMD.ASP
        cmd_apste       : in  std_logic;  -- PxCMD.APSTE
        sctl_ipm_in     : in  std_logic_vector(3 downto 0);  -- PxSCTL.IPM

        -- PM link layer interface
        pm_req_type     : out std_logic_vector(1 downto 0);  -- 0=none,1=partial,2=slumber
        pm_req_valid    : out std_logic;
        pm_req_ack      : in  std_logic;
        pm_req_nak      : in  std_logic;
        dev_pm_req_valid: in  std_logic;
        dev_pm_req_type : in  std_logic_vector(1 downto 0);
        dev_pm_accept   : out std_logic;
        dev_pm_reject   : out std_logic;
        pm_active       : in  std_logic;
        pm_wake         : in  std_logic;

        -- PM status output
        ipm_out         : out std_logic_vector(3 downto 0);
        icc_clear       : out std_logic;

        -- SATA link status
        sata_link_ready : in  std_logic;

        -- FIS TX interface
        fis_tx_h2d_valid : out std_logic;
        fis_tx_h2d_ready : in  std_logic;
        fis_tx_h2d       : out fis_reg_h2d_t;

        -- FIS RX interface
        fis_rx_d2h_valid : in  std_logic;
        fis_rx_d2h       : in  fis_reg_d2h_t;
        fis_rx_pio_valid : in  std_logic;
        fis_rx_pio       : in  fis_pio_setup_t;
        fis_rx_sdb_valid : in  std_logic;
        fis_rx_sdb       : in  fis_dev_bits_t;
        fis_rx_dma_act   : in  std_logic;

        -- Raw FIS input (for unknown FIS capture to DMEM)
        raw_fis_data_in  : in  std_logic_vector(31 downto 0);
        raw_fis_valid_in : in  std_logic;
        raw_fis_first_in : in  std_logic;
        raw_fis_last_in  : in  std_logic;

        -- DMA command fetch interface (to arbiter)
        dma_cmd_req     : out std_logic;
        dma_cmd_addr    : out std_logic_vector(63 downto 0);
        dma_cmd_len     : out std_logic_vector(7 downto 0);
        dma_cmd_grant   : in  std_logic;
        dma_cmd_data    : in  std_logic_vector(127 downto 0);
        dma_cmd_valid   : in  std_logic;
        dma_cmd_last    : in  std_logic;
        dma_cmd_rresp_err : in  std_logic;

        -- PRDT DMA interface (to PRDT engine)
        prdt_start      : out std_logic;
        prdt_base       : out std_logic_vector(63 downto 0);
        prdt_count      : out std_logic_vector(15 downto 0);
        prdt_direction  : out std_logic;
        prdt_done       : in  std_logic;
        prdt_error      : in  std_logic;
        prdt_bytes_xfrd : in  std_logic_vector(31 downto 0);
        prdt_dps_in     : in  std_logic;

        -- External DMEM read port (for DMEM DMA engine)
        dmem_ext_rd_addr : in  std_logic_vector(11 downto 0);
        dmem_ext_rd_data : out std_logic_vector(127 downto 0);
        dmem_dma_base    : out std_logic_vector(11 downto 0);

        -- Data FIS TX interface (for ATAPI ACMD)
        data_tx_valid    : out std_logic;
        data_tx_data     : out std_logic_vector(31 downto 0);
        data_tx_last     : out std_logic;
        data_tx_ready    : in  std_logic;

        -- DMEM DMA trigger/done interface
        dmem_dma_trigger : out std_logic;
        dmem_dma_ready   : in  std_logic;
        dmem_dma_addr    : out std_logic_vector(63 downto 0);
        dmem_dma_dwords  : out std_logic_vector(4 downto 0);
        dmem_dma_done    : in  std_logic;
        dmem_dma_error   : in  std_logic
    );
end entity app_core;

architecture rtl of app_core is

    ---------------------------------------------------------------------------
    -- Pipeline states
    ---------------------------------------------------------------------------
    type state_t is (
        S_IDLE,
        S_FETCH,
        S_FETCH_WAIT,
        S_DECODE,
        S_EXECUTE,
        S_MEMORY,
        S_MEM_ACCESS,
        S_WRITEBACK,
        S_WAIT_FIS_TX,
        S_WAIT_EVT,
        S_WAIT_DMA,
        S_WAIT_PRDT,
        S_WAIT_DMEM_DMA,
        S_SEND_DATA_BUF,
        S_CSR_WAIT,
        S_CSR_READ,
        S_HALT
    );

    signal state : state_t := S_IDLE;

    ---------------------------------------------------------------------------
    -- Register file
    ---------------------------------------------------------------------------
    type gpr_array_t is array (0 to 31) of std_logic_vector(31 downto 0);
    signal gprs : gpr_array_t := (others => (others => '0'));

    ---------------------------------------------------------------------------
    -- Instruction and data memory
    ---------------------------------------------------------------------------
    type imem_t is array (0 to IMEM_SIZE_WORDS-1) of std_logic_vector(31 downto 0);

    function init_imem return imem_t is
        constant ucode : app_ucode_t := init_app_ucode;
        variable mem : imem_t := (others => rv_nop);
    begin
        for i in ucode'range loop
            mem(i) := ucode(i);
        end loop;
        return mem;
    end function;

    signal imem : imem_t := init_imem;

    -- DMEM split into 4 banks for dual-port BRAM inference.
    -- Bank N holds words N, N+4, N+8, ... (stride-4 interleaving).
    -- External 128-bit read: all 4 banks at same row.
    -- Internal 32-bit access: select bank by addr[1:0], row by addr[11:2].
    constant DMEM_BANK_DEPTH : positive := DMEM_SIZE_WORDS / 4;
    type dmem_bank_t is array (0 to DMEM_BANK_DEPTH-1) of std_logic_vector(31 downto 0);

    function init_dmem_bank(bank_idx : natural) return dmem_bank_t is
        constant full : dmem_t := init_app_dmem;
        variable b : dmem_bank_t;
    begin
        for i in 0 to DMEM_BANK_DEPTH-1 loop
            b(i) := full(4*i + bank_idx);
        end loop;
        return b;
    end function;

    -- Dual copies per bank: _a for ext read + write, _b for int read + write
    -- Each copy is a true dual-port RAM (1 read + 1 write) -> infers DP16KD
    signal dmem_bank0_a : dmem_bank_t := init_dmem_bank(0);
    signal dmem_bank0_b : dmem_bank_t := init_dmem_bank(0);
    signal dmem_bank1_a : dmem_bank_t := init_dmem_bank(1);
    signal dmem_bank1_b : dmem_bank_t := init_dmem_bank(1);
    signal dmem_bank2_a : dmem_bank_t := init_dmem_bank(2);
    signal dmem_bank2_b : dmem_bank_t := init_dmem_bank(2);
    signal dmem_bank3_a : dmem_bank_t := init_dmem_bank(3);
    signal dmem_bank3_b : dmem_bank_t := init_dmem_bank(3);

    -- DMEM external (DMA) read outputs per bank
    signal dmem_ext_rd_0, dmem_ext_rd_1 : std_logic_vector(31 downto 0);
    signal dmem_ext_rd_2, dmem_ext_rd_3 : std_logic_vector(31 downto 0);

    -- DMEM internal read outputs per bank
    signal dmem_int_rd_0, dmem_int_rd_1 : std_logic_vector(31 downto 0);
    signal dmem_int_rd_2, dmem_int_rd_3 : std_logic_vector(31 downto 0);

    -- DMEM bank write interface (shared by FSM stores and FIS auto-writes)
    signal bank_wr_en     : std_logic_vector(3 downto 0) := "0000";
    signal bank_wr_row    : natural range 0 to DMEM_BANK_DEPTH-1 := 0;
    signal bank_wr_data_0 : std_logic_vector(31 downto 0) := (others => '0');
    signal bank_wr_data_1 : std_logic_vector(31 downto 0) := (others => '0');
    signal bank_wr_data_2 : std_logic_vector(31 downto 0) := (others => '0');
    signal bank_wr_data_3 : std_logic_vector(31 downto 0) := (others => '0');

    -- DMEM address computation
    signal dmem_ext_row : natural range 0 to DMEM_BANK_DEPTH-1 := 0;
    signal dmem_int_row : natural range 0 to DMEM_BANK_DEPTH-1 := 0;

    -- DMEM synchronous internal read mux output
    signal dmem_rd_word : std_logic_vector(31 downto 0) := (others => '0');

    -- FIS pending dword (for 5th dword of D2H/PIO that hits bank 0 at different row)
    signal fis_dw4_pending  : std_logic := '0';
    signal fis_dw4_row      : natural range 0 to DMEM_BANK_DEPTH-1 := 0;
    signal fis_dw4_data     : std_logic_vector(31 downto 0) := (others => '0');

    -- IMEM sync read output
    signal imem_rd_data : std_logic_vector(31 downto 0);

    ---------------------------------------------------------------------------
    -- Program counter
    ---------------------------------------------------------------------------
    signal pc       : unsigned(31 downto 0) := (others => '0');
    signal pc_next  : unsigned(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Current instruction
    ---------------------------------------------------------------------------
    signal instr    : std_logic_vector(31 downto 0) := (others => '0');

    -- Decoded fields
    signal opcode   : std_logic_vector(6 downto 0);
    signal rd_addr  : unsigned(4 downto 0);
    signal funct3   : std_logic_vector(2 downto 0);
    signal rs1_addr : unsigned(4 downto 0);
    signal rs2_addr : unsigned(4 downto 0);
    signal funct7   : std_logic_vector(6 downto 0);
    signal rs1_data : std_logic_vector(31 downto 0);
    signal rs2_data : std_logic_vector(31 downto 0);

    -- Immediates
    signal imm_i    : signed(31 downto 0);
    signal imm_s    : signed(31 downto 0);
    signal imm_b    : signed(31 downto 0);
    signal imm_u    : signed(31 downto 0);
    signal imm_j    : signed(31 downto 0);

    ---------------------------------------------------------------------------
    -- Writeback
    ---------------------------------------------------------------------------
    signal wb_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal wb_en    : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Memory access
    ---------------------------------------------------------------------------
    signal mem_addr : unsigned(31 downto 0) := (others => '0');
    signal mem_we   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- CSR register file (64 registers, 6-bit address: rs1[4:0] | funct7[0])
    ---------------------------------------------------------------------------
    type csr_array_t is array (0 to 63) of std_logic_vector(31 downto 0);
    signal csrs_r : csr_array_t := (others => (others => '0'));

    -- Registered CSR read (avoids 6-level mux tree on ECP5)
    signal csr_rd_addr : natural range 0 to 63 := 0;
    signal csr_rd_data : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Event capture (sticky until cleared by WAIT_EVT match)
    ---------------------------------------------------------------------------
    signal evt_d2h_valid  : std_logic := '0';
    signal evt_pio_valid  : std_logic := '0';
    signal evt_sdb_valid  : std_logic := '0';
    signal evt_dma_act    : std_logic := '0';
    signal evt_ci_change  : std_logic := '0';
    signal prev_ci        : std_logic_vector(31 downto 0) := (others => '0');

    -- Latched FIS data for event processing
    signal latched_d2h    : fis_reg_d2h_t := FIS_REG_D2H_INIT;
    signal latched_sdb    : fis_dev_bits_t := FIS_DEV_BITS_INIT;
    signal latched_pio_xfer_cnt : std_logic_vector(15 downto 0) := (others => '0');
    signal latched_pio_e_status : std_logic_vector(7 downto 0)  := (others => '0');

    ---------------------------------------------------------------------------
    -- Output registers
    ---------------------------------------------------------------------------
    signal halted_r       : std_logic := '1';
    signal ci_clear_r     : std_logic_vector(31 downto 0) := (others => '0');
    signal sact_clear_r   : std_logic_vector(31 downto 0) := (others => '0');
    signal tfd_sts_r      : std_logic_vector(7 downto 0) := ATA_STATUS_INIT;
    signal tfd_err_r      : std_logic_vector(7 downto 0) := x"00";
    signal sig_r          : std_logic_vector(31 downto 0) := AHCI_SIG_NO_DEVICE;

    signal is_dhrs_r      : std_logic := '0';
    signal is_pss_r       : std_logic := '0';
    signal is_dss_r       : std_logic := '0';
    signal is_sdbs_r      : std_logic := '0';
    signal is_dps_r       : std_logic := '0';
    signal is_tfes_r      : std_logic := '0';
    signal is_ipms_r      : std_logic := '0';

    -- PM/FBS output registers
    signal fbs_sde_set_r  : std_logic := '0';
    signal fbs_dwe_out_r  : std_logic_vector(3 downto 0) := (others => '0');
    signal pm_req_type_r  : std_logic_vector(1 downto 0) := (others => '0');
    signal pm_req_valid_r : std_logic := '0';
    signal dev_pm_accept_r: std_logic := '0';
    signal dev_pm_reject_r: std_logic := '0';
    signal ipm_out_r      : std_logic_vector(3 downto 0) := IPM_ACTIVE;
    signal icc_clear_r    : std_logic := '0';

    -- PM event capture
    signal evt_icc_change : std_logic := '0';
    signal evt_dev_pm_req : std_logic := '0';
    signal evt_pm_ack     : std_logic := '0';
    signal evt_pm_nak     : std_logic := '0';
    signal evt_pm_wake    : std_logic := '0';
    signal evt_idle_timeout : std_logic := '0';
    signal prev_icc       : std_logic_vector(3 downto 0) := (others => '0');

    -- ALPE idle counter (~7us at 150MHz, short for simulation)
    constant IDLE_TIMEOUT_CYCLES : natural := 2**10 - 1;
    signal idle_cnt       : natural range 0 to IDLE_TIMEOUT_CYCLES := 0;

    -- Latched RX pm_port
    signal latched_rx_pmport : std_logic_vector(3 downto 0) := (others => '0');

    -- Unknown FIS capture
    signal evt_ufis_valid : std_logic := '0';
    signal ufis_dword_cnt_r : natural range 0 to 16 := 0;
    signal ufis_capturing_r : std_logic := '0';

    -- PIO D-bit latch
    signal latched_pio_d : std_logic := '0';

    signal fis_tx_valid_r : std_logic := '0';
    signal h2d_fis        : fis_reg_h2d_t := FIS_REG_H2D_INIT;

    signal dma_cmd_req_r  : std_logic := '0';
    signal dma_cmd_addr_r : std_logic_vector(63 downto 0) := (others => '0');
    signal dma_cmd_len_r  : std_logic_vector(7 downto 0) := (others => '0');

    signal prdt_start_r   : std_logic := '0';
    signal prdt_base_r    : std_logic_vector(63 downto 0) := (others => '0');
    signal prdt_count_r   : std_logic_vector(15 downto 0) := (others => '0');
    signal prdt_dir_r     : std_logic := '0';

    -- DMA beat tracking
    signal dma_beat_cnt   : natural range 0 to 3 := 0;

    -- DMEM DMA output registers
    signal dmem_dma_trigger_r : std_logic := '0';
    signal dmem_dma_addr_r    : std_logic_vector(63 downto 0) := (others => '0');
    signal dmem_dma_dwords_r  : std_logic_vector(4 downto 0) := (others => '0');
    signal dmem_dma_base_r    : std_logic_vector(11 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Watchdog timer (timeout when core is stuck)
    ---------------------------------------------------------------------------
    -- ~100ms at 150 MHz = 15_000_000 cycles; use 2^24 ~ 16.7M for power-of-2
    signal wdt_cnt        : natural range 0 to G_WDT_TIMEOUT := 0;

    ---------------------------------------------------------------------------
    -- ALU temporaries (combinational)
    ---------------------------------------------------------------------------
    signal alu_eq       : std_logic;
    signal alu_lt       : std_logic;
    signal alu_ltu      : std_logic;

    -- SEND_DATA_BUF state: index into DMA_BUF CSRs
    signal sdb_idx        : natural range 0 to 3 := 0;
    signal sdb_count      : natural range 0 to 4 := 0;
    signal data_tx_valid_r: std_logic := '0';
    signal data_tx_data_r : std_logic_vector(31 downto 0) := (others => '0');
    signal data_tx_last_r : std_logic := '0';

    -- Saved previous run for edge detection
    signal run_prev     : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- CSR registered read (single pipeline stage → registered mux)
    ---------------------------------------------------------------------------
    p_csr_rd : process(clk)
    begin
        if rising_edge(clk) then
            csr_rd_data <= csrs_r(csr_rd_addr);
        end if;
    end process p_csr_rd;

    ---------------------------------------------------------------------------
    -- Output assignments
    ---------------------------------------------------------------------------
    halted          <= halted_r;
    ci_clear        <= ci_clear_r;
    sact_clear      <= sact_clear_r;
    current_slot    <= std_logic_vector(to_unsigned(
                         safe_to_nat(unsigned(csrs_r(APP_CSR_SLOT_NUM)(4 downto 0))), 5));
    tfd_sts         <= tfd_sts_r;
    tfd_err         <= tfd_err_r;
    sig_out         <= sig_r;

    is_dhrs         <= is_dhrs_r;
    is_pss          <= is_pss_r;
    is_dss          <= is_dss_r;
    is_sdbs         <= is_sdbs_r;
    is_dps          <= is_dps_r;
    is_tfes         <= is_tfes_r;
    is_ipms         <= is_ipms_r;

    fbs_sde_set     <= fbs_sde_set_r;
    fbs_dwe_out     <= fbs_dwe_out_r;
    pm_req_type     <= pm_req_type_r;
    pm_req_valid    <= pm_req_valid_r;
    dev_pm_accept   <= dev_pm_accept_r;
    dev_pm_reject   <= dev_pm_reject_r;
    ipm_out         <= ipm_out_r;
    icc_clear       <= icc_clear_r;

    fis_tx_h2d       <= h2d_fis;
    fis_tx_h2d_valid <= fis_tx_valid_r;

    dma_cmd_req     <= dma_cmd_req_r;
    dma_cmd_addr    <= dma_cmd_addr_r;
    dma_cmd_len     <= dma_cmd_len_r;

    prdt_start      <= prdt_start_r;
    prdt_base       <= prdt_base_r;
    prdt_count      <= prdt_count_r;
    prdt_direction  <= prdt_dir_r;

    dmem_dma_trigger <= dmem_dma_trigger_r;
    dmem_dma_addr    <= dmem_dma_addr_r;
    dmem_dma_dwords  <= dmem_dma_dwords_r;
    dmem_dma_base    <= dmem_dma_base_r;

    data_tx_valid    <= data_tx_valid_r;
    data_tx_data     <= data_tx_data_r;
    data_tx_last     <= data_tx_last_r;

    ---------------------------------------------------------------------------
    -- DMEM address computation
    ---------------------------------------------------------------------------
    -- External: dmem_ext_rd_addr is a 4-aligned word address -> row = addr[11:2]
    dmem_ext_row <= safe_to_int(dmem_ext_rd_addr(11 downto 2));
    -- Internal: use write address during writes, else read address
    dmem_int_row <= bank_wr_row when bank_wr_en /= "0000"
                    else safe_to_int(std_logic_vector(mem_addr(13 downto 4)));

    ---------------------------------------------------------------------------
    -- DMEM banks: dual copies per bank for true dual-port BRAM inference.
    -- Copy _a: Port A = ext read, Port B = write  -> 1 DP16KD chain
    -- Copy _b: Port A = int read, Port B = write  -> 1 DP16KD chain
    -- Both copies receive identical writes.
    ---------------------------------------------------------------------------
    p_dmem_bank0_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_0 <= dmem_bank0_a(dmem_ext_row);
            if bank_wr_en(0) = '1' then
                dmem_bank0_a(bank_wr_row) <= bank_wr_data_0;
            end if;
        end if;
    end process;
    p_dmem_bank0_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_0 <= dmem_bank0_b(dmem_int_row);
            if bank_wr_en(0) = '1' then
                dmem_bank0_b(bank_wr_row) <= bank_wr_data_0;
            end if;
        end if;
    end process;

    p_dmem_bank1_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_1 <= dmem_bank1_a(dmem_ext_row);
            if bank_wr_en(1) = '1' then
                dmem_bank1_a(bank_wr_row) <= bank_wr_data_1;
            end if;
        end if;
    end process;
    p_dmem_bank1_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_1 <= dmem_bank1_b(dmem_int_row);
            if bank_wr_en(1) = '1' then
                dmem_bank1_b(bank_wr_row) <= bank_wr_data_1;
            end if;
        end if;
    end process;

    p_dmem_bank2_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_2 <= dmem_bank2_a(dmem_ext_row);
            if bank_wr_en(2) = '1' then
                dmem_bank2_a(bank_wr_row) <= bank_wr_data_2;
            end if;
        end if;
    end process;
    p_dmem_bank2_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_2 <= dmem_bank2_b(dmem_int_row);
            if bank_wr_en(2) = '1' then
                dmem_bank2_b(bank_wr_row) <= bank_wr_data_2;
            end if;
        end if;
    end process;

    p_dmem_bank3_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_3 <= dmem_bank3_a(dmem_ext_row);
            if bank_wr_en(3) = '1' then
                dmem_bank3_a(bank_wr_row) <= bank_wr_data_3;
            end if;
        end if;
    end process;
    p_dmem_bank3_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_3 <= dmem_bank3_b(dmem_int_row);
            if bank_wr_en(3) = '1' then
                dmem_bank3_b(bank_wr_row) <= bank_wr_data_3;
            end if;
        end if;
    end process;

    -- 128-bit external read output (all 4 banks concatenated)
    dmem_ext_rd_data <= dmem_ext_rd_3 & dmem_ext_rd_2 &
                        dmem_ext_rd_1 & dmem_ext_rd_0;

    -- 32-bit internal read mux (select bank by latched address)
    dmem_rd_word <= dmem_int_rd_0 when mem_addr(3 downto 2) = "00" else
                    dmem_int_rd_1 when mem_addr(3 downto 2) = "01" else
                    dmem_int_rd_2 when mem_addr(3 downto 2) = "10" else
                    dmem_int_rd_3;

    ---------------------------------------------------------------------------
    -- IMEM sync read (unconditional for BRAM inference)
    ---------------------------------------------------------------------------
    p_imem_rd : process(clk)
    begin
        if rising_edge(clk) then
            imem_rd_data <= imem(safe_to_nat(pc(11 downto 2)));
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Combinational decode
    ---------------------------------------------------------------------------
    opcode   <= instr(RV_OPCODE_HI downto RV_OPCODE_LO);
    rd_addr  <= unsigned(instr(RV_RD_HI downto RV_RD_LO));
    funct3   <= instr(RV_FUNCT3_HI downto RV_FUNCT3_LO);
    rs1_addr <= unsigned(instr(RV_RS1_HI downto RV_RS1_LO));
    rs2_addr <= unsigned(instr(RV_RS2_HI downto RV_RS2_LO));
    funct7   <= instr(RV_FUNCT7_HI downto RV_FUNCT7_LO);

    rs1_data <= (others => '0') when rs1_addr = 0 else gprs(safe_to_nat(rs1_addr));
    rs2_data <= (others => '0') when rs2_addr = 0 else gprs(safe_to_nat(rs2_addr));

    imm_i <= rv_imm_i(instr);
    imm_s <= rv_imm_s(instr);
    imm_b <= rv_imm_b(instr);
    imm_u <= rv_imm_u(instr);
    imm_j <= rv_imm_j(instr);

    alu_eq  <= '1' when rs1_data = rs2_data else '0';
    alu_lt  <= '1' when signed(rs1_data) < signed(rs2_data) else '0';
    alu_ltu <= '1' when unsigned(rs1_data) < unsigned(rs2_data) else '0';

    ---------------------------------------------------------------------------
    -- Main core FSM
    ---------------------------------------------------------------------------
    p_core : process(clk)
        variable alu_tmp       : signed(32 downto 0);
        variable take_branch   : std_logic;
        variable mem_word      : std_logic_vector(31 downto 0);
        variable mem_word_addr : unsigned(13 downto 0);
        variable byte_offset   : unsigned(1 downto 0);
        variable csr_addr_v    : natural;
        variable event_bitmap  : std_logic_vector(31 downto 0);
        variable fis_dw0       : std_logic_vector(31 downto 0);
        variable ufis_addr_v   : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' or enable = '0' then
                state          <= S_IDLE;
                pc             <= (others => '0');
                instr          <= (others => '0');
                wb_data        <= (others => '0');
                wb_en          <= '0';
                mem_addr       <= (others => '0');
                mem_we         <= '0';
                halted_r       <= '1';
                ci_clear_r     <= (others => '0');
                sact_clear_r   <= (others => '0');
                tfd_sts_r      <= ATA_STATUS_INIT;
                tfd_err_r      <= x"00";
                sig_r          <= AHCI_SIG_NO_DEVICE;
                is_dhrs_r      <= '0';
                is_pss_r       <= '0';
                is_dss_r       <= '0';
                is_sdbs_r      <= '0';
                is_dps_r       <= '0';
                is_tfes_r      <= '0';
                is_ipms_r      <= '0';
                fis_tx_valid_r <= '0';
                dma_cmd_req_r  <= '0';
                prdt_start_r   <= '0';
                evt_d2h_valid  <= '0';
                evt_pio_valid  <= '0';
                evt_sdb_valid  <= '0';
                evt_dma_act    <= '0';
                evt_ci_change  <= '0';
                evt_icc_change <= '0';
                evt_dev_pm_req <= '0';
                evt_pm_ack     <= '0';
                evt_pm_nak     <= '0';
                evt_pm_wake    <= '0';
                evt_idle_timeout <= '0';
                evt_ufis_valid <= '0';
                ufis_dword_cnt_r <= 0;
                ufis_capturing_r <= '0';
                latched_pio_d  <= '0';
                idle_cnt       <= 0;
                fbs_sde_set_r  <= '0';
                pm_req_valid_r <= '0';
                dev_pm_accept_r<= '0';
                dev_pm_reject_r<= '0';
                ipm_out_r      <= IPM_ACTIVE;
                icc_clear_r    <= '0';
                run_prev       <= '0';
                dma_beat_cnt   <= 0;
                dmem_dma_trigger_r <= '0';
                data_tx_valid_r <= '0';
                data_tx_data_r  <= (others => '0');
                data_tx_last_r  <= '0';
                sdb_idx        <= 0;
                sdb_count      <= 0;
                wdt_cnt        <= 0;
                bank_wr_en     <= "0000";
                fis_dw4_pending <= '0';
            else
                -- Defaults: clear single-cycle pulses
                wb_en          <= '0';
                mem_we         <= '0';
                bank_wr_en     <= "0000";
                ci_clear_r     <= (others => '0');
                sact_clear_r   <= (others => '0');
                is_dhrs_r      <= '0';
                is_pss_r       <= '0';
                is_dss_r       <= '0';
                is_sdbs_r      <= '0';
                is_dps_r       <= '0';
                is_tfes_r      <= '0';
                is_ipms_r      <= '0';
                prdt_start_r   <= '0';
                dmem_dma_trigger_r <= '0';
                fbs_sde_set_r  <= '0';
                pm_req_valid_r <= '0';
                dev_pm_accept_r<= '0';
                dev_pm_reject_r<= '0';
                icc_clear_r    <= '0';

                -- Track run edge
                run_prev <= run;

                -- Event capture (sticky): latch FIS RX events + auto-write to DMEM banks
                if fis_rx_d2h_valid = '1' then
                    evt_d2h_valid <= '1';
                    latched_d2h   <= fis_rx_d2h;
                    -- Also update TFD when idle (async D2H)
                    if state = S_IDLE then
                        tfd_sts_r <= fis_rx_d2h.status;
                        tfd_err_r <= fis_rx_d2h.error;
                        is_dhrs_r <= '1';
                    end if;
                    -- Auto-write D2H FIS to DMEM banks (5 dwords at RFIS offset)
                    -- DMEM_RFIS_BASE=16: dwords 0-3 at banks 0-3 row 4; dword 4 deferred
                    bank_wr_row     <= DMEM_RFIS_BASE / 4;
                    bank_wr_en      <= "1111";
                    bank_wr_data_0  <= fis_rx_d2h.error & fis_rx_d2h.status &
                                       fis_rx_d2h.reserved1 & fis_rx_d2h.i &
                                       fis_rx_d2h.reserved0 & fis_rx_d2h.pm_port &
                                       FIS_TYPE_REG_D2H;
                    bank_wr_data_1  <= fis_rx_d2h.device & fis_rx_d2h.lba_lo;
                    bank_wr_data_2  <= fis_rx_d2h.reserved2 & fis_rx_d2h.lba_hi;
                    bank_wr_data_3  <= fis_rx_d2h.reserved3 & fis_rx_d2h.count;
                    -- 5th dword deferred to next cycle (bank 0, different row)
                    fis_dw4_pending <= '1';
                    fis_dw4_row     <= (DMEM_RFIS_BASE + 4) / 4;
                    fis_dw4_data    <= (others => '0');
                end if;
                if fis_rx_pio_valid = '1' then
                    evt_pio_valid <= '1';
                    latched_pio_xfer_cnt <= fis_rx_pio.transfer_cnt;
                    latched_pio_e_status <= fis_rx_pio.e_status;
                    latched_pio_d <= fis_rx_pio.d;
                    -- Auto-write PIO Setup FIS to DMEM banks (5 dwords at PSFIS offset)
                    -- DMEM_PSFIS_BASE=8: dwords 0-3 at banks 0-3 row 2; dword 4 deferred
                    bank_wr_row     <= DMEM_PSFIS_BASE / 4;
                    bank_wr_en      <= "1111";
                    bank_wr_data_0  <= fis_rx_pio.error & fis_rx_pio.status &
                                       fis_rx_pio.reserved1 & fis_rx_pio.i &
                                       fis_rx_pio.d & fis_rx_pio.reserved0 &
                                       fis_rx_pio.pm_port & FIS_TYPE_PIO_SETUP;
                    bank_wr_data_1  <= fis_rx_pio.device & fis_rx_pio.lba_lo;
                    bank_wr_data_2  <= fis_rx_pio.reserved2 & fis_rx_pio.lba_hi;
                    bank_wr_data_3  <= fis_rx_pio.e_status & fis_rx_pio.reserved3 &
                                       fis_rx_pio.count;
                    -- 5th dword deferred to next cycle (bank 0, different row)
                    fis_dw4_pending <= '1';
                    fis_dw4_row     <= (DMEM_PSFIS_BASE + 4) / 4;
                    fis_dw4_data    <= x"0000" & fis_rx_pio.transfer_cnt;
                end if;
                if fis_rx_sdb_valid = '1' then
                    evt_sdb_valid <= '1';
                    latched_sdb   <= fis_rx_sdb;
                    -- Also fire SDBS when idle
                    if state = S_IDLE then
                        is_sdbs_r <= '1';
                    end if;
                    -- Auto-write SDB FIS to DMEM banks (2 dwords at SDBFIS offset)
                    -- DMEM_SDBFIS_BASE=22: bank 2 row 5, bank 3 row 5
                    bank_wr_row     <= DMEM_SDBFIS_BASE / 4;
                    bank_wr_en      <= "1100";
                    bank_wr_data_2  <= fis_rx_sdb.error &
                                       fis_rx_sdb.reserved2 & fis_rx_sdb.status_hi &
                                       fis_rx_sdb.reserved1 & fis_rx_sdb.status_lo &
                                       fis_rx_sdb.n & fis_rx_sdb.i &
                                       fis_rx_sdb.reserved0 & fis_rx_sdb.pm_port &
                                       FIS_TYPE_DEV_BITS;
                    bank_wr_data_3  <= fis_rx_sdb.protocol;
                end if;
                if fis_rx_dma_act = '1' then
                    evt_dma_act <= '1';
                end if;
                -- Unknown FIS capture: raw_fis dwords -> DMEM UFIS area via banks
                if raw_fis_first_in = '1' and raw_fis_valid_in = '1' then
                    ufis_capturing_r <= '1';
                    ufis_dword_cnt_r <= 1;
                    -- DMEM_UFIS_BASE=24: bank 0, row 6
                    bank_wr_row    <= DMEM_UFIS_BASE / 4;
                    bank_wr_en(0)  <= '1';
                    bank_wr_data_0 <= raw_fis_data_in;
                elsif ufis_capturing_r = '1' and raw_fis_valid_in = '1' then
                    if ufis_dword_cnt_r < 16 then
                        ufis_addr_v := DMEM_UFIS_BASE + ufis_dword_cnt_r;
                        bank_wr_row <= ufis_addr_v / 4;
                        case ufis_addr_v mod 4 is
                            when 0 => bank_wr_en(0) <= '1'; bank_wr_data_0 <= raw_fis_data_in;
                            when 1 => bank_wr_en(1) <= '1'; bank_wr_data_1 <= raw_fis_data_in;
                            when 2 => bank_wr_en(2) <= '1'; bank_wr_data_2 <= raw_fis_data_in;
                            when others => bank_wr_en(3) <= '1'; bank_wr_data_3 <= raw_fis_data_in;
                        end case;
                        ufis_dword_cnt_r <= ufis_dword_cnt_r + 1;
                    end if;
                    if raw_fis_last_in = '1' then
                        ufis_capturing_r <= '0';
                        -- Only fire unknown FIS event if it was NOT a known type
                        -- Known types (D2H, PIO, SDB, DMA Act) also emit raw_fis dwords
                        -- but they already have structured events. We detect "unknown"
                        -- by checking if none of the known FIS events fired on the
                        -- same last-dword cycle.
                        if fis_rx_d2h_valid = '0' and fis_rx_pio_valid = '0' and
                           fis_rx_sdb_valid = '0' and fis_rx_dma_act = '0' then
                            evt_ufis_valid <= '1';
                        end if;
                    end if;
                end if;

                -- Drain pending FIS dword 4 (from previous cycle's D2H/PIO FIS)
                -- Only drain when no new FIS is arriving (they never arrive back-to-back)
                if fis_dw4_pending = '1' and fis_rx_d2h_valid = '0' and fis_rx_pio_valid = '0' then
                    bank_wr_en(0)   <= '1';
                    bank_wr_row     <= fis_dw4_row;
                    bank_wr_data_0  <= fis_dw4_data;
                    fis_dw4_pending <= '0';
                end if;
                -- PRDT I-bit DPS interrupt
                if prdt_dps_in = '1' then
                    is_dps_r <= '1';
                end if;
                -- CI change detection
                if ci_set /= prev_ci then
                    evt_ci_change <= '1';
                end if;
                prev_ci <= ci_set;

                -- ICC change detection
                if cmd_icc /= prev_icc then
                    evt_icc_change <= '1';
                end if;
                prev_icc <= cmd_icc;

                -- PM event capture (sticky)
                if pm_req_ack = '1' then
                    evt_pm_ack <= '1';
                end if;
                if pm_req_nak = '1' then
                    evt_pm_nak <= '1';
                end if;
                if dev_pm_req_valid = '1' then
                    evt_dev_pm_req <= '1';
                end if;
                if pm_wake = '1' then
                    evt_pm_wake <= '1';
                end if;

                -- ALPE idle counter: fires when CI=0 and ALPE=1 and idle long enough
                if state = S_WAIT_EVT and ci_set = x"00000000" and cmd_alpe = '1' then
                    if idle_cnt = IDLE_TIMEOUT_CYCLES then
                        evt_idle_timeout <= '1';
                    else
                        idle_cnt <= idle_cnt + 1;
                    end if;
                else
                    idle_cnt <= 0;
                end if;

                -- Latch pm_port from received FIS
                if fis_rx_d2h_valid = '1' then
                    latched_rx_pmport <= fis_rx_d2h.pm_port;
                end if;
                if fis_rx_sdb_valid = '1' then
                    latched_rx_pmport <= fis_rx_sdb.pm_port;
                end if;

                -- Update read-only CSRs continuously
                csrs_r(APP_CSR_CI_PENDING)   <= ci_set;
                csrs_r(APP_CSR_SACT_PENDING) <= sact_in;
                csrs_r(APP_CSR_LINK_READY)   <= (0 => sata_link_ready, others => '0');
                csrs_r(APP_CSR_CLB_BASE_LO)  <= clb_base(31 downto 0);
                csrs_r(APP_CSR_CLB_BASE_HI)  <= clb_base(63 downto 32);
                csrs_r(APP_CSR_FB_BASE_LO)   <= fb_base(31 downto 0);
                csrs_r(APP_CSR_FB_BASE_HI)   <= fb_base(63 downto 32);

                -- Build event bitmap
                event_bitmap := (others => '0');
                event_bitmap(APP_EVT_D2H_VALID) := evt_d2h_valid;
                event_bitmap(APP_EVT_PIO_VALID) := evt_pio_valid;
                event_bitmap(APP_EVT_SDB_VALID) := evt_sdb_valid;
                event_bitmap(APP_EVT_DMA_ACT)   := evt_dma_act;
                event_bitmap(APP_EVT_CI_CHANGE)  := evt_ci_change;
                event_bitmap(APP_EVT_ICC_CHANGE) := evt_icc_change;
                event_bitmap(APP_EVT_DEV_PM_REQ) := evt_dev_pm_req;
                event_bitmap(APP_EVT_PM_ACK)     := evt_pm_ack;
                event_bitmap(APP_EVT_PM_NAK)     := evt_pm_nak;
                event_bitmap(APP_EVT_PM_WAKE)    := evt_pm_wake;
                event_bitmap(APP_EVT_IDLE_TIMEOUT) := evt_idle_timeout;
                event_bitmap(APP_EVT_UFIS_VALID) := evt_ufis_valid;
                csrs_r(APP_CSR_EVENT_BITMAP) <= event_bitmap;

                -- Update D2H/SDB CSRs from latched data
                csrs_r(APP_CSR_D2H_STATUS)   <= x"000000" & latched_d2h.status;
                csrs_r(APP_CSR_D2H_ERROR)    <= x"000000" & latched_d2h.error;
                csrs_r(APP_CSR_SDB_STATUS)   <= x"000000" & '0' & latched_sdb.status_hi &
                                                 '0' & latched_sdb.status_lo;
                csrs_r(APP_CSR_SDB_PROTOCOL) <= latched_sdb.protocol;

                -- Extended CSRs: PM, FBS, PM control
                csrs_r(APP_CSR_PMA_STATUS)   <= (0 => pma, others => '0');
                csrs_r(APP_CSR_FBS_STATUS)   <= (others => '0');
                csrs_r(APP_CSR_FBS_STATUS)(0) <= fbs_en;
                csrs_r(APP_CSR_FBS_STATUS)(PxFBS_DEV_HI downto PxFBS_DEV_LO) <= fbs_dev;
                csrs_r(APP_CSR_PM_STATUS)    <= (0 => dev_pm_req_valid, 1 => pm_active,
                                                 2 => pm_req_ack, 3 => pm_req_nak,
                                                 others => '0');
                csrs_r(APP_CSR_PM_DEV_TYPE)  <= (1 downto 0 => dev_pm_req_type(1 downto 0), others => '0');
                csrs_r(APP_CSR_ICC_VALUE)    <= (3 downto 0 => cmd_icc(3 downto 0), others => '0');
                csrs_r(APP_CSR_SCTL_IPM)     <= (3 downto 0 => sctl_ipm_in(3 downto 0), others => '0');
                csrs_r(APP_CSR_CMD_ALPE)     <= (0 => cmd_alpe, 1 => cmd_asp,
                                                 2 => cmd_apste, others => '0');
                csrs_r(APP_CSR_RX_PMPORT)    <= (3 downto 0 => latched_rx_pmport(3 downto 0), others => '0');
                csrs_r(APP_CSR_PIO_XFER_CNT)<= x"0000" & latched_pio_xfer_cnt;
                csrs_r(APP_CSR_PIO_E_STATUS) <= x"000000" & latched_pio_e_status;
                csrs_r(APP_CSR_PRDT_BYTES_XFRD) <= prdt_bytes_xfrd;
                csrs_r(APP_CSR_PIO_D_BIT)      <= (0 => latched_pio_d, others => '0');
                csrs_r(APP_CSR_UFIS_DWORD_CNT) <= std_logic_vector(to_unsigned(ufis_dword_cnt_r, 32));

                case state is
                    -----------------------------------------------------------
                    -- IDLE: wait for run signal
                    -----------------------------------------------------------
                    when S_IDLE =>
                        halted_r <= '1';
                        fis_tx_valid_r <= '0';
                        dma_cmd_req_r  <= '0';

                        if run = '1' then
                            halted_r <= '0';
                            -- Clear events only on initial rising edge
                            if run_prev = '0' then
                                evt_d2h_valid  <= '0';
                                evt_pio_valid  <= '0';
                                evt_sdb_valid  <= '0';
                                evt_dma_act    <= '0';
                                evt_ci_change  <= '0';
                                evt_icc_change <= '0';
                                evt_dev_pm_req <= '0';
                                evt_pm_ack     <= '0';
                                evt_pm_nak     <= '0';
                                evt_pm_wake    <= '0';
                                evt_idle_timeout <= '0';
                                evt_ufis_valid <= '0';
                            end if;
                            -- Start execution from PC=0
                            pc <= (others => '0');
                            state <= S_FETCH;
                        end if;

                    -----------------------------------------------------------
                    -- FETCH: wait for sync IMEM read (p_imem_rd)
                    -----------------------------------------------------------
                    when S_FETCH =>
                        state <= S_FETCH_WAIT;

                    -----------------------------------------------------------
                    -- FETCH_WAIT: sync IMEM data now valid
                    -----------------------------------------------------------
                    when S_FETCH_WAIT =>
                        instr <= imem_rd_data;
                        state <= S_DECODE;

                    -----------------------------------------------------------
                    -- DECODE: fields decoded combinationally
                    -----------------------------------------------------------
                    when S_DECODE =>
                        pc_next <= pc + 4;
                        state <= S_EXECUTE;

                    -----------------------------------------------------------
                    -- EXECUTE: all instruction logic
                    -----------------------------------------------------------
                    when S_EXECUTE =>
                        case opcode is

                            -- LUI
                            when RV_OP_LUI =>
                                wb_data <= std_logic_vector(imm_u);
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- AUIPC
                            when RV_OP_AUIPC =>
                                wb_data <= std_logic_vector(signed(pc) + imm_u);
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- JAL
                            when RV_OP_JAL =>
                                wb_data <= std_logic_vector(pc + 4);
                                pc_next <= unsigned(signed(pc) + imm_j);
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- JALR
                            when RV_OP_JALR =>
                                wb_data <= std_logic_vector(pc + 4);
                                pc_next <= unsigned((signed(rs1_data) + imm_i)) and not to_unsigned(1, 32);
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- BRANCH
                            when RV_OP_BRANCH =>
                                take_branch := '0';
                                case funct3 is
                                    when RV_FUNCT3_BEQ  => take_branch := alu_eq;
                                    when RV_FUNCT3_BNE  => take_branch := not alu_eq;
                                    when RV_FUNCT3_BLT  => take_branch := alu_lt;
                                    when RV_FUNCT3_BGE  => take_branch := not alu_lt;
                                    when RV_FUNCT3_BLTU => take_branch := alu_ltu;
                                    when RV_FUNCT3_BGEU => take_branch := not alu_ltu;
                                    when others => null;
                                end case;
                                if take_branch = '1' then
                                    pc_next <= unsigned(signed(pc) + imm_b);
                                end if;
                                state <= S_WRITEBACK;

                            -- LOAD
                            when RV_OP_LOAD =>
                                mem_addr <= unsigned(signed(rs1_data) + imm_i);
                                mem_we <= '0';
                                state <= S_MEMORY;

                            -- STORE
                            when RV_OP_STORE =>
                                mem_addr <= unsigned(signed(rs1_data) + imm_s);
                                mem_we <= '1';
                                state <= S_MEMORY;

                            -- OP-IMM
                            when RV_OP_OP_IMM =>
                                case funct3 is
                                    when RV_FUNCT3_ADD_SUB =>
                                        alu_tmp := resize(signed(rs1_data), 33) + resize(imm_i, 33);
                                        wb_data <= std_logic_vector(alu_tmp(31 downto 0));
                                    when RV_FUNCT3_SLT =>
                                        if signed(rs1_data) < imm_i then
                                            wb_data <= x"00000001";
                                        else
                                            wb_data <= x"00000000";
                                        end if;
                                    when RV_FUNCT3_SLTU =>
                                        if unsigned(rs1_data) < unsigned(std_logic_vector(imm_i)) then
                                            wb_data <= x"00000001";
                                        else
                                            wb_data <= x"00000000";
                                        end if;
                                    when RV_FUNCT3_XOR =>
                                        wb_data <= rs1_data xor std_logic_vector(imm_i);
                                    when RV_FUNCT3_OR =>
                                        wb_data <= rs1_data or std_logic_vector(imm_i);
                                    when RV_FUNCT3_AND =>
                                        wb_data <= rs1_data and std_logic_vector(imm_i);
                                    when RV_FUNCT3_SLL =>
                                        wb_data <= std_logic_vector(
                                            shift_left(unsigned(rs1_data),
                                                       safe_to_nat(instr(24 downto 20))));
                                    when RV_FUNCT3_SRL_SRA =>
                                        if funct7(5) = '1' then
                                            wb_data <= std_logic_vector(
                                                shift_right(signed(rs1_data),
                                                            safe_to_nat(instr(24 downto 20))));
                                        else
                                            wb_data <= std_logic_vector(
                                                shift_right(unsigned(rs1_data),
                                                            safe_to_nat(instr(24 downto 20))));
                                        end if;
                                    when others =>
                                        wb_data <= (others => '0');
                                end case;
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- OP
                            when RV_OP_OP =>
                                case funct3 is
                                    when RV_FUNCT3_ADD_SUB =>
                                        if funct7(5) = '1' then
                                            alu_tmp := resize(signed(rs1_data), 33) - resize(signed(rs2_data), 33);
                                        else
                                            alu_tmp := resize(signed(rs1_data), 33) + resize(signed(rs2_data), 33);
                                        end if;
                                        wb_data <= std_logic_vector(alu_tmp(31 downto 0));
                                    when RV_FUNCT3_SLL =>
                                        wb_data <= std_logic_vector(
                                            shift_left(unsigned(rs1_data),
                                                       safe_to_nat(rs2_data(4 downto 0))));
                                    when RV_FUNCT3_SLT =>
                                        if signed(rs1_data) < signed(rs2_data) then
                                            wb_data <= x"00000001";
                                        else
                                            wb_data <= x"00000000";
                                        end if;
                                    when RV_FUNCT3_SLTU =>
                                        if unsigned(rs1_data) < unsigned(rs2_data) then
                                            wb_data <= x"00000001";
                                        else
                                            wb_data <= x"00000000";
                                        end if;
                                    when RV_FUNCT3_XOR =>
                                        wb_data <= rs1_data xor rs2_data;
                                    when RV_FUNCT3_SRL_SRA =>
                                        if funct7(5) = '1' then
                                            wb_data <= std_logic_vector(
                                                shift_right(signed(rs1_data),
                                                            safe_to_nat(rs2_data(4 downto 0))));
                                        else
                                            wb_data <= std_logic_vector(
                                                shift_right(unsigned(rs1_data),
                                                            safe_to_nat(rs2_data(4 downto 0))));
                                        end if;
                                    when RV_FUNCT3_OR =>
                                        wb_data <= rs1_data or rs2_data;
                                    when RV_FUNCT3_AND =>
                                        wb_data <= rs1_data and rs2_data;
                                    when others =>
                                        wb_data <= (others => '0');
                                end case;
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- SYSTEM (EBREAK = halt)
                            when RV_OP_SYSTEM =>
                                state <= S_HALT;

                            -- FENCE (NOP)
                            when RV_OP_MISC_MEM =>
                                state <= S_WRITEBACK;

                            ---------------------------------------------------
                            -- CUSTOM-0: AHCI extensions
                            ---------------------------------------------------
                            when RV_OP_CUSTOM_0 =>
                                case funct3 is

                                    -- CSRS: rd <- CSR[{funct7[0], rs1[4:0]}]
                                    when APP_FUNCT3_CSRS =>
                                        csr_addr_v := safe_to_nat(rs1_addr) + (safe_to_nat(unsigned'("" & funct7(0))) * 32);
                                        csr_rd_addr <= csr_addr_v;
                                        state <= S_CSR_WAIT;

                                    -- CSRW: CSR[{funct7[0], rs1[4:0]}] <- rs2
                                    when APP_FUNCT3_CSRW =>
                                        csr_addr_v := safe_to_nat(rs1_addr) + (safe_to_nat(unsigned'("" & funct7(0))) * 32);

                                        -- Handle side effects for special CSRs
                                        if csr_addr_v = APP_CSR_CI_CLEAR then
                                            ci_clear_r <= rs2_data;
                                        elsif csr_addr_v = APP_CSR_SACT_CLEAR then
                                            sact_clear_r <= rs2_data;
                                        elsif csr_addr_v = APP_CSR_TFD_OUT_STS then
                                            tfd_sts_r <= rs2_data(7 downto 0);
                                        elsif csr_addr_v = APP_CSR_TFD_OUT_ERR then
                                            tfd_err_r <= rs2_data(7 downto 0);
                                        elsif csr_addr_v = APP_CSR_PM_CONTROL then
                                            pm_req_type_r  <= rs2_data(1 downto 0);
                                            pm_req_valid_r <= '1';
                                        elsif csr_addr_v = APP_CSR_PM_DEV_RESP then
                                            dev_pm_accept_r <= rs2_data(0);
                                            dev_pm_reject_r <= rs2_data(1);
                                        elsif csr_addr_v = APP_CSR_IPM_OUT then
                                            ipm_out_r <= rs2_data(3 downto 0);
                                        elsif csr_addr_v = APP_CSR_FBS_ERROR then
                                            fbs_sde_set_r <= '1';
                                            fbs_dwe_out_r <= rs2_data(3 downto 0);
                                        elsif csr_addr_v = APP_CSR_IS_IPMS then
                                            is_ipms_r <= rs2_data(0);
                                        elsif csr_addr_v = APP_CSR_ICC_VALUE then
                                            icc_clear_r <= '1';
                                        elsif csr_addr_v = APP_CSR_DMEM_DMA_BASE then
                                            dmem_dma_base_r <= rs2_data(11 downto 0);
                                        else
                                            csrs_r(csr_addr_v) <= rs2_data;
                                        end if;

                                        state <= S_WRITEBACK;

                                    -- SEND_FIS: funct7[0]=0 → H2D FIS; funct7[0]=1 → send DMA_BUF as Data FIS
                                    when APP_FUNCT3_SEND_FIS =>
                                        if funct7(0) = '0' then
                                            -- Build H2D FIS from CSRs, send
                                            fis_dw0 := csrs_r(APP_CSR_FIS_CMD);
                                            h2d_fis.fis_type    <= fis_dw0(7 downto 0);
                                            h2d_fis.pm_port     <= fis_dw0(11 downto 8);
                                            h2d_fis.reserved0   <= fis_dw0(14 downto 12);
                                            h2d_fis.c           <= fis_dw0(15);
                                            h2d_fis.command     <= fis_dw0(23 downto 16);
                                            h2d_fis.features_lo <= csrs_r(APP_CSR_FIS_FEATURES)(7 downto 0);
                                            h2d_fis.lba_lo      <= csrs_r(APP_CSR_FIS_LBA_LO)(23 downto 0);
                                            h2d_fis.device      <= csrs_r(APP_CSR_FIS_LBA_LO)(31 downto 24);
                                            h2d_fis.lba_hi      <= csrs_r(APP_CSR_FIS_LBA_HI)(23 downto 0);
                                            h2d_fis.features_hi <= csrs_r(APP_CSR_FIS_FEATURES)(15 downto 8);
                                            h2d_fis.count       <= csrs_r(APP_CSR_FIS_COUNT)(15 downto 0);
                                            h2d_fis.icc         <= csrs_r(APP_CSR_FIS_COUNT)(23 downto 16);
                                            h2d_fis.control     <= csrs_r(APP_CSR_FIS_COUNT)(31 downto 24);
                                            fis_tx_valid_r      <= '1';
                                            state               <= S_WAIT_FIS_TX;
                                        else
                                            -- SEND_DATA_BUF: send DMA_BUF[0..count-1] as Data FIS
                                            sdb_count <= safe_to_nat(rs1_data(2 downto 0));
                                            sdb_idx   <= 0;
                                            -- Present first dword immediately
                                            data_tx_data_r  <= csrs_r(APP_CSR_DMA_BUF0);
                                            data_tx_valid_r <= '1';
                                            if safe_to_nat(rs1_data(2 downto 0)) <= 1 then
                                                data_tx_last_r <= '1';
                                            else
                                                data_tx_last_r <= '0';
                                            end if;
                                            state <= S_SEND_DATA_BUF;
                                        end if;

                                    -- WAIT_EVT: stall until event matches mask
                                    when APP_FUNCT3_WAIT_EVT =>
                                        -- Check immediately
                                        if (event_bitmap and rs1_data) /= x"00000000" then
                                            -- Capture matched events before clearing
                                            csrs_r(APP_CSR_LAST_EVT_MATCH) <= event_bitmap and rs1_data;
                                            -- Clear matched events
                                            if (rs1_data(APP_EVT_D2H_VALID) and evt_d2h_valid) = '1' then
                                                evt_d2h_valid <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_PIO_VALID) and evt_pio_valid) = '1' then
                                                evt_pio_valid <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_SDB_VALID) and evt_sdb_valid) = '1' then
                                                evt_sdb_valid <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_DMA_ACT) and evt_dma_act) = '1' then
                                                evt_dma_act <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_CI_CHANGE) and evt_ci_change) = '1' then
                                                evt_ci_change <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_ICC_CHANGE) and evt_icc_change) = '1' then
                                                evt_icc_change <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_DEV_PM_REQ) and evt_dev_pm_req) = '1' then
                                                evt_dev_pm_req <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_PM_ACK) and evt_pm_ack) = '1' then
                                                evt_pm_ack <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_PM_NAK) and evt_pm_nak) = '1' then
                                                evt_pm_nak <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_PM_WAKE) and evt_pm_wake) = '1' then
                                                evt_pm_wake <= '0';
                                            end if;
                                            if (rs1_data(APP_EVT_IDLE_TIMEOUT) and evt_idle_timeout) = '1' then
                                                evt_idle_timeout <= '0';
                                                idle_cnt <= 0;
                                            end if;
                                            if (rs1_data(APP_EVT_UFIS_VALID) and evt_ufis_valid) = '1' then
                                                evt_ufis_valid <= '0';
                                            end if;
                                            state <= S_WRITEBACK;
                                        else
                                            state <= S_WAIT_EVT;
                                        end if;

                                    -- DMA_CMD: funct7[0]=0 → legacy DMA read; funct7[0]=1 → DMEM_DMA
                                    when APP_FUNCT3_DMA_CMD =>
                                        if funct7(0) = '0' then
                                            -- Legacy DMA read
                                            dma_cmd_addr_r <= std_logic_vector'(
                                                csrs_r(APP_CSR_DMA_ADDR_HI)
                                              & csrs_r(APP_CSR_DMA_ADDR_LO));
                                            dma_cmd_len_r  <= rs1_data(7 downto 0);
                                            dma_cmd_req_r  <= '1';
                                            dma_beat_cnt   <= 0;
                                            state          <= S_WAIT_DMA;
                                        else
                                            -- DMEM_DMA: trigger DMEM DMA write
                                            dmem_dma_addr_r   <= std_logic_vector'(
                                                csrs_r(APP_CSR_DMA_ADDR_HI)
                                              & csrs_r(APP_CSR_DMA_ADDR_LO));
                                            dmem_dma_dwords_r <= rs1_data(4 downto 0);
                                            dmem_dma_trigger_r <= '1';
                                            state <= S_WAIT_DMEM_DMA;
                                        end if;

                                    -- DMA_PRDT: start PRDT engine
                                    when APP_FUNCT3_DMA_PRDT =>
                                        prdt_base_r  <= std_logic_vector(
                                            unsigned(std_logic_vector'(
                                                csrs_r(APP_CSR_CMD_HDR_CTBA_HI)
                                              & csrs_r(APP_CSR_CMD_HDR_CTBA_LO)))
                                            + CMD_TBL_PRDT_OFFSET);
                                        prdt_count_r <= rs1_data(15 downto 0);
                                        prdt_dir_r   <= rs2_data(0);
                                        prdt_start_r <= '1';
                                        state        <= S_WAIT_PRDT;

                                    -- POST_INT: set interrupt bits
                                    when APP_FUNCT3_POST_INT =>
                                        if rs1_data(PxIS_DHRS) = '1' then is_dhrs_r <= '1'; end if;
                                        if rs1_data(PxIS_PSS)  = '1' then is_pss_r  <= '1'; end if;
                                        if rs1_data(PxIS_DSS)  = '1' then is_dss_r  <= '1'; end if;
                                        if rs1_data(PxIS_SDBS) = '1' then is_sdbs_r <= '1'; end if;
                                        if rs1_data(PxIS_DPS)  = '1' then is_dps_r  <= '1'; end if;
                                        if rs1_data(PxIS_TFES) = '1' then is_tfes_r <= '1'; end if;
                                        state <= S_WRITEBACK;

                                    -- HALT
                                    when APP_FUNCT3_HALT =>
                                        state <= S_HALT;

                                    when others =>
                                        state <= S_WRITEBACK;
                                end case;

                            -- Unknown opcode
                            when others =>
                                state <= S_WRITEBACK;

                        end case;

                    -----------------------------------------------------------
                    -- MEMORY: latch address for sync read, wait 1 cycle
                    -----------------------------------------------------------
                    when S_MEMORY =>
                        -- Address is on mem_addr; bank processes capture
                        -- dmem(mem_addr) this edge. Data valid next cycle.
                        state <= S_MEM_ACCESS;

                    -----------------------------------------------------------
                    -- MEM_ACCESS: sync read data valid, perform load/store
                    -----------------------------------------------------------
                    when S_MEM_ACCESS =>
                        mem_word_addr := mem_addr(15 downto 2);
                        byte_offset := mem_addr(1 downto 0);

                        if mem_we = '1' then
                            if safe_to_nat(mem_word_addr) < DMEM_SIZE_WORDS then
                                mem_word := dmem_rd_word;
                                case funct3 is
                                    when "000" =>  -- SB
                                        case byte_offset is
                                            when "00" => mem_word(7 downto 0)   := rs2_data(7 downto 0);
                                            when "01" => mem_word(15 downto 8)  := rs2_data(7 downto 0);
                                            when "10" => mem_word(23 downto 16) := rs2_data(7 downto 0);
                                            when others => mem_word(31 downto 24) := rs2_data(7 downto 0);
                                        end case;
                                    when "001" =>  -- SH
                                        case byte_offset(1) is
                                            when '0' => mem_word(15 downto 0)  := rs2_data(15 downto 0);
                                            when others => mem_word(31 downto 16) := rs2_data(15 downto 0);
                                        end case;
                                    when others =>  -- SW
                                        mem_word := rs2_data;
                                end case;
                                bank_wr_row <= safe_to_nat(mem_word_addr(13 downto 2));
                                case mem_word_addr(1 downto 0) is
                                    when "00" => bank_wr_en(0) <= '1'; bank_wr_data_0 <= mem_word;
                                    when "01" => bank_wr_en(1) <= '1'; bank_wr_data_1 <= mem_word;
                                    when "10" => bank_wr_en(2) <= '1'; bank_wr_data_2 <= mem_word;
                                    when others => bank_wr_en(3) <= '1'; bank_wr_data_3 <= mem_word;
                                end case;
                            end if;
                        else
                            if safe_to_nat(mem_word_addr) < DMEM_SIZE_WORDS then
                                mem_word := dmem_rd_word;
                            else
                                mem_word := (others => '0');
                            end if;
                            case funct3 is
                                when "000" =>  -- LB
                                    case byte_offset is
                                        when "00" => wb_data <= (31 downto 8 => mem_word(7)) & mem_word(7 downto 0);
                                        when "01" => wb_data <= (31 downto 8 => mem_word(15)) & mem_word(15 downto 8);
                                        when "10" => wb_data <= (31 downto 8 => mem_word(23)) & mem_word(23 downto 16);
                                        when others => wb_data <= (31 downto 8 => mem_word(31)) & mem_word(31 downto 24);
                                    end case;
                                when "001" =>  -- LH
                                    case byte_offset(1) is
                                        when '0' => wb_data <= (31 downto 16 => mem_word(15)) & mem_word(15 downto 0);
                                        when others => wb_data <= (31 downto 16 => mem_word(31)) & mem_word(31 downto 16);
                                    end case;
                                when "010" =>  -- LW
                                    wb_data <= mem_word;
                                when "100" =>  -- LBU
                                    case byte_offset is
                                        when "00" => wb_data <= x"000000" & mem_word(7 downto 0);
                                        when "01" => wb_data <= x"000000" & mem_word(15 downto 8);
                                        when "10" => wb_data <= x"000000" & mem_word(23 downto 16);
                                        when others => wb_data <= x"000000" & mem_word(31 downto 24);
                                    end case;
                                when "101" =>  -- LHU
                                    case byte_offset(1) is
                                        when '0' => wb_data <= x"0000" & mem_word(15 downto 0);
                                        when others => wb_data <= x"0000" & mem_word(31 downto 16);
                                    end case;
                                when others =>
                                    wb_data <= mem_word;
                            end case;
                            wb_en <= '1';
                        end if;
                        state <= S_WRITEBACK;

                    -----------------------------------------------------------
                    -- WRITEBACK: update GPRs and PC
                    -----------------------------------------------------------
                    when S_WRITEBACK =>
                        if wb_en = '1' and rd_addr /= 0 then
                            gprs(safe_to_nat(rd_addr)) <= wb_data;
                        end if;
                        pc <= pc_next;
                        state <= S_FETCH;

                    -----------------------------------------------------------
                    -- WAIT_FIS_TX: wait for FIS transmission
                    -----------------------------------------------------------
                    when S_WAIT_FIS_TX =>
                        if fis_tx_h2d_ready = '1' then
                            fis_tx_valid_r <= '0';
                            -- Clear events before waiting for response
                            evt_d2h_valid <= '0';
                            evt_pio_valid <= '0';
                            evt_sdb_valid <= '0';
                            evt_dma_act   <= '0';
                            pc <= pc_next;
                            state <= S_FETCH;
                        end if;

                    -----------------------------------------------------------
                    -- WAIT_EVT: stall until event matches mask
                    -----------------------------------------------------------
                    when S_WAIT_EVT =>
                        if (event_bitmap and rs1_data) /= x"00000000" then
                            -- Capture matched events before clearing
                            csrs_r(APP_CSR_LAST_EVT_MATCH) <= event_bitmap and rs1_data;
                            -- Clear matched events
                            if (rs1_data(APP_EVT_D2H_VALID) and evt_d2h_valid) = '1' then
                                evt_d2h_valid <= '0';
                            end if;
                            if (rs1_data(APP_EVT_PIO_VALID) and evt_pio_valid) = '1' then
                                evt_pio_valid <= '0';
                            end if;
                            if (rs1_data(APP_EVT_SDB_VALID) and evt_sdb_valid) = '1' then
                                evt_sdb_valid <= '0';
                            end if;
                            if (rs1_data(APP_EVT_DMA_ACT) and evt_dma_act) = '1' then
                                evt_dma_act <= '0';
                            end if;
                            if (rs1_data(APP_EVT_CI_CHANGE) and evt_ci_change) = '1' then
                                evt_ci_change <= '0';
                            end if;
                            if (rs1_data(APP_EVT_ICC_CHANGE) and evt_icc_change) = '1' then
                                evt_icc_change <= '0';
                            end if;
                            if (rs1_data(APP_EVT_DEV_PM_REQ) and evt_dev_pm_req) = '1' then
                                evt_dev_pm_req <= '0';
                            end if;
                            if (rs1_data(APP_EVT_PM_ACK) and evt_pm_ack) = '1' then
                                evt_pm_ack <= '0';
                            end if;
                            if (rs1_data(APP_EVT_PM_NAK) and evt_pm_nak) = '1' then
                                evt_pm_nak <= '0';
                            end if;
                            if (rs1_data(APP_EVT_PM_WAKE) and evt_pm_wake) = '1' then
                                evt_pm_wake <= '0';
                            end if;
                            if (rs1_data(APP_EVT_UFIS_VALID) and evt_ufis_valid) = '1' then
                                evt_ufis_valid <= '0';
                            end if;
                            pc <= pc_next;
                            state <= S_FETCH;
                        end if;
                        -- else: stay in S_WAIT_EVT

                    -----------------------------------------------------------
                    -- WAIT_DMA: wait for DMA command response
                    -----------------------------------------------------------
                    when S_WAIT_DMA =>
                        if dma_cmd_grant = '1' then
                            dma_cmd_req_r <= '0';
                        end if;

                        if dma_cmd_valid = '1' then
                            if dma_cmd_rresp_err = '1' then
                                -- Read error: post TFES and halt
                                is_tfes_r <= '1';
                                state <= S_HALT;
                            else
                                -- Store DMA response into DMA_BUF CSRs
                                csrs_r(APP_CSR_DMA_BUF0) <= dma_cmd_data(31 downto 0);
                                csrs_r(APP_CSR_DMA_BUF1) <= dma_cmd_data(63 downto 32);
                                csrs_r(APP_CSR_DMA_BUF2) <= dma_cmd_data(95 downto 64);
                                csrs_r(APP_CSR_DMA_BUF3) <= dma_cmd_data(127 downto 96);

                                if dma_cmd_last = '1' then
                                    pc <= pc_next;
                                    state <= S_FETCH;
                                end if;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- WAIT_PRDT: wait for PRDT engine completion
                    -----------------------------------------------------------
                    when S_WAIT_PRDT =>
                        prdt_start_r <= '0';
                        if prdt_done = '1' then
                            pc <= pc_next;
                            state <= S_FETCH;
                        elsif prdt_error = '1' then
                            -- PRDT error: post TFES and halt
                            is_tfes_r <= '1';
                            state <= S_HALT;
                        end if;

                    -----------------------------------------------------------
                    -- WAIT_DMEM_DMA: wait for DMEM DMA completion
                    -----------------------------------------------------------
                    when S_WAIT_DMEM_DMA =>
                        -- Assert trigger until ready handshake
                        if dmem_dma_trigger_r = '1' and dmem_dma_ready = '1' then
                            dmem_dma_trigger_r <= '0';
                        end if;

                        -- Wait for done pulse
                        if dmem_dma_done = '1' then
                            if dmem_dma_error = '1' then
                                -- DMA write failed: post TFES and halt
                                is_tfes_r <= '1';
                                state <= S_HALT;
                            else
                                pc <= pc_next;
                                state <= S_FETCH;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- SEND_DATA_BUF: send DMA_BUF dwords as Data FIS
                    -----------------------------------------------------------
                    when S_SEND_DATA_BUF =>
                        if data_tx_ready = '1' and data_tx_valid_r = '1' then
                            -- Handshake completed for current dword
                            if data_tx_last_r = '1' then
                                -- All dwords sent
                                data_tx_valid_r <= '0';
                                data_tx_last_r  <= '0';
                                pc <= pc_next;
                                state <= S_FETCH;
                            else
                                -- Advance to next dword
                                sdb_idx <= sdb_idx + 1;
                                case sdb_idx + 1 is
                                    when 1      => data_tx_data_r <= csrs_r(APP_CSR_DMA_BUF1);
                                    when 2      => data_tx_data_r <= csrs_r(APP_CSR_DMA_BUF2);
                                    when others => data_tx_data_r <= csrs_r(APP_CSR_DMA_BUF3);
                                end case;
                                if sdb_idx + 2 >= sdb_count then
                                    data_tx_last_r <= '1';
                                end if;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- CSR_WAIT/CSR_READ: 2-cycle pipeline for registered CSR read
                    -- Edge N (S_EXECUTE): csr_rd_addr set
                    -- Edge N+1 (S_CSR_WAIT): sync process latches data
                    -- Edge N+2 (S_CSR_READ): csr_rd_data valid, consume
                    -----------------------------------------------------------
                    when S_CSR_WAIT =>
                        state <= S_CSR_READ;

                    when S_CSR_READ =>
                        wb_data <= csr_rd_data;
                        wb_en <= '1';
                        state <= S_WRITEBACK;

                    -----------------------------------------------------------
                    -- HALT: core stopped
                    -----------------------------------------------------------
                    when S_HALT =>
                        halted_r <= '1';
                        fis_tx_valid_r <= '0';
                        dma_cmd_req_r  <= '0';
                        data_tx_valid_r <= '0';
                        state <= S_IDLE;

                    when others =>
                        state <= S_IDLE;

                end case;

                -------------------------------------------------------
                -- Watchdog: tick while running, reset on progress,
                -- fire TFES on timeout.  Placed after the state-machine
                -- case so it can override state on timeout.
                -------------------------------------------------------
                if state = S_IDLE or state = S_HALT or state = S_WAIT_EVT then
                    wdt_cnt <= 0;
                elsif fis_rx_d2h_valid = '1' or fis_rx_pio_valid = '1' or
                      fis_rx_sdb_valid = '1' or fis_rx_dma_act = '1' or
                      (state = S_WAIT_DMA and dma_cmd_valid = '1' and dma_cmd_last = '1') or
                      (state = S_WAIT_PRDT and prdt_done = '1') or
                      (state = S_WAIT_FIS_TX and fis_tx_h2d_ready = '1') then
                    wdt_cnt <= 0;
                elsif wdt_cnt = G_WDT_TIMEOUT then
                    is_tfes_r      <= '1';
                    halted_r       <= '1';
                    fis_tx_valid_r <= '0';
                    dma_cmd_req_r  <= '0';
                    data_tx_valid_r <= '0';
                    wdt_cnt        <= 0;
                    state          <= S_IDLE;
                else
                    wdt_cnt <= wdt_cnt + 1;
                end if;

                -------------------------------------------------------
                -- COMRESET detection: link dropped while running.
                -- Overrides everything above — abort and halt.
                -------------------------------------------------------
                if sata_link_ready = '0' and state /= S_IDLE and state /= S_HALT and state /= S_WAIT_EVT then
                    is_tfes_r      <= '1';
                    halted_r       <= '1';
                    fis_tx_valid_r <= '0';
                    dma_cmd_req_r  <= '0';
                    data_tx_valid_r <= '0';
                    wdt_cnt        <= 0;
                    state          <= S_IDLE;
                end if;

            end if;
        end if;
    end process;

end architecture rtl;
