-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- app_ucode_pkg.vhd
-- Standard: VHDL-2008
-- APP Microcode: RV32I encoded instruction ROM for AHCI command processing
-- Provides init_app_ucode() for IMEM initialization at elaboration time
-- Pattern: npp_ucode_pkg.vhd

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;
use work.ahci_regs_pkg.all;
use work.app_isa_pkg.all;
use work.rv32i_base_pkg.all;
use work.app_dmem_pkg.all;

package app_ucode_pkg is

    constant APP_UCODE_SIZE : positive := 768;
    type app_ucode_t is array (0 to APP_UCODE_SIZE-1) of std_logic_vector(31 downto 0);

    function init_app_ucode return app_ucode_t;

end package app_ucode_pkg;

package body app_ucode_pkg is

    function init_app_ucode return app_ucode_t is
        constant T0 : natural := RV_REG_T0;
        constant T1 : natural := RV_REG_T1;
        constant T2 : natural := RV_REG_T2;
        constant S0 : natural := RV_REG_S0;
        constant S1 : natural := RV_REG_S1;
        constant A0 : natural := RV_REG_A0;
        constant A1 : natural := RV_REG_A1;
        constant A2 : natural := RV_REG_A2;
        constant A3 : natural := RV_REG_A3;
        constant RA : natural := RV_REG_RA;

        -- Byte offset from word index
        function woff(word_idx : integer) return integer is
        begin
            return word_idx * 4;
        end function;

        -- IS bit positions for POST_INT
        constant IS_DHRS_BIT : integer := PxIS_DHRS;   -- 0
        constant IS_PSS_BIT  : integer := PxIS_PSS;    -- 1
        constant IS_DSS_BIT  : integer := PxIS_DSS;    -- 2
        constant IS_SDBS_BIT : integer := PxIS_SDBS;   -- 3
        constant IS_DPS_BIT  : integer := PxIS_DPS;    -- 5
        constant IS_TFES_BIT : integer := PxIS_TFES;   -- 30

        -- Microcode address labels (word addresses)
        constant L_MAIN_LOOP         : natural := 0;
        constant L_SCAN_LOOP         : natural := 6;
        constant L_EVT_DISPATCH      : natural := 14;
        constant L_PM_IDLE_LOOP      : natural := 24;
        constant L_PROCESS_SLOT      : natural := 32;
        constant L_NON_NCQ_FBS      : natural := 78;
        constant L_SEND_FIS          : natural := 80;
        constant L_D2H_HANDLER       : natural := 90;
        constant L_DO_PRDT_XFER      : natural := 100;
        constant L_HANDLE_PIO        : natural := 108;
        constant L_DMA_ACT_D2H_WAIT  : natural := 115;
        constant L_D2H_COMPLETE      : natural := 118;
        constant L_NCQ_FBS_OVERRIDE  : natural := 126;
        constant L_HANDLE_NCQ        : natural := 128;
        constant L_HANDLE_SDB        : natural := 160;
        constant L_SDB_COMPLETE      : natural := 171;
        constant L_HANDLE_ERROR      : natural := 200;
        constant L_HANDLE_NCQ_ERROR  : natural := 220;
        constant L_HANDLE_ICC        : natural := 260;
        constant L_TRY_PARTIAL       : natural := 280;
        constant L_TRY_SLUMBER       : natural := 286;
        constant L_WAIT_PM_RESULT    : natural := 290;
        constant L_HANDLE_DEV_PM     : natural := 300;
        constant L_DEV_WANTS_PARTIAL : natural := 310;
        constant L_DEV_WANTS_SLUMBER : natural := 320;
        constant L_DEV_PM_REJECT     : natural := 330;
        constant L_HANDLE_SRST       : natural := 333;
        constant L_HANDLE_WAKE       : natural := 340;
        constant L_FBS_OVERRIDE      : natural := 350;
        constant L_FBS_OVERRIDE_RET  : natural := 364;
        constant L_PM_PORT_CHECK     : natural := 370;
        constant L_PM_PORT_CHECK_RET : natural := 378;
        constant L_PM_ENTERED        : natural := 380;
        constant L_PM_WAIT_WAKE      : natural := 390;
        constant L_FBS_ERROR         : natural := 400;
        constant L_PIO_D2H_COMPLETE  : natural := 410;
        constant L_WRITE_RFIS        : natural := 420;
        constant L_WRITE_PSFIS       : natural := 432;
        constant L_WRITE_SDBFIS      : natural := 444;
        constant L_PIO_DATA_PHASE    : natural := 456;
        constant L_WRITE_PRDBC       : natural := 138;
        constant L_SRST_CHECK        : natural := 248;
        constant L_HANDLE_CLEAR_BSY  : natural := 343;
        constant L_ALPE_CHECK        : natural := 478;
        constant L_HANDLE_UFIS       : natural := 489;
        constant L_WRITE_UFIS        : natural := 489;
        constant L_HANDLE_ATAPI      : natural := 512;

        variable rom : app_ucode_t := (others => rv_nop);

    begin
        -----------------------------------------------------------------------
        -- MAIN LOOP (words 0-31): Event-driven dispatch
        -- On entry: CI and SACT snapshots are in CSRs
        -----------------------------------------------------------------------
        -- Word 0: Read CI
        rom(0) := app_csrs(A0, APP_CSR_CI_PENDING);
        -- Word 1: Read SACT
        rom(1) := app_csrs(A1, APP_CSR_SACT_PENDING);
        -- Word 2: Any pending? a2 = a0 | a1
        rom(2) := rv_r_type(RV_OP_OP, A2, RV_FUNCT3_OR, A0, A1, RV_FUNCT7_NORMAL);
        -- Word 3: If nothing pending, wait for events
        rom(3) := rv_beqz(A2, woff(L_PM_IDLE_LOOP - 3));

        -- Priority scan: find lowest set CI bit
        -- Word 4: Initialize slot counter (s0 = 0), bit mask (s1 = 1)
        rom(4) := rv_li(S0, 0);
        rom(5) := rv_li(S1, 1);

        -- Word 6: SCAN_LOOP: check if CI bit s0 is set
        -- T0 = a0 & s1
        rom(6) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_AND, A0, S1, RV_FUNCT7_NORMAL);
        -- Word 7: If bit set, go to PROCESS_SLOT
        rom(7) := rv_bnez(T0, woff(L_PROCESS_SLOT - 7));
        -- Word 8: s0 = s0 + 1
        rom(8) := rv_i_type(RV_OP_OP_IMM, S0, RV_FUNCT3_ADD_SUB, S0, 1);
        -- Word 9: s1 = s1 << 1 (shift mask left)
        rom(9) := rv_r_type(RV_OP_OP, S1, RV_FUNCT3_ADD_SUB, S1, S1, RV_FUNCT7_NORMAL);
        -- Word 10: If s0 < 32, loop
        rom(10) := rv_li(T0, 32);
        rom(11) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_SLTU, S0, T0, RV_FUNCT7_NORMAL);
        rom(12) := rv_bnez(T1, woff(L_SCAN_LOOP - 12));
        -- Word 13: No bit found (shouldn't happen), halt
        rom(13) := app_halt;

        -- PM_IDLE_LOOP (word 24): Wait for CI, SDB, ICC, device PM, or wake events
        -- The core stays running and uses WAIT_EVT to idle efficiently
        rom(24) := rv_li(T0, (2**APP_EVT_CI_CHANGE) + (2**APP_EVT_SDB_VALID) +
                             (2**APP_EVT_ICC_CHANGE) + (2**APP_EVT_DEV_PM_REQ) +
                             (2**APP_EVT_PM_WAKE) + (2**APP_EVT_IDLE_TIMEOUT) +
                             (2**APP_EVT_UFIS_VALID));
        rom(25) := app_wait_evt(T0);
        -- Read matched events captured by WAIT_EVT
        rom(26) := app_csrs(T0, APP_CSR_LAST_EVT_MATCH);
        -- Check CI change first → back to main loop (word 0)
        rom(27) := rv_li(T1, 2**APP_EVT_CI_CHANGE);
        rom(28) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(29) := rv_bnez(T2, woff(L_MAIN_LOOP - 29));
        -- Continue dispatch at word 14 (T0 = event_bitmap preserved)
        rom(30) := rv_j(woff(L_EVT_DISPATCH - 30));

        -- Word 31: reserved

        -- Event dispatch continuation (words 14-23): T0 has event bitmap
        -- Check SDB → SDB handler (word 160)
        rom(14) := rv_li(T1, 2**APP_EVT_SDB_VALID);
        rom(15) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(16) := rv_bnez(T2, woff(L_HANDLE_SDB - 16));
        -- Check ICC change → ICC handler (word 260)
        rom(17) := rv_li(T1, 2**APP_EVT_ICC_CHANGE);
        rom(18) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(19) := rv_bnez(T2, woff(L_HANDLE_ICC - 19));
        -- Check device PM request → dev PM handler (word 300)
        rom(20) := rv_li(T1, 2**APP_EVT_DEV_PM_REQ);
        rom(21) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(22) := rv_bnez(T2, woff(L_HANDLE_DEV_PM - 22));
        -- Default: check idle timeout / wake → ALPE check (word 478)
        rom(23) := rv_j(woff(L_ALPE_CHECK - 23));

        -----------------------------------------------------------------------
        -- PROCESS_SLOT (words 32-63): Fetch header, classify, dispatch
        -- Entry: s0 = slot number, s1 = slot bit mask
        -----------------------------------------------------------------------
        -- Write slot number to CSR
        rom(32) := app_csrw(APP_CSR_SLOT_NUM, S0);

        -- Compute command header address: CLB_BASE + slot * 32
        -- T0 = s0 << 5 (slot * 32)
        rom(33) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SLL, S0, 5);
        -- DMA_ADDR_LO = CLB_BASE_LO + T0
        rom(34) := app_csrs(T1, APP_CSR_CLB_BASE_LO);
        rom(35) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, T1, T0, RV_FUNCT7_NORMAL);
        rom(36) := app_csrw(APP_CSR_DMA_ADDR_LO, T0);
        rom(37) := app_csrs(T1, APP_CSR_CLB_BASE_HI);
        rom(38) := app_csrw(APP_CSR_DMA_ADDR_HI, T1);

        -- DMA fetch command header (8 dwords = 32 bytes)
        rom(39) := rv_li(T0, 8);
        rom(40) := app_dma_cmd(T0);

        -- Parse header: DMA_BUF0 = DW0 (flags+PRDTL), DMA_BUF1 = DW1 (PRDBC)
        -- DMA_BUF2 = CTBA_LO, DMA_BUF3 = CTBA_HI
        rom(41) := app_csrs(T0, APP_CSR_DMA_BUF0);
        rom(42) := app_csrw(APP_CSR_CMD_HDR_DW0, T0);
        rom(43) := app_csrs(T1, APP_CSR_DMA_BUF1);
        rom(44) := app_csrw(APP_CSR_CMD_HDR_DW1, T1);
        rom(45) := app_csrs(T0, APP_CSR_DMA_BUF2);
        rom(46) := app_csrw(APP_CSR_CMD_HDR_CTBA_LO, T0);
        rom(47) := app_csrs(T1, APP_CSR_DMA_BUF3);
        rom(48) := app_csrw(APP_CSR_CMD_HDR_CTBA_HI, T1);

        -- Fetch command FIS from command table (CTBA + 0, 5 dwords)
        rom(49) := app_csrs(T0, APP_CSR_CMD_HDR_CTBA_LO);
        rom(50) := app_csrw(APP_CSR_DMA_ADDR_LO, T0);
        rom(51) := app_csrs(T0, APP_CSR_CMD_HDR_CTBA_HI);
        rom(52) := app_csrw(APP_CSR_DMA_ADDR_HI, T0);
        rom(53) := rv_li(T0, 5);
        rom(54) := app_dma_cmd(T0);

        -- Parse H2D FIS from DMA_BUF[0..3]
        -- DMA_BUF0 = DW0: [7:0]=type, [15]=C, [23:16]=cmd, [31:24]=features_lo
        -- DMA_BUF1 = DW1: [23:0]=lba_lo, [31:24]=device
        -- DMA_BUF2 = DW2: [23:0]=lba_hi, [31:24]=features_hi
        -- DMA_BUF3 = DW3: [15:0]=count, [23:16]=icc, [31:24]=control
        rom(55) := app_csrs(T0, APP_CSR_DMA_BUF0);
        rom(56) := app_csrw(APP_CSR_FIS_CMD, T0);
        rom(57) := app_csrs(T0, APP_CSR_DMA_BUF1);
        rom(58) := app_csrw(APP_CSR_FIS_LBA_LO, T0);
        rom(59) := app_csrs(T0, APP_CSR_DMA_BUF2);
        rom(60) := app_csrw(APP_CSR_FIS_LBA_HI, T0);
        -- FIS_FEATURES = {features_hi, features_lo} from DW0[31:24] and DW2[31:24]
        rom(61) := app_csrs(T0, APP_CSR_DMA_BUF0);
        rom(62) := app_csrw(APP_CSR_FIS_FEATURES, T0);
        rom(63) := app_csrs(T0, APP_CSR_DMA_BUF3);

        -- Word 64 continues
        rom(64) := app_csrw(APP_CSR_FIS_COUNT, T0);

        -- Check SRST/C-bit before classify
        rom(65) := rv_j(woff(L_SRST_CHECK - 65));

        -- Classify command: check if NCQ (FPDMA) or non-NCQ
        -- Read FIS_CMD CSR, extract command byte [23:16]
        rom(66) := app_csrs(T0, APP_CSR_FIS_CMD);
        -- Shift right 16 to get command byte, then mask
        rom(67) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SRL_SRA, T0, 16);
        rom(68) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_AND, T0, 255);

        -- Check for READ FPDMA QUEUED (0x60)
        rom(69) := rv_li(T1, 16#60#);
        rom(70) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_ALT);
        rom(71) := rv_beqz(T2, woff(L_NCQ_FBS_OVERRIDE - 71));

        -- Check for WRITE FPDMA QUEUED (0x61)
        rom(72) := rv_li(T1, 16#61#);
        rom(73) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_ALT);
        rom(74) := rv_beqz(T2, woff(L_NCQ_FBS_OVERRIDE - 74));

        -- Not NCQ -> HANDLE_NON_NCQ (with FBS override first)
        rom(75) := rv_j(woff(L_NON_NCQ_FBS - 75));

        -- Words 75-77: reserved

        -- HANDLE_NON_NCQ entry: call FBS override before sending FIS
        rom(78) := rv_jal(RA, woff(L_FBS_OVERRIDE - 78));
        -- Word 79: reserved (FBS_OVERRIDE returns here, falls through to SEND_FIS)

        -----------------------------------------------------------------------
        -- HANDLE_NON_NCQ (words 80-127): Standard command execution
        -----------------------------------------------------------------------
        -- Send H2D FIS (FBS override already applied)
        rom(80) := app_send_fis;

        -- Wait for D2H, PIO Setup, or DMA Activate
        rom(81) := rv_li(T0, (2**APP_EVT_D2H_VALID) + (2**APP_EVT_PIO_VALID) + (2**APP_EVT_DMA_ACT));
        rom(82) := app_wait_evt(T0);

        -- Check which event fired
        rom(83) := app_csrs(T0, APP_CSR_LAST_EVT_MATCH);

        -- Check DMA Activate first
        rom(84) := rv_li(T1, 2**APP_EVT_DMA_ACT);
        rom(85) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(86) := rv_bnez(T2, woff(L_DO_PRDT_XFER - 86));

        -- Check PIO Setup
        rom(87) := rv_li(T1, 2**APP_EVT_PIO_VALID);
        rom(88) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(89) := rv_bnez(T2, woff(L_HANDLE_PIO - 89));

        -- Must be D2H -> update TFD, check error, complete
        rom(90) := app_csrs(T0, APP_CSR_D2H_STATUS);
        rom(91) := app_csrw(APP_CSR_TFD_OUT_STS, T0);
        rom(92) := app_csrs(T1, APP_CSR_D2H_ERROR);
        rom(93) := app_csrw(APP_CSR_TFD_OUT_ERR, T1);
        -- Check ERR bit (bit 0 of status)
        rom(94) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 1);
        rom(95) := rv_bnez(T1, woff(L_HANDLE_ERROR - 95));
        -- Success: write RFIS to host, clear CI, post DHRS → trampoline at 118
        rom(96) := rv_j(woff(L_D2H_COMPLETE - 96));

        -- DO_PRDT_XFER (word 100): Start PRDT data transfer
        -- Extract PRDTL from CMD_HDR_DW0[31:16]
        rom(100) := app_csrs(T0, APP_CSR_CMD_HDR_DW0);
        rom(101) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SRL_SRA, T0, 16);  -- PRDTL
        -- Extract write bit from CMD_HDR_DW0[6]
        rom(102) := app_csrs(T1, APP_CSR_CMD_HDR_DW0);
        rom(103) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T1, 6);
        rom(104) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T1, 1);
        -- Start PRDT engine
        rom(105) := app_dma_prdt(T0, T1);
        -- Jump to DMA_ACT D2H wait (can't fall through: 108 is now HANDLE_PIO)
        rom(106) := rv_j(woff(L_DMA_ACT_D2H_WAIT - 106));

        -- HANDLE_PIO (words 108-117): PIO Setup received → multi-sector handler
        -- Read PIO e_status and error from PIO-specific CSRs, update TFD
        rom(108) := app_csrs(T0, APP_CSR_PIO_E_STATUS);
        rom(109) := app_csrw(APP_CSR_TFD_OUT_STS, T0);
        rom(110) := app_csrs(T1, APP_CSR_D2H_ERROR);
        rom(111) := app_csrw(APP_CSR_TFD_OUT_ERR, T1);
        -- Check ERR bit (bit 0 of e_status)
        rom(112) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 1);
        rom(113) := rv_bnez(T1, woff(L_HANDLE_ERROR - 113));
        -- Write PSFIS to host, post PSS, then do PIO PRDT + loop
        rom(114) := rv_j(woff(L_PIO_DATA_PHASE - 114));

        -- DMA_ACT_D2H_WAIT (words 115-117): wait for D2H after DMA Activate PRDT
        rom(115) := rv_li(T0, 2**APP_EVT_D2H_VALID);
        rom(116) := app_wait_evt(T0);
        rom(117) := rv_j(woff(L_D2H_HANDLER - 117));

        -- D2H_COMPLETE trampoline (words 118-123): PRDBC, write RFIS, clear CI, post DHRS
        rom(118) := rv_jal(RA, woff(L_WRITE_PRDBC - 118));
        rom(119) := rv_jal(RA, woff(L_WRITE_RFIS - 119));
        rom(120) := app_csrw(APP_CSR_CI_CLEAR, S1);
        rom(121) := rv_li(T0, 2**IS_DHRS_BIT);
        rom(122) := app_post_int(T0);
        rom(123) := rv_j(woff(L_MAIN_LOOP - 123));

        -- Words 124-125: reserved

        -- NCQ FBS override entry: call FBS_OVERRIDE before SEND_FIS
        rom(126) := rv_jal(RA, woff(L_FBS_OVERRIDE - 126));
        -- Word 127: FBS_OVERRIDE returns here, falls through to SEND_FIS

        -----------------------------------------------------------------------
        -- HANDLE_NCQ (words 128-175): NCQ (FPDMA) command handler
        -- Entry: FIS CSRs loaded, s0=slot, s1=slot mask
        -----------------------------------------------------------------------
        -- Send H2D FIS (FPDMA command with tag in count[7:3], FBS override applied)
        rom(128) := app_send_fis;

        -- For NCQ, after sending H2D, wait for DMA Activate
        rom(129) := rv_li(T0, 2**APP_EVT_DMA_ACT);
        rom(130) := app_wait_evt(T0);

        -- Start PRDT transfer for this tag
        rom(131) := app_csrs(T0, APP_CSR_CMD_HDR_DW0);
        rom(132) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SRL_SRA, T0, 16);  -- PRDTL
        rom(133) := app_csrs(T1, APP_CSR_CMD_HDR_DW0);
        rom(134) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T1, 6);
        rom(135) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T1, 1);
        rom(136) := app_dma_prdt(T0, T1);

        -- NCQ: don't wait for D2H. Completion via SDB FIS.
        -- Return to main loop to process more commands
        rom(137) := rv_j(woff(L_MAIN_LOOP - 137));

        -----------------------------------------------------------------------
        -- WRITE_PRDBC (words 138-155): Write PRDBC to command header DW1
        -- Subroutine: call via JAL RA. Uses T0, T1, T2 as scratch.
        -- Writes prdt_bytes_xfrd to CLB_BASE + slot*32 + 4
        -----------------------------------------------------------------------
        -- Read PRDT_BYTES_XFRD → store to DMEM scratch area
        rom(138) := app_csrs(T0, APP_CSR_PRDT_BYTES_XFRD);
        rom(139) := rv_li(T1, DMEM_SCRATCH_BASE * 4);  -- byte address for SW
        rom(140) := rv_s_type(RV_OP_STORE, RV_FUNCT3_LW_SW, T1, T0, 0);  -- SW T0, 0(T1)
        -- Set DMEM_DMA_BASE to scratch word address
        rom(141) := rv_li(T2, DMEM_SCRATCH_BASE);
        rom(142) := app_csrw(APP_CSR_DMEM_DMA_BASE, T2);
        -- Compute DMA target: CLB_BASE + slot*32 + 4
        rom(143) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SLL, S0, 5);  -- T0 = slot * 32
        rom(144) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_ADD_SUB, T0, 4);  -- T0 = slot*32 + 4
        rom(145) := app_csrs(T1, APP_CSR_CLB_BASE_LO);
        rom(146) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, T1, T0, RV_FUNCT7_NORMAL);
        rom(147) := app_csrw(APP_CSR_DMA_ADDR_LO, T0);
        rom(148) := app_csrs(T0, APP_CSR_CLB_BASE_HI);
        rom(149) := app_csrw(APP_CSR_DMA_ADDR_HI, T0);
        -- Trigger DMEM DMA: 1 dword
        rom(150) := rv_li(T0, 1);
        rom(151) := app_dmem_dma(T0);
        -- Return
        rom(152) := rv_i_type(RV_OP_JALR, 0, "000", RA, 0);
        -- Words 153-159: reserved

        -----------------------------------------------------------------------
        -- HANDLE_SDB (words 160-179): SDB FIS completion handler
        -- Called when SDB event fires in main loop
        -----------------------------------------------------------------------
        -- Validate received FIS pm_port
        rom(160) := rv_jal(RA, woff(L_PM_PORT_CHECK - 160));
        rom(161) := app_csrs(T0, APP_CSR_SDB_PROTOCOL);  -- Completed tag bitmap
        rom(162) := app_csrw(APP_CSR_SACT_CLEAR, T0);    -- Clear SACT bits
        rom(163) := app_csrw(APP_CSR_CI_CLEAR, T0);      -- Clear CI bits
        rom(164) := app_csrs(T1, APP_CSR_SDB_STATUS);
        rom(165) := app_csrw(APP_CSR_TFD_OUT_STS, T1);
        -- Check for NCQ error (ERR bit in SDB status)
        rom(166) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_AND, T1, 1);
        rom(167) := rv_bnez(T2, woff(L_HANDLE_NCQ_ERROR - 167));
        -- Success: write SDBFIS to host, post SDBS → trampoline at 171
        rom(168) := rv_j(woff(L_SDB_COMPLETE - 168));

        -- SDB_COMPLETE trampoline (words 171-175): PRDBC, write SDBFIS, post SDBS
        rom(171) := rv_jal(RA, woff(L_WRITE_PRDBC - 171));
        rom(172) := rv_jal(RA, woff(L_WRITE_SDBFIS - 172));
        rom(173) := rv_li(T0, 2**IS_SDBS_BIT);
        rom(174) := app_post_int(T0);
        rom(175) := rv_j(woff(L_MAIN_LOOP - 175));

        -- Words 176-199: reserved

        -----------------------------------------------------------------------
        -- HANDLE_ERROR (words 200-219): Non-NCQ error path
        -- Check FBS first: if FBS enabled, use FBS error path (don't halt)
        -----------------------------------------------------------------------
        rom(200) := app_csrs(T0, APP_CSR_FBS_STATUS);
        rom(201) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 1);  -- fbs_en
        rom(202) := rv_bnez(T1, woff(L_FBS_ERROR - 202));
        -- Normal error: clear CI, post TFES, halt
        rom(203) := app_csrw(APP_CSR_CI_CLEAR, S1);
        rom(204) := rv_lui(T0, 2**(IS_TFES_BIT - 12));
        rom(205) := app_post_int(T0);
        rom(206) := app_halt;  -- Port engine stops; SW does recovery

        -----------------------------------------------------------------------
        -- HANDLE_NCQ_ERROR (words 220-259): NCQ error recovery
        -- If FBS: use FBS error path (per-device error, no halt)
        -- Otherwise: issue READ LOG EXT (page 10h) to identify failed tag
        -----------------------------------------------------------------------
        -- Check FBS first
        rom(220) := app_csrs(T0, APP_CSR_FBS_STATUS);
        rom(221) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 1);  -- fbs_en
        rom(222) := rv_bnez(T1, woff(L_FBS_ERROR - 222));
        -- Build READ LOG EXT FIS (shifted +3 from original)
        -- Command = 0x2F, Features = 0
        rom(223) := rv_li(T0, 16#2F#);
        -- Pack as DW0: features_lo[31:24] | cmd[23:16] | C_bit[15] | type[7:0]
        -- type=0x27, C=1, cmd=0x2F -> DW0 = 0x002F8027
        rom(224) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SLL, T0, 16);  -- cmd << 16
        rom(225) := rv_li(T1, 16#27#);    -- FIS type
        rom(226) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        -- Set C bit (bit 15) = 0x8000
        rom(227) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_ADD_SUB, 0, 1);  -- T1 = 1
        rom(228) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, T1, 15); -- T1 = 0x8000
        rom(229) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        rom(230) := app_csrw(APP_CSR_FIS_CMD, T0);

        -- LBA_LO = 0x10 (log page 10h in LBA[7:0])
        rom(231) := rv_li(T0, 16#10#);
        rom(232) := app_csrw(APP_CSR_FIS_LBA_LO, T0);
        -- LBA_HI = 0
        rom(233) := rv_li(T0, 0);
        rom(234) := app_csrw(APP_CSR_FIS_LBA_HI, T0);
        -- Features = 0
        rom(235) := app_csrw(APP_CSR_FIS_FEATURES, T0);
        -- Count = 1 sector
        rom(236) := rv_li(T0, 1);
        rom(237) := app_csrw(APP_CSR_FIS_COUNT, T0);

        -- Send the READ LOG EXT FIS
        rom(238) := app_send_fis;

        -- Wait for D2H response
        rom(239) := rv_li(T0, 2**APP_EVT_D2H_VALID);
        rom(240) := app_wait_evt(T0);

        -- Update TFD from D2H
        rom(241) := app_csrs(T0, APP_CSR_D2H_STATUS);
        rom(242) := app_csrw(APP_CSR_TFD_OUT_STS, T0);
        rom(243) := app_csrs(T1, APP_CSR_D2H_ERROR);
        rom(244) := app_csrw(APP_CSR_TFD_OUT_ERR, T1);

        -- Post TFES interrupt and halt for error recovery
        rom(245) := rv_lui(T0, 2**(IS_TFES_BIT - 12));
        rom(246) := app_post_int(T0);
        rom(247) := app_halt;

        -----------------------------------------------------------------------
        -- SRST_CHECK (words 248-254): Check R-bit (SRST) and C-bit in CMD_HDR_DW0
        -- Entry: command header and FIS parsed, s0=slot, s1=slot mask
        -- DW0[8] = R-bit (software reset), DW0[10] = C-bit (clear BSY on R_OK)
        -----------------------------------------------------------------------
        rom(248) := app_csrs(T0, APP_CSR_CMD_HDR_DW0);
        -- Check R-bit (bit 8): T1 = (T0 >> 8) & 1
        rom(249) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T0, 8);
        rom(250) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T1, 1);
        rom(251) := rv_bnez(T1, woff(L_HANDLE_SRST - 251));
        -- Check C-bit (bit 10): T1 = (T0 >> 10) & 1
        rom(252) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T0, 10);
        rom(253) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T1, 1);
        rom(254) := rv_bnez(T1, woff(L_HANDLE_CLEAR_BSY - 254));
        -- Check A-bit (bit 5): ATAPI command
        rom(255) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T0, 5);
        rom(256) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T1, 1);
        rom(257) := rv_bnez(T1, woff(L_HANDLE_ATAPI - 257));
        -- No special bits → normal classify at word 66
        rom(258) := rv_j(woff(66 - 258));

        -----------------------------------------------------------------------
        -- HANDLE_ICC (words 260-299): ICC-triggered PM transitions
        -- Entry: ICC value changed
        -----------------------------------------------------------------------
        -- Read ICC value
        rom(260) := app_csrs(T0, APP_CSR_ICC_VALUE);
        -- Clear the ICC latch (so we detect next change)
        rom(261) := app_csrw(APP_CSR_ICC_VALUE, T0);
        -- Read SCTL.IPM restrictions
        rom(262) := app_csrs(T1, APP_CSR_SCTL_IPM);

        -- ICC=1 → Active (wake)
        rom(263) := rv_li(T2, 1);
        rom(264) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_ADD_SUB, T0, T2, RV_FUNCT7_ALT);  -- a0 = t0 - 1
        rom(265) := rv_beqz(A0, woff(L_HANDLE_WAKE - 265));

        -- ICC=2 → Partial
        rom(266) := rv_li(T2, 2);
        rom(267) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_ADD_SUB, T0, T2, RV_FUNCT7_ALT);  -- a0 = t0 - 2
        rom(268) := rv_beqz(A0, woff(L_TRY_PARTIAL - 268));

        -- ICC=6 → Slumber
        rom(269) := rv_li(T2, 6);
        rom(270) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_ADD_SUB, T0, T2, RV_FUNCT7_ALT);  -- a0 = t0 - 6
        rom(271) := rv_beqz(A0, woff(L_TRY_SLUMBER - 271));

        -- Unknown ICC value → back to idle
        rom(272) := rv_j(woff(L_PM_IDLE_LOOP - 272));

        -- Words 273-279: reserved

        -- TRY_PARTIAL (word 280): SCTL.IPM bit 0 = disable partial
        rom(280) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_AND, T1, 1);  -- sctl_ipm & 1
        rom(281) := rv_bnez(T2, woff(L_PM_IDLE_LOOP - 281));
        -- Request Partial: write PM_CONTROL = 1
        rom(282) := rv_li(T0, 1);
        rom(283) := app_csrw(APP_CSR_PM_CONTROL, T0);
        -- Jump to WAIT_PM_RESULT
        rom(284) := rv_j(woff(L_WAIT_PM_RESULT - 284));

        -- Word 285: reserved

        -- TRY_SLUMBER (word 286): SCTL.IPM bit 1 = disable slumber
        rom(286) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_AND, T1, 2);  -- sctl_ipm & 2
        rom(287) := rv_bnez(T2, woff(L_PM_IDLE_LOOP - 287));
        -- Request Slumber: write PM_CONTROL = 2
        rom(288) := rv_li(T0, 2);
        rom(289) := app_csrw(APP_CSR_PM_CONTROL, T0);
        -- Fall through to WAIT_PM_RESULT

        -- WAIT_PM_RESULT (word 290): Wait for ACK or NAK from link layer
        rom(290) := rv_li(T0, (2**APP_EVT_PM_ACK) + (2**APP_EVT_PM_NAK));
        rom(291) := app_wait_evt(T0);
        rom(292) := app_csrs(T0, APP_CSR_LAST_EVT_MATCH);
        -- Check ACK
        rom(293) := rv_li(T1, 2**APP_EVT_PM_ACK);
        rom(294) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(295) := rv_bnez(T2, woff(L_PM_ENTERED - 295));
        -- NAK'd: set IPM_ACTIVE, back to idle
        rom(296) := rv_li(T0, 1);  -- IPM_ACTIVE = 0x1
        rom(297) := app_csrw(APP_CSR_IPM_OUT, T0);
        rom(298) := rv_j(woff(L_PM_IDLE_LOOP - 298));

        -- Word 299: reserved

        -----------------------------------------------------------------------
        -- HANDLE_DEV_PM (words 300-339): Device-initiated PM request
        -----------------------------------------------------------------------
        -- Read device PM request type
        rom(300) := app_csrs(T0, APP_CSR_PM_DEV_TYPE);
        -- Read SCTL.IPM restrictions
        rom(301) := app_csrs(T1, APP_CSR_SCTL_IPM);

        -- Device wants Partial (type=1)?
        rom(302) := rv_li(T2, 1);
        rom(303) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_ADD_SUB, T0, T2, RV_FUNCT7_ALT);
        rom(304) := rv_beqz(A0, woff(L_DEV_WANTS_PARTIAL - 304));

        -- Device wants Slumber (type=2)?
        rom(305) := rv_li(T2, 2);
        rom(306) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_ADD_SUB, T0, T2, RV_FUNCT7_ALT);
        rom(307) := rv_beqz(A0, woff(L_DEV_WANTS_SLUMBER - 307));

        -- Unknown type → reject
        rom(308) := rv_j(woff(L_DEV_PM_REJECT - 308));

        -- Word 309: reserved

        -- DEV_WANTS_PARTIAL (word 310)
        rom(310) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_AND, T1, 1);  -- sctl_ipm & 1
        rom(311) := rv_bnez(T2, woff(L_DEV_PM_REJECT - 311));
        -- Accept: write PM_DEV_RESP = 1 (bit 0 = accept)
        rom(312) := rv_li(T0, 1);
        rom(313) := app_csrw(APP_CSR_PM_DEV_RESP, T0);
        -- Set IPM to Partial (0x2)
        rom(314) := rv_li(T0, 2);
        rom(315) := app_csrw(APP_CSR_IPM_OUT, T0);
        -- Enter PM wait-for-wake
        rom(316) := rv_j(woff(L_PM_WAIT_WAKE - 316));

        -- Words 317-319: reserved

        -- DEV_WANTS_SLUMBER (word 320)
        rom(320) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_AND, T1, 2);  -- sctl_ipm & 2
        rom(321) := rv_bnez(T2, woff(L_DEV_PM_REJECT - 321));
        -- Accept: write PM_DEV_RESP = 1
        rom(322) := rv_li(T0, 1);
        rom(323) := app_csrw(APP_CSR_PM_DEV_RESP, T0);
        -- Set IPM to Slumber (0x6)
        rom(324) := rv_li(T0, 6);
        rom(325) := app_csrw(APP_CSR_IPM_OUT, T0);
        -- Enter PM wait-for-wake
        rom(326) := rv_j(woff(L_PM_WAIT_WAKE - 326));

        -- Words 327-329: reserved

        -- DEV_PM_REJECT (word 330)
        rom(330) := rv_li(T0, 2);  -- bit 1 = reject
        rom(331) := app_csrw(APP_CSR_PM_DEV_RESP, T0);
        rom(332) := rv_j(woff(L_PM_IDLE_LOOP - 332));

        -----------------------------------------------------------------------
        -- HANDLE_SRST (words 333-339): First SRST FIS (R=1): set SRST in
        -- control byte, send H2D FIS, clear CI, post DHRS, return to main
        -- Entry: s0=slot, s1=slot mask, FIS CSRs loaded from command table
        -----------------------------------------------------------------------
        -- Set SRST bit (control byte bit 2 = DW3 bit 26) in FIS_COUNT CSR
        -- FIS_COUNT = DW3 = {control[7:0], icc[7:0], count[15:0]}
        rom(333) := app_csrs(T0, APP_CSR_FIS_COUNT);
        rom(334) := rv_lui(T1, 16#04000#);  -- T1 = 0x04000000 = bit 26
        rom(335) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        rom(336) := app_csrw(APP_CSR_FIS_COUNT, T0);
        -- Send the H2D FIS with SRST asserted
        rom(337) := app_send_fis;
        -- Clear CI for this slot, post DHRS, return to main loop
        rom(338) := app_csrw(APP_CSR_CI_CLEAR, S1);
        rom(339) := rv_j(woff(L_MAIN_LOOP - 339));

        -----------------------------------------------------------------------
        -- HANDLE_WAKE (word 340): Wake from PM to active state
        -----------------------------------------------------------------------
        rom(340) := rv_li(T0, 1);  -- IPM_ACTIVE = 0x1
        rom(341) := app_csrw(APP_CSR_IPM_OUT, T0);
        rom(342) := rv_j(woff(L_PM_IDLE_LOOP - 342));

        -----------------------------------------------------------------------
        -- HANDLE_CLEAR_BSY (words 343-349): Second SRST FIS (C=1): send FIS,
        -- wait D2H (device signature), force-clear BSY/DRQ, then complete
        -- Entry: s0=slot, s1=slot mask, FIS CSRs loaded
        -----------------------------------------------------------------------
        rom(343) := app_send_fis;
        rom(344) := rv_li(T0, 2**APP_EVT_D2H_VALID);
        rom(345) := app_wait_evt(T0);
        -- Force-clear BSY/DRQ: write 0x50 (DRDY, no error) to TFD
        rom(346) := rv_li(T0, 16#50#);
        rom(347) := app_csrw(APP_CSR_TFD_OUT_STS, T0);
        -- Complete: clear CI, post DHRS, return to main loop
        rom(348) := rv_j(woff(L_D2H_COMPLETE - 348));

        -----------------------------------------------------------------------
        -- FBS_OVERRIDE (words 350-367): Override pm_port in FIS with FBS.DEV
        -- Call via JAL RA. Uses T0, T1, T2 as scratch.
        -----------------------------------------------------------------------
        -- Read FBS status
        rom(350) := app_csrs(T0, APP_CSR_FBS_STATUS);
        -- Check fbs_en (bit 0)
        rom(351) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 1);
        rom(352) := rv_beqz(T1, woff(L_FBS_OVERRIDE_RET - 352));
        -- Extract DEV field (bits [11:8] of FBS_STATUS)
        rom(353) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T0, PxFBS_DEV_LO);
        rom(354) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T1, 15);
        -- Build pm_port value: DEV << 8
        rom(355) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, T1, 8);
        -- Read FIS_CMD, clear pm_port [11:8]
        rom(356) := app_csrs(T2, APP_CSR_FIS_CMD);
        -- Build mask 0xF00: li T0, 15; slli T0, T0, 8
        rom(357) := rv_li(T0, 15);
        rom(358) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SLL, T0, 8);  -- T0 = 0xF00
        -- Invert mask: xori T0, T0, -1 → T0 = 0xFFFFF0FF
        rom(359) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_XOR, T0, -1);
        -- Clear pm_port bits: T2 = T2 & T0
        rom(360) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T2, T0, RV_FUNCT7_NORMAL);
        -- Insert DEV: T2 = T2 | T1
        rom(361) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_OR, T2, T1, RV_FUNCT7_NORMAL);
        -- Write back FIS_CMD and return
        rom(362) := app_csrw(APP_CSR_FIS_CMD, T2);
        -- Fall through to return
        -- Return via JALR x0, RA, 0
        rom(364) := rv_i_type(RV_OP_JALR, 0, "000", RA, 0);

        -- Words 365-369: reserved

        -----------------------------------------------------------------------
        -- PM_PORT_CHECK (words 370-379): Validate received FIS pm_port vs PMA
        -- Call via JAL RA. If PMA=0 and pm_port!=0, sets IPMS interrupt.
        -- Uses T0, T1, T2 as scratch.
        -----------------------------------------------------------------------
        rom(370) := app_csrs(T0, APP_CSR_PMA_STATUS);  -- T0 = {31'b0, pma}
        rom(371) := rv_bnez(T0, woff(L_PM_PORT_CHECK_RET - 371));
        rom(372) := app_csrs(T1, APP_CSR_RX_PMPORT);   -- T1 = last received pm_port
        rom(373) := rv_beqz(T1, woff(L_PM_PORT_CHECK_RET - 373));
        -- pm_port != 0 and PMA=0 → set IPMS
        rom(374) := rv_li(T2, 1);
        rom(375) := app_csrw(APP_CSR_IS_IPMS, T2);
        -- Return (fall through)
        rom(378) := rv_i_type(RV_OP_JALR, 0, "000", RA, 0);

        -----------------------------------------------------------------------
        -- PM_ENTERED (word 380): Successfully entered PM state
        -- Determine which PM state from PM_CONTROL CSR, set IPM accordingly
        -----------------------------------------------------------------------
        rom(380) := app_csrs(T0, APP_CSR_PM_CONTROL);
        rom(381) := rv_li(T1, 1);
        rom(382) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_ALT);  -- t2 = t0 - 1
        rom(383) := rv_beqz(T2, woff(387 - 383));  -- PM_CONTROL=1 → Partial (inline)
        -- Slumber: IPM = 6
        rom(384) := rv_li(T0, 6);
        rom(385) := app_csrw(APP_CSR_IPM_OUT, T0);
        rom(386) := rv_j(woff(L_PM_WAIT_WAKE - 386));
        -- Partial: IPM = 2
        rom(387) := rv_li(T0, 2);
        rom(388) := app_csrw(APP_CSR_IPM_OUT, T0);
        -- Fall through to PM_WAIT_WAKE

        -----------------------------------------------------------------------
        -- PM_WAIT_WAKE (word 390): Wait for wake event while in PM state
        -----------------------------------------------------------------------
        rom(390) := rv_li(T0, (2**APP_EVT_CI_CHANGE) + (2**APP_EVT_PM_WAKE));
        rom(391) := app_wait_evt(T0);
        -- Woke up: set IPM_ACTIVE
        rom(392) := rv_li(T0, 1);  -- IPM_ACTIVE
        rom(393) := app_csrw(APP_CSR_IPM_OUT, T0);
        rom(394) := rv_j(woff(L_MAIN_LOOP - 394));

        -- Words 395-399: reserved

        -----------------------------------------------------------------------
        -- FBS_ERROR (words 400-419): FBS-aware error handler
        -- Entry: s1 = slot bit mask, error detected
        -- If FBS enabled: set SDE+DWE for current device, clear CI for slot, continue
        -- If FBS disabled: fall through to normal error (HANDLE_ERROR at 200)
        -----------------------------------------------------------------------
        rom(400) := app_csrs(T0, APP_CSR_FBS_STATUS);
        rom(401) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 1);  -- fbs_en
        rom(402) := rv_beqz(T1, woff(L_HANDLE_ERROR - 402));
        -- FBS enabled: extract DEV and write FBS_ERROR
        rom(403) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T0, PxFBS_DEV_LO);
        rom(404) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T1, 15);
        rom(405) := app_csrw(APP_CSR_FBS_ERROR, T1);  -- Set SDE + DWE for this device
        -- Clear CI for failed slot only
        rom(406) := app_csrw(APP_CSR_CI_CLEAR, S1);
        -- Post TFES interrupt
        rom(407) := rv_lui(T0, 2**(IS_TFES_BIT - 12));
        rom(408) := app_post_int(T0);
        -- Continue processing (don't halt)
        rom(409) := rv_j(woff(L_MAIN_LOOP - 409));

        -----------------------------------------------------------------------
        -- PIO_D2H_COMPLETE trampoline (words 410-415)
        -- Same as D2H_COMPLETE but reachable from PIO/PRDT completion path
        -----------------------------------------------------------------------
        rom(410) := rv_jal(RA, woff(L_WRITE_PRDBC - 410));
        rom(411) := rv_jal(RA, woff(L_WRITE_RFIS - 411));
        rom(412) := app_csrw(APP_CSR_CI_CLEAR, S1);
        rom(413) := rv_li(T0, 2**IS_DHRS_BIT);
        rom(414) := app_post_int(T0);
        rom(415) := rv_j(woff(L_MAIN_LOOP - 415));

        -- Words 416-419: reserved

        -----------------------------------------------------------------------
        -- WRITE_RFIS (words 420-430): DMA D2H Register FIS to host FB+0x40
        -- Subroutine: call via JAL RA. Uses T0, T1, T2 as scratch.
        -----------------------------------------------------------------------
        rom(420) := rv_li(T2, DMEM_RFIS_BASE);
        rom(421) := app_csrw(APP_CSR_DMEM_DMA_BASE, T2);
        rom(422) := app_csrs(T0, APP_CSR_FB_BASE_LO);
        rom(423) := rv_li(T1, 16#40#);              -- RFIS byte offset in FB
        rom(424) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_NORMAL);
        rom(425) := app_csrw(APP_CSR_DMA_ADDR_LO, T0);
        rom(426) := app_csrs(T0, APP_CSR_FB_BASE_HI);
        rom(427) := app_csrw(APP_CSR_DMA_ADDR_HI, T0);
        rom(428) := rv_li(T0, 5);                   -- 5 dwords = 20 bytes
        rom(429) := app_dmem_dma(T0);               -- trigger DMEM DMA, auto-waits
        rom(430) := rv_i_type(RV_OP_JALR, 0, "000", RA, 0);  -- return

        -----------------------------------------------------------------------
        -- WRITE_PSFIS (words 432-442): DMA PIO Setup FIS to host FB+0x20
        -- Subroutine: call via JAL RA. Uses T0, T1, T2 as scratch.
        -----------------------------------------------------------------------
        rom(432) := rv_li(T2, DMEM_PSFIS_BASE);
        rom(433) := app_csrw(APP_CSR_DMEM_DMA_BASE, T2);
        rom(434) := app_csrs(T0, APP_CSR_FB_BASE_LO);
        rom(435) := rv_li(T1, 16#20#);              -- PSFIS byte offset in FB
        rom(436) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_NORMAL);
        rom(437) := app_csrw(APP_CSR_DMA_ADDR_LO, T0);
        rom(438) := app_csrs(T0, APP_CSR_FB_BASE_HI);
        rom(439) := app_csrw(APP_CSR_DMA_ADDR_HI, T0);
        rom(440) := rv_li(T0, 5);                   -- 5 dwords = 20 bytes
        rom(441) := app_dmem_dma(T0);               -- trigger DMEM DMA, auto-waits
        rom(442) := rv_i_type(RV_OP_JALR, 0, "000", RA, 0);  -- return

        -----------------------------------------------------------------------
        -- WRITE_SDBFIS (words 444-454): DMA SDB FIS to host FB+0x58
        -- Subroutine: call via JAL RA. Uses T0, T1, T2 as scratch.
        -----------------------------------------------------------------------
        rom(444) := rv_li(T2, DMEM_SDBFIS_BASE);
        rom(445) := app_csrw(APP_CSR_DMEM_DMA_BASE, T2);
        rom(446) := app_csrs(T0, APP_CSR_FB_BASE_LO);
        rom(447) := rv_li(T1, 16#58#);              -- SDBFIS byte offset in FB
        rom(448) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_NORMAL);
        rom(449) := app_csrw(APP_CSR_DMA_ADDR_LO, T0);
        rom(450) := app_csrs(T0, APP_CSR_FB_BASE_HI);
        rom(451) := app_csrw(APP_CSR_DMA_ADDR_HI, T0);
        rom(452) := rv_li(T0, 2);                   -- 2 dwords = 8 bytes
        rom(453) := app_dmem_dma(T0);               -- trigger DMEM DMA, auto-waits
        rom(454) := rv_i_type(RV_OP_JALR, 0, "000", RA, 0);  -- return

        -----------------------------------------------------------------------
        -- PIO_DATA_PHASE (words 456-495): Multi-sector PIO data transfer
        -- Entry: TFD already updated from PIO Setup, error checked
        -- Flow: write PSFIS → post PSS → PRDT xfer → wait PIO/D2H → loop
        -----------------------------------------------------------------------
        -- Write PSFIS to host FB
        rom(456) := rv_jal(RA, woff(L_WRITE_PSFIS - 456));
        rom(457) := rv_li(T0, 2**IS_PSS_BIT);
        rom(458) := app_post_int(T0);

        -- Start PRDT for PIO data transfer
        rom(459) := app_csrs(T0, APP_CSR_CMD_HDR_DW0);
        rom(460) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SRL_SRA, T0, 16);  -- PRDTL
        -- PIO direction from PIO Setup FIS D-bit (not command header W-bit)
        rom(461) := app_csrs(T1, APP_CSR_PIO_D_BIT);
        rom(462) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T1, 1);  -- D bit
        rom(463) := rv_nop;  -- padding (was 3 instructions, now 2)
        rom(464) := app_dma_prdt(T0, T1);

        -- Wait for next PIO Setup or D2H FIS
        rom(465) := rv_li(T0, (2**APP_EVT_PIO_VALID) + (2**APP_EVT_D2H_VALID));
        rom(466) := app_wait_evt(T0);

        -- Check which event fired
        rom(467) := app_csrs(T0, APP_CSR_LAST_EVT_MATCH);
        -- Check PIO_VALID → loop back for next sector
        rom(468) := rv_li(T1, 2**APP_EVT_PIO_VALID);
        rom(469) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(470) := rv_bnez(T2, woff(L_HANDLE_PIO - 470));

        -- Must be D2H → D2H completion path
        rom(471) := app_csrs(T0, APP_CSR_D2H_STATUS);
        rom(472) := app_csrw(APP_CSR_TFD_OUT_STS, T0);
        rom(473) := app_csrs(T1, APP_CSR_D2H_ERROR);
        rom(474) := app_csrw(APP_CSR_TFD_OUT_ERR, T1);
        -- Check ERR
        rom(475) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 1);
        rom(476) := rv_bnez(T1, woff(L_HANDLE_ERROR - 476));
        -- Success: write RFIS, clear CI, post DHRS
        rom(477) := rv_j(woff(L_D2H_COMPLETE - 477));

        -----------------------------------------------------------------------
        -- ALPE_CHECK (words 478-488): Check UFIS, idle timeout, PM/wake
        -- Entry: T0 has event bitmap from EVT_DISPATCH
        -----------------------------------------------------------------------
        -- Check UFIS first
        rom(478) := rv_li(T1, 2**APP_EVT_UFIS_VALID);
        rom(479) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(480) := rv_bnez(T2, woff(L_HANDLE_UFIS - 480));
        -- Check idle timeout
        rom(481) := rv_li(T1, 2**APP_EVT_IDLE_TIMEOUT);
        rom(482) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(483) := rv_beqz(T2, woff(L_HANDLE_WAKE - 483));
        -- Idle timeout fired: read SCTL.IPM (needed by TRY_PARTIAL/TRY_SLUMBER)
        rom(484) := app_csrs(T1, APP_CSR_SCTL_IPM);
        -- Read ASP (bit 1 of CMD_ALPE CSR)
        rom(485) := app_csrs(T0, APP_CSR_CMD_ALPE);
        rom(486) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_AND, T0, 2);  -- ASP bit
        rom(487) := rv_bnez(T0, woff(L_TRY_SLUMBER - 487));
        rom(488) := rv_j(woff(L_TRY_PARTIAL - 488));

        -----------------------------------------------------------------------
        -- HANDLE_UFIS (words 489-501): Unknown FIS → DMA UFIS to host FB+0x60
        -- Entry: unknown FIS already captured in DMEM UFIS area by hardware
        -- Flow: set DMEM_DMA_BASE → compute host addr → trigger DMA → post UFS
        -----------------------------------------------------------------------
        rom(489) := rv_li(T2, DMEM_UFIS_BASE);
        rom(490) := app_csrw(APP_CSR_DMEM_DMA_BASE, T2);
        -- Host addr = FB_BASE + 0x60 (UFIS area in FIS receive structure)
        rom(491) := app_csrs(T0, APP_CSR_FB_BASE_LO);
        rom(492) := rv_li(T1, 16#60#);
        rom(493) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_NORMAL);
        rom(494) := app_csrw(APP_CSR_DMA_ADDR_LO, T0);
        rom(495) := app_csrs(T0, APP_CSR_FB_BASE_HI);
        rom(496) := app_csrw(APP_CSR_DMA_ADDR_HI, T0);
        -- DMA dword count from UFIS_DWORD_CNT CSR
        rom(497) := app_csrs(T0, APP_CSR_UFIS_DWORD_CNT);
        rom(498) := app_dmem_dma(T0);
        -- Post UFS interrupt (PxIS bit 4 = UFS)
        rom(499) := rv_li(T0, 2**PxIS_UFS);
        rom(500) := app_post_int(T0);
        -- Return to main loop
        rom(501) := rv_j(woff(L_MAIN_LOOP - 501));

        -- Words 502-511: reserved

        -----------------------------------------------------------------------
        -- HANDLE_ATAPI (words 512-550): ATAPI PACKET command handler
        -- Entry: s0=slot, s1=slot mask, FIS CSRs loaded, A-bit=1
        -- Flow:
        --   1. Override command to PACKET (0xA0), send H2D FIS
        --   2. Wait for PIO Setup from device (D=1, host→device)
        --   3. DMA fetch 4 dwords from CTBA+0x40 (ACMD) into DMA_BUF
        --   4. Send DMA_BUF[0..3] as Data FIS (SEND_DATA_BUF)
        --   5. Wait for PIO/D2H/DMA_ACT and handle response normally
        -----------------------------------------------------------------------
        -- Override command byte to PACKET (0xA0)
        -- Read FIS_CMD, clear cmd[23:16], insert 0xA0
        rom(512) := app_csrs(T0, APP_CSR_FIS_CMD);
        -- Clear cmd byte: T0 & 0xFF00FFFF
        -- Build mask: T1 = 0x00FF0000
        rom(513) := rv_li(T1, 16#FF#);
        rom(514) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, T1, 16);  -- T1 = 0x00FF0000
        rom(515) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_XOR, T1, -1);  -- T1 = 0xFF00FFFF
        rom(516) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);  -- clear cmd
        -- Insert 0xA0: T1 = 0xA0 << 16 = 0x00A00000
        rom(517) := rv_li(T1, 16#A0#);
        rom(518) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, T1, 16);  -- T1 = 0x00A00000
        rom(519) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        rom(520) := app_csrw(APP_CSR_FIS_CMD, T0);

        -- Apply FBS override before sending
        rom(521) := rv_jal(RA, woff(L_FBS_OVERRIDE - 521));

        -- Send H2D FIS (PACKET command)
        rom(522) := app_send_fis;

        -- Wait for PIO Setup (device sends D=1 for command packet write)
        rom(523) := rv_li(T0, 2**APP_EVT_PIO_VALID);
        rom(524) := app_wait_evt(T0);

        -- DMA fetch ACMD from CTBA+0x40 (4 dwords = 16 bytes)
        rom(525) := app_csrs(T0, APP_CSR_CMD_HDR_CTBA_LO);
        rom(526) := rv_li(T1, 16#40#);  -- ACMD offset in command table
        rom(527) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_NORMAL);
        rom(528) := app_csrw(APP_CSR_DMA_ADDR_LO, T0);
        rom(529) := app_csrs(T0, APP_CSR_CMD_HDR_CTBA_HI);
        rom(530) := app_csrw(APP_CSR_DMA_ADDR_HI, T0);
        rom(531) := rv_li(T0, 4);     -- 4 dwords
        rom(532) := app_dma_cmd(T0);   -- DMA_BUF now has ACMD[0..3]

        -- Send DMA_BUF[0..3] as Data FIS via SEND_DATA_BUF instruction
        rom(533) := rv_li(T0, 4);      -- 4 dwords
        rom(534) := app_send_data_buf(T0);

        -- Now wait for response: PIO Setup, D2H, or DMA Activate
        rom(535) := rv_li(T0, (2**APP_EVT_D2H_VALID) + (2**APP_EVT_PIO_VALID) + (2**APP_EVT_DMA_ACT));
        rom(536) := app_wait_evt(T0);

        -- Dispatch response same as non-NCQ handler
        rom(537) := app_csrs(T0, APP_CSR_LAST_EVT_MATCH);
        -- Check DMA Activate → PRDT data transfer
        rom(538) := rv_li(T1, 2**APP_EVT_DMA_ACT);
        rom(539) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(540) := rv_bnez(T2, woff(L_DO_PRDT_XFER - 540));
        -- Check PIO Setup → PIO data phase
        rom(541) := rv_li(T1, 2**APP_EVT_PIO_VALID);
        rom(542) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(543) := rv_bnez(T2, woff(L_HANDLE_PIO - 543));
        -- Must be D2H → completion path
        rom(544) := app_csrs(T0, APP_CSR_D2H_STATUS);
        rom(545) := app_csrw(APP_CSR_TFD_OUT_STS, T0);
        rom(546) := app_csrs(T1, APP_CSR_D2H_ERROR);
        rom(547) := app_csrw(APP_CSR_TFD_OUT_ERR, T1);
        rom(548) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 1);
        rom(549) := rv_bnez(T1, woff(L_HANDLE_ERROR - 549));
        rom(550) := rv_j(woff(L_D2H_COMPLETE - 550));

        return rom;
    end function;

end package body app_ucode_pkg;
