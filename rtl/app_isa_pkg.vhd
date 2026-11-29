-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- app_isa_pkg.vhd
-- Standard: VHDL-2008
-- APP (AHCI Policy Processor) ISA: RV32I subset + AHCI-specific extensions
-- Pattern: npp_isa_pkg.vhd

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.rv32i_base_pkg.all;

package app_isa_pkg is
    -- Instruction type
    subtype app_instr_t is std_logic_vector(31 downto 0);

    ---------------------------------------------------------------------------
    -- AHCI Extension opcodes (custom-0 space, funct3 selects operation)
    ---------------------------------------------------------------------------
    constant APP_FUNCT3_CSRS     : std_logic_vector(2 downto 0) := "000"; -- rd <- CSR[rs1[4:0]]
    constant APP_FUNCT3_CSRW     : std_logic_vector(2 downto 0) := "001"; -- CSR[rs1[4:0]] <- rs2
    constant APP_FUNCT3_SEND_FIS : std_logic_vector(2 downto 0) := "010"; -- Build+send H2D FIS
    constant APP_FUNCT3_WAIT_EVT : std_logic_vector(2 downto 0) := "011"; -- Stall until event
    constant APP_FUNCT3_DMA_CMD  : std_logic_vector(2 downto 0) := "100"; -- DMA read command
    constant APP_FUNCT3_DMA_PRDT : std_logic_vector(2 downto 0) := "101"; -- Start PRDT engine
    constant APP_FUNCT3_POST_INT : std_logic_vector(2 downto 0) := "110"; -- Set interrupt bits
    constant APP_FUNCT3_HALT     : std_logic_vector(2 downto 0) := "111"; -- Halt core

    ---------------------------------------------------------------------------
    -- APP CSR addresses (6-bit, 64 registers)
    -- Address encoding: rs1[4:0] | funct7[0] → 6-bit CSR address
    -- Existing CSRs 0x00-0x1F have funct7[0]=0 (backward compatible)
    -- New CSRs 0x20-0x3F have funct7[0]=1
    ---------------------------------------------------------------------------
    constant APP_CSR_CI_PENDING   : natural := 16#00#; -- RO: Current CI value
    constant APP_CSR_SACT_PENDING : natural := 16#01#; -- RO: Current SACT value
    constant APP_CSR_LINK_READY   : natural := 16#02#; -- RO: {31'b0, sata_link_ready}
    constant APP_CSR_EVENT_BITMAP : natural := 16#03#; -- RO: Event bits
    constant APP_CSR_SLOT_NUM     : natural := 16#04#; -- RW: Current slot (5-bit)
    constant APP_CSR_CLB_BASE_LO  : natural := 16#05#; -- RO: CLB base low
    constant APP_CSR_CLB_BASE_HI  : natural := 16#06#; -- RO: CLB base high
    constant APP_CSR_FB_BASE_LO   : natural := 16#07#; -- RO: FIS base low
    constant APP_CSR_FB_BASE_HI   : natural := 16#08#; -- RO: FIS base high
    constant APP_CSR_CMD_HDR_DW0  : natural := 16#09#; -- RW: Fetched cmd header DW0
    constant APP_CSR_CMD_HDR_DW1  : natural := 16#0A#; -- RW: Fetched cmd header DW1
    constant APP_CSR_CMD_HDR_CTBA_LO : natural := 16#0B#; -- RW: CTBA low
    constant APP_CSR_CMD_HDR_CTBA_HI : natural := 16#0C#; -- RW: CTBA high
    constant APP_CSR_FIS_CMD      : natural := 16#0D#; -- RW: H2D FIS command byte
    constant APP_CSR_FIS_FEATURES : natural := 16#0E#; -- RW: H2D features_hi & features_lo
    constant APP_CSR_FIS_LBA_LO   : natural := 16#0F#; -- RW: H2D LBA(23:0) & device
    constant APP_CSR_FIS_LBA_HI   : natural := 16#10#; -- RW: H2D LBA(47:24)
    constant APP_CSR_FIS_COUNT    : natural := 16#11#; -- RW: H2D count(15:0), icc, control
    constant APP_CSR_D2H_STATUS   : natural := 16#12#; -- RO: Last D2H status
    constant APP_CSR_D2H_ERROR    : natural := 16#13#; -- RO: Last D2H error
    constant APP_CSR_SDB_STATUS   : natural := 16#14#; -- RO: Last SDB status
    constant APP_CSR_SDB_PROTOCOL : natural := 16#15#; -- RO: Last SDB protocol (tag bitmap)
    constant APP_CSR_TFD_OUT_STS  : natural := 16#16#; -- RW: TFD status output
    constant APP_CSR_TFD_OUT_ERR  : natural := 16#17#; -- RW: TFD error output
    constant APP_CSR_CI_CLEAR     : natural := 16#18#; -- WO: Write 1s to clear CI
    constant APP_CSR_SACT_CLEAR   : natural := 16#19#; -- WO: Write 1s to clear SACT
    constant APP_CSR_DMA_ADDR_LO  : natural := 16#1A#; -- RW: DMA target addr low
    constant APP_CSR_DMA_ADDR_HI  : natural := 16#1B#; -- RW: DMA target addr high
    constant APP_CSR_DMA_BUF0     : natural := 16#1C#; -- RO: DMA read data word 0
    constant APP_CSR_DMA_BUF1     : natural := 16#1D#; -- RO: DMA read data word 1
    constant APP_CSR_DMA_BUF2     : natural := 16#1E#; -- RO: DMA read data word 2
    constant APP_CSR_DMA_BUF3     : natural := 16#1F#; -- RO: DMA read data word 3

    -- Extended CSRs (0x20-0x3F): PM, FBS, Power Management
    constant APP_CSR_PMA_STATUS   : natural := 16#20#; -- RO: {31'b0, pma}
    constant APP_CSR_FBS_STATUS   : natural := 16#21#; -- RO: {24'b0, fbs_dev[3:0], 3'b0, fbs_en}
    constant APP_CSR_PM_CONTROL   : natural := 16#22#; -- WO: pm_request (0=none,1=partial,2=slumber)
    constant APP_CSR_PM_STATUS    : natural := 16#23#; -- RO: {28'b0, pm_nak,pm_ack,pm_active,dev_pm_pending}
    constant APP_CSR_PM_DEV_TYPE  : natural := 16#24#; -- RO: {30'b0, dev_pm_type[1:0]}
    constant APP_CSR_PM_DEV_RESP  : natural := 16#25#; -- WO: bit0=accept, bit1=reject
    constant APP_CSR_ICC_VALUE    : natural := 16#26#; -- RO: PxCMD.ICC[3:0] latched
    constant APP_CSR_SCTL_IPM     : natural := 16#27#; -- RO: PxSCTL.IPM[3:0]
    constant APP_CSR_CMD_ALPE     : natural := 16#28#; -- RO: {29'b0, apste, asp, alpe}
    constant APP_CSR_IPM_OUT      : natural := 16#29#; -- WO: IPM status to PxSSTS.IPM[3:0]
    constant APP_CSR_RX_PMPORT    : natural := 16#2A#; -- RO: Last received FIS pm_port[3:0]
    constant APP_CSR_FBS_ERROR    : natural := 16#2B#; -- WO: {28'b0, dwe[3:0]} set SDE+DWE
    constant APP_CSR_IS_IPMS      : natural := 16#2C#; -- WO: Write 1 to set IPMS interrupt
    constant APP_CSR_DMEM_DMA_BASE: natural := 16#2D#; -- RW: 12-bit DMEM word address for DMA base
    constant APP_CSR_PIO_XFER_CNT : natural := 16#2E#; -- RO: PIO Setup transfer count (16-bit)
    constant APP_CSR_PIO_E_STATUS : natural := 16#2F#; -- RO: PIO Setup ending status (8-bit)
    constant APP_CSR_LAST_EVT_MATCH : natural := 16#30#; -- RO: Matched events from last WAIT_EVT
    constant APP_CSR_PRDT_BYTES_XFRD : natural := 16#31#; -- RO: PRDT bytes transferred (for PRDBC)
    constant APP_CSR_PIO_D_BIT     : natural := 16#32#; -- RO: PIO Setup D bit (direction)
    constant APP_CSR_UFIS_DWORD_CNT: natural := 16#33#; -- RO: Unknown FIS dword count

    ---------------------------------------------------------------------------
    -- Event bitmap bit positions (for APP_CSR_EVENT_BITMAP / WAIT_EVT)
    ---------------------------------------------------------------------------
    constant APP_EVT_D2H_VALID    : natural := 0;
    constant APP_EVT_PIO_VALID    : natural := 1;
    constant APP_EVT_SDB_VALID    : natural := 2;
    constant APP_EVT_DMA_ACT      : natural := 3;
    constant APP_EVT_CI_CHANGE    : natural := 4;
    constant APP_EVT_ICC_CHANGE   : natural := 5;
    constant APP_EVT_DEV_PM_REQ   : natural := 6;
    constant APP_EVT_PM_ACK       : natural := 7;
    constant APP_EVT_PM_NAK       : natural := 8;
    constant APP_EVT_PM_WAKE      : natural := 9;
    constant APP_EVT_IDLE_TIMEOUT  : natural := 10;
    constant APP_EVT_UFIS_VALID    : natural := 11; -- Unknown FIS received

    -- AHCI extension instructions
    function app_csrs(rd : natural; csr_addr : natural) return std_logic_vector;
    function app_csrw(csr_addr : natural; rs : natural) return std_logic_vector;
    function app_send_fis return std_logic_vector;
    function app_wait_evt(mask_reg : natural) return std_logic_vector;
    function app_dma_cmd(len_reg : natural) return std_logic_vector;
    function app_dma_prdt(count_reg : natural; dir_reg : natural) return std_logic_vector;
    function app_post_int(flags_reg : natural) return std_logic_vector;
    function app_halt return std_logic_vector;
    function app_dmem_dma(len_reg : natural) return std_logic_vector;
    function app_send_data_buf(count_reg : natural) return std_logic_vector;

end package app_isa_pkg;

package body app_isa_pkg is

    -- CSRS: rd <- CSR[csr_addr]
    -- 6-bit CSR address: rs1[4:0] = csr_addr[4:0], funct7[0] = csr_addr[5]
    function app_csrs(rd : natural; csr_addr : natural) return std_logic_vector is
        variable funct7_v : std_logic_vector(6 downto 0) := "0000000";
    begin
        if csr_addr >= 32 then
            funct7_v(0) := '1';
        end if;
        return rv_r_type(RV_OP_CUSTOM_0, rd, APP_FUNCT3_CSRS, csr_addr mod 32, 0, funct7_v);
    end function;

    -- CSRW: CSR[csr_addr] <- rs
    -- 6-bit CSR address: rs1[4:0] = csr_addr[4:0], funct7[0] = csr_addr[5]
    function app_csrw(csr_addr : natural; rs : natural) return std_logic_vector is
        variable funct7_v : std_logic_vector(6 downto 0) := "0000000";
    begin
        if csr_addr >= 32 then
            funct7_v(0) := '1';
        end if;
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_CSRW, csr_addr mod 32, rs, funct7_v);
    end function;

    -- SEND_FIS: build H2D FIS from CSRs, send
    function app_send_fis return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_SEND_FIS, 0, 0, "0000000");
    end function;

    -- WAIT_EVT: stall until (event_bitmap & rs1_data) /= 0
    function app_wait_evt(mask_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_WAIT_EVT, mask_reg, 0, "0000000");
    end function;

    -- DMA_CMD: DMA read, addr from CSR pair, len from rs1
    function app_dma_cmd(len_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_DMA_CMD, len_reg, 0, "0000000");
    end function;

    -- DMA_PRDT: PRDT engine, count from rs1, dir from rs2[0]
    function app_dma_prdt(count_reg : natural; dir_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_DMA_PRDT, count_reg, dir_reg, "0000000");
    end function;

    -- POST_INT: is_flags <= rs1_data[31:0]
    function app_post_int(flags_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_POST_INT, flags_reg, 0, "0000000");
    end function;

    -- HALT: set halted, return to S_IDLE
    function app_halt return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_HALT, 0, 0, "0000000");
    end function;

    -- DMEM_DMA: trigger DMEM DMA write, dword count from rs1
    -- Encoding: CUSTOM_0, funct3=DMA_CMD(100), funct7[0]=1
    function app_dmem_dma(len_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_DMA_CMD, len_reg, 0, "0000001");
    end function;

    -- SEND_DATA_BUF: send DMA_BUF[0..N-1] as Data FIS (for ATAPI ACMD)
    -- Encoding: CUSTOM_0, funct3=SEND_FIS(010), funct7[0]=1, rs1=count_reg
    function app_send_data_buf(count_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, APP_FUNCT3_SEND_FIS, count_reg, 0, "0000001");
    end function;

end package body app_isa_pkg;
