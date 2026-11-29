-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_regs_port.vhd
-- Standard: VHDL-2008
-- AHCI Per-Port Registers (PxCLB, PxFB, PxIS, PxIE, PxCMD, PxTFD, PxSIG, etc.)
-- Reference: AHCI 1.3.1 Specification, Section 3.3

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.ahci_regs_pkg.all;

entity ahci_regs_port is
    generic (
        G_PORT_NUM : natural := 0
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Register access interface (from ahci_regs_hba)
        reg_addr        : in  std_logic_vector(6 downto 0);  -- 128 bytes per port
        reg_wr_en       : in  std_logic;
        reg_rd_en       : in  std_logic;
        reg_wr_data     : in  std_logic_vector(31 downto 0);
        reg_rd_data     : out std_logic_vector(31 downto 0);

        -- Port control outputs (directly to port FSM)
        clb_base        : out std_logic_vector(63 downto 0); -- Command List Base
        fb_base         : out std_logic_vector(63 downto 0); -- FIS Base
        cmd_start       : out std_logic;                      -- PxCMD.ST
        cmd_fre         : out std_logic;                      -- PxCMD.FRE
        cmd_clo         : out std_logic;                      -- PxCMD.CLO
        cmd_pod         : out std_logic;                      -- PxCMD.POD
        cmd_sud         : out std_logic;                      -- PxCMD.SUD
        sctl_det        : out std_logic_vector(3 downto 0);  -- PxSCTL.DET
        sctl_spd        : out std_logic_vector(3 downto 0);  -- PxSCTL.SPD
        sctl_ipm        : out std_logic_vector(3 downto 0);  -- PxSCTL.IPM
        ie_mask         : out std_logic_vector(31 downto 0); -- PxIE

        -- Port Multiplier
        cmd_pma         : out std_logic;                      -- PxCMD.PMA

        -- FIS-based Switching outputs
        fbs_en          : out std_logic;                      -- PxFBS.EN
        fbs_dev         : out std_logic_vector(3 downto 0);  -- PxFBS.DEV

        -- FIS-based Switching inputs (from app_core)
        fbs_sde_in      : in  std_logic;                      -- Set SDE
        fbs_dwe_in      : in  std_logic_vector(3 downto 0);  -- DWE value
        fbs_dec_pulse   : out std_logic;                      -- DEC write pulse

        -- Power Management outputs
        cmd_icc         : out std_logic_vector(3 downto 0);  -- PxCMD.ICC
        cmd_alpe        : out std_logic;                      -- PxCMD.ALPE
        cmd_asp         : out std_logic;                      -- PxCMD.ASP
        cmd_apste       : out std_logic;                      -- PxCMD.APSTE

        -- Power Management inputs
        icc_clear       : in  std_logic;                      -- Clear ICC after processing
        ipm_status_in   : in  std_logic_vector(3 downto 0);  -- From microcode → PxSSTS.IPM

        -- Port status inputs (from port FSM/SATA)
        cmd_cr_in       : in  std_logic;                      -- Command Running
        cmd_fr_in       : in  std_logic;                      -- FIS Receive Running
        cmd_ccs_in      : in  std_logic_vector(4 downto 0);  -- Current Command Slot
        tfd_sts_in      : in  std_logic_vector(7 downto 0);  -- Task File Status
        tfd_err_in      : in  std_logic_vector(7 downto 0);  -- Task File Error
        sig_in          : in  std_logic_vector(31 downto 0); -- Device Signature
        ssts_det_in     : in  std_logic_vector(3 downto 0);  -- Device Detection
        ssts_spd_in     : in  std_logic_vector(3 downto 0);  -- Current Speed
        ssts_ipm_in     : in  std_logic_vector(3 downto 0);  -- Interface PM State
        serr_in         : in  std_logic_vector(31 downto 0); -- SATA Errors (set only)

        -- Command interface (32-bit CI register)
        ci_set          : in  std_logic_vector(31 downto 0); -- Set CI bits (SW write)
        ci_clear        : in  std_logic_vector(31 downto 0); -- Clear CI bits (HW completion)
        ci_out          : out std_logic_vector(31 downto 0); -- Current CI value

        -- Interrupt status (W1C from SW, set from HW)
        is_set          : in  std_logic_vector(31 downto 0); -- Set IS bits (HW events)
        is_out          : out std_logic;                      -- Any interrupt pending (masked)
        is_reg_out      : out std_logic_vector(31 downto 0); -- Latched PxIS (unmasked)

        -- SACT (NCQ active tags)
        sact_clear      : in  std_logic_vector(31 downto 0); -- Clear SACT bits (HW completion)
        sact_out        : out std_logic_vector(31 downto 0);

        -- CLO handler input (from port FSM)
        clo_clear_bsy_in: in  std_logic                       -- Clear BSY/DRQ + self-clear CLO
    );
end entity ahci_regs_port;

architecture rtl of ahci_regs_port is

    -- Register storage
    signal reg_clb      : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_clbu     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_fb       : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_fbu      : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_is       : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_ie       : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_cmd      : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_tfd      : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_sig      : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_ssts     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_sctl     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_serr     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_sact     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_ci       : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_sntf     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_fbs      : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_devslp   : std_logic_vector(31 downto 0) := (others => '0');

    -- Read data register
    signal rd_data_r    : std_logic_vector(31 downto 0) := (others => '0');

    -- FBS DEC pulse
    signal fbs_dec_r    : std_logic := '0';

begin

    -- Output assignments
    reg_rd_data <= rd_data_r;

    clb_base    <= reg_clbu & reg_clb(31 downto 10) & "0000000000";  -- 1KB aligned
    fb_base     <= reg_fbu & reg_fb(31 downto 8) & "00000000";       -- 256-byte aligned

    cmd_start   <= reg_cmd(PxCMD_ST);
    cmd_fre     <= reg_cmd(PxCMD_FRE);
    cmd_clo     <= reg_cmd(PxCMD_CLO);
    cmd_pod     <= reg_cmd(PxCMD_POD);
    cmd_sud     <= reg_cmd(PxCMD_SUD);

    sctl_det    <= reg_sctl(PxSCTL_DET_HI downto PxSCTL_DET_LO);
    sctl_spd    <= reg_sctl(PxSCTL_SPD_HI downto PxSCTL_SPD_LO);
    sctl_ipm    <= reg_sctl(PxSCTL_IPM_HI downto PxSCTL_IPM_LO);

    ie_mask     <= reg_ie;
    ci_out      <= reg_ci;
    sact_out    <= reg_sact;

    cmd_pma     <= reg_cmd(PxCMD_PMA);
    fbs_en      <= reg_fbs(PxFBS_EN);
    fbs_dev     <= reg_fbs(PxFBS_DEV_HI downto PxFBS_DEV_LO);

    cmd_icc     <= reg_cmd(PxCMD_ICC_HI downto PxCMD_ICC_LO);
    cmd_alpe    <= reg_cmd(PxCMD_ALPE);
    cmd_asp     <= reg_cmd(PxCMD_ASP);
    cmd_apste   <= reg_cmd(PxCMD_APSTE);

    -- Interrupt pending: any IS bit set and corresponding IE bit enabled
    is_out <= '1' when (reg_is and reg_ie) /= x"00000000" else '0';
    is_reg_out <= reg_is;

    fbs_dec_pulse <= fbs_dec_r;

    -- Register access process
    process(clk)
        variable addr_v : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                reg_clb   <= (others => '0');
                reg_clbu  <= (others => '0');
                reg_fb    <= (others => '0');
                reg_fbu   <= (others => '0');
                reg_is    <= (others => '0');
                reg_ie    <= (others => '0');
                reg_cmd   <= (others => '0');
                reg_tfd   <= AHCI_TFD_INIT;
                reg_sig   <= AHCI_SIG_NO_DEVICE;
                reg_ssts  <= (others => '0');
                reg_sctl  <= (others => '0');
                reg_serr  <= (others => '0');
                reg_sact  <= (others => '0');
                reg_ci    <= (others => '0');
                reg_sntf  <= (others => '0');
                reg_fbs   <= (others => '0');
                reg_devslp<= (others => '0');
            else
                -- Default: clear single-cycle pulses
                fbs_dec_r <= '0';

                -- Update read-only fields from hardware
                reg_cmd(PxCMD_CR)           <= cmd_cr_in;
                reg_cmd(PxCMD_FR)           <= cmd_fr_in;
                reg_cmd(PxCMD_CCS_HI downto PxCMD_CCS_LO) <= cmd_ccs_in;
                reg_cmd(PxCMD_FBSCP)        <= '1';  -- FBS capable
                reg_tfd(PxTFD_STS_HI downto PxTFD_STS_LO) <= tfd_sts_in;
                reg_tfd(PxTFD_ERR_HI downto PxTFD_ERR_LO) <= tfd_err_in;
                reg_sig   <= sig_in;
                reg_ssts(PxSSTS_DET_HI downto PxSSTS_DET_LO) <= ssts_det_in;
                reg_ssts(PxSSTS_SPD_HI downto PxSSTS_SPD_LO) <= ssts_spd_in;
                reg_ssts(PxSSTS_IPM_HI downto PxSSTS_IPM_LO) <= ipm_status_in;

                -- ICC clear from microcode
                if icc_clear = '1' then
                    reg_cmd(PxCMD_ICC_HI downto PxCMD_ICC_LO) <= (others => '0');
                end if;

                -- FBS: HW sets SDE and DWE
                if fbs_sde_in = '1' then
                    reg_fbs(PxFBS_SDE) <= '1';
                    reg_fbs(PxFBS_DWE_HI downto PxFBS_DWE_LO) <= fbs_dwe_in;
                end if;

                -- CLO: clear BSY/DRQ in TFD, self-clear CLO bit
                if clo_clear_bsy_in = '1' then
                    reg_tfd(7) <= '0';  -- BSY (TFD.STS bit 7)
                    reg_tfd(3) <= '0';  -- DRQ (TFD.STS bit 3)
                    reg_cmd(PxCMD_CLO) <= '0';
                end if;

                -- SERR: HW can set bits (W1C from SW)
                reg_serr <= reg_serr or serr_in;

                -- IS: HW can set bits (W1C from SW)
                reg_is <= reg_is or is_set;

                -- CI: HW can set bits (ci_set), HW clears on completion
                reg_ci <= (reg_ci or ci_set) and not ci_clear;

                -- SACT: HW clears on NCQ completion (SW sets via RW1S write)
                reg_sact <= reg_sact and not sact_clear;

                -- Register write
                if reg_wr_en = '1' then
                    addr_v := to_integer(unsigned(reg_addr));

                    case addr_v is
                        when AHCI_PxCLB =>
                            reg_clb <= reg_wr_data;

                        when AHCI_PxCLBU =>
                            reg_clbu <= reg_wr_data;

                        when AHCI_PxFB =>
                            reg_fb <= reg_wr_data;

                        when AHCI_PxFBU =>
                            reg_fbu <= reg_wr_data;

                        when AHCI_PxIS =>
                            -- W1C: write 1 to clear
                            reg_is <= reg_is and not reg_wr_data;

                        when AHCI_PxIE =>
                            reg_ie <= reg_wr_data;

                        when AHCI_PxCMD =>
                            -- Only write RW bits, preserve RO bits
                            reg_cmd(PxCMD_ST)   <= reg_wr_data(PxCMD_ST);
                            reg_cmd(PxCMD_SUD)  <= reg_wr_data(PxCMD_SUD);
                            reg_cmd(PxCMD_POD)  <= reg_wr_data(PxCMD_POD);
                            reg_cmd(PxCMD_CLO)  <= reg_wr_data(PxCMD_CLO);
                            reg_cmd(PxCMD_FRE)  <= reg_wr_data(PxCMD_FRE);
                            reg_cmd(PxCMD_PMA)  <= reg_wr_data(PxCMD_PMA);
                            reg_cmd(PxCMD_APSTE)<= reg_wr_data(PxCMD_APSTE);
                            reg_cmd(PxCMD_ATAPI)<= reg_wr_data(PxCMD_ATAPI);
                            reg_cmd(PxCMD_DLAE) <= reg_wr_data(PxCMD_DLAE);
                            reg_cmd(PxCMD_ALPE) <= reg_wr_data(PxCMD_ALPE);
                            reg_cmd(PxCMD_ASP)  <= reg_wr_data(PxCMD_ASP);
                            reg_cmd(PxCMD_ICC_HI downto PxCMD_ICC_LO) <=
                                reg_wr_data(PxCMD_ICC_HI downto PxCMD_ICC_LO);

                        when AHCI_PxSCTL =>
                            reg_sctl <= reg_wr_data;

                        when AHCI_PxSERR =>
                            -- W1C: write 1 to clear
                            reg_serr <= reg_serr and not reg_wr_data;

                        when AHCI_PxSACT =>
                            -- RW1S: write 1 to set bits (NCQ active tags)
                            reg_sact <= reg_sact or reg_wr_data;

                        when AHCI_PxCI =>
                            -- RW1S: write 1 to set bits
                            reg_ci <= reg_ci or reg_wr_data;

                        when AHCI_PxSNTF =>
                            -- W1C
                            reg_sntf <= reg_sntf and not reg_wr_data;

                        when AHCI_PxFBS =>
                            -- EN: only writable when ST=0
                            if reg_cmd(PxCMD_ST) = '0' then
                                reg_fbs(PxFBS_EN) <= reg_wr_data(PxFBS_EN);
                            end if;
                            -- DEC: W1S, clears SDE when written as 1
                            if reg_wr_data(PxFBS_DEC) = '1' then
                                reg_fbs(PxFBS_SDE) <= '0';
                                fbs_dec_r <= '1';
                            end if;
                            -- DEV: always writable
                            reg_fbs(PxFBS_DEV_HI downto PxFBS_DEV_LO) <=
                                reg_wr_data(PxFBS_DEV_HI downto PxFBS_DEV_LO);
                            -- SDE, ADO, DWE are read-only

                        when AHCI_PxDEVSLP =>
                            reg_devslp <= reg_wr_data;

                        when others =>
                            null;
                    end case;
                end if;

                -- Register read
                if reg_rd_en = '1' then
                    addr_v := to_integer(unsigned(reg_addr));

                    case addr_v is
                        when AHCI_PxCLB =>
                            rd_data_r <= reg_clb;
                        when AHCI_PxCLBU =>
                            rd_data_r <= reg_clbu;
                        when AHCI_PxFB =>
                            rd_data_r <= reg_fb;
                        when AHCI_PxFBU =>
                            rd_data_r <= reg_fbu;
                        when AHCI_PxIS =>
                            rd_data_r <= reg_is;
                        when AHCI_PxIE =>
                            rd_data_r <= reg_ie;
                        when AHCI_PxCMD =>
                            rd_data_r <= reg_cmd;
                        when AHCI_PxTFD =>
                            rd_data_r <= reg_tfd;
                        when AHCI_PxSIG =>
                            rd_data_r <= reg_sig;
                        when AHCI_PxSSTS =>
                            rd_data_r <= reg_ssts;
                        when AHCI_PxSCTL =>
                            rd_data_r <= reg_sctl;
                        when AHCI_PxSERR =>
                            rd_data_r <= reg_serr;
                        when AHCI_PxSACT =>
                            rd_data_r <= reg_sact;
                        when AHCI_PxCI =>
                            rd_data_r <= reg_ci;
                        when AHCI_PxSNTF =>
                            rd_data_r <= reg_sntf;
                        when AHCI_PxFBS =>
                            rd_data_r <= reg_fbs;
                        when AHCI_PxDEVSLP =>
                            rd_data_r <= reg_devslp;
                        when others =>
                            rd_data_r <= (others => '0');
                    end case;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
