-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_regs_pkg.vhd
-- Standard: VHDL-2008
-- AHCI 1.3.1 register definitions: offsets, bitfields, masks
-- Reference: Serial ATA AHCI 1.3.1 Specification, Chapter 3

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package ahci_regs_pkg is

    ---------------------------------------------------------------------------
    -- Memory Map Overview
    -- 0x0000 - 0x00FF: Generic Host Control (256 bytes)
    -- 0x0100 - 0x017F: Port 0 registers (128 bytes)
    -- 0x0180 - 0x01FF: Port 1 registers (128 bytes)
    -- 0x0200 - 0x027F: Port 2 registers (128 bytes)
    -- 0x0280 - 0x02FF: Port 3 registers (128 bytes)
    -- Total: 4KB addressable
    ---------------------------------------------------------------------------

    ---------------------------------------------------------------------------
    -- Generic Host Control Register Offsets (0x00 - 0x2B)
    ---------------------------------------------------------------------------
    constant AHCI_GHC_CAP       : natural := 16#00#;  -- HBA Capabilities (RO)
    constant AHCI_GHC_GHC       : natural := 16#04#;  -- Global HBA Control (RW)
    constant AHCI_GHC_IS        : natural := 16#08#;  -- Interrupt Status (RWC)
    constant AHCI_GHC_PI        : natural := 16#0C#;  -- Ports Implemented (RO)
    constant AHCI_GHC_VS        : natural := 16#10#;  -- Version (RO)
    constant AHCI_GHC_CCC_CTL   : natural := 16#14#;  -- CCC Control (RW)
    constant AHCI_GHC_CCC_PORTS : natural := 16#18#;  -- CCC Ports (RW)
    constant AHCI_GHC_EM_LOC    : natural := 16#1C#;  -- Enclosure Mgmt Location (RO)
    constant AHCI_GHC_EM_CTL    : natural := 16#20#;  -- Enclosure Mgmt Control (RW)
    constant AHCI_GHC_CAP2      : natural := 16#24#;  -- Extended Capabilities (RO)
    constant AHCI_GHC_BOHC      : natural := 16#28#;  -- BIOS/OS Handoff (RW)

    -- Port register base offset (0x100 + port * 0x80)
    constant AHCI_PORT_BASE     : natural := 16#100#;
    constant AHCI_PORT_SIZE     : natural := 16#80#;  -- 128 bytes per port

    ---------------------------------------------------------------------------
    -- Port Register Offsets (relative to port base)
    ---------------------------------------------------------------------------
    constant AHCI_PxCLB        : natural := 16#00#;  -- Command List Base Address
    constant AHCI_PxCLBU       : natural := 16#04#;  -- Command List Base Upper
    constant AHCI_PxFB         : natural := 16#08#;  -- FIS Base Address
    constant AHCI_PxFBU        : natural := 16#0C#;  -- FIS Base Upper
    constant AHCI_PxIS         : natural := 16#10#;  -- Interrupt Status (RWC)
    constant AHCI_PxIE         : natural := 16#14#;  -- Interrupt Enable (RW)
    constant AHCI_PxCMD        : natural := 16#18#;  -- Command and Status (RW)
    constant AHCI_PxRESERVED   : natural := 16#1C#;  -- Reserved
    constant AHCI_PxTFD        : natural := 16#20#;  -- Task File Data (RO)
    constant AHCI_PxSIG        : natural := 16#24#;  -- Signature (RO)
    constant AHCI_PxSSTS       : natural := 16#28#;  -- SATA Status (RO)
    constant AHCI_PxSCTL       : natural := 16#2C#;  -- SATA Control (RW)
    constant AHCI_PxSERR       : natural := 16#30#;  -- SATA Error (RWC)
    constant AHCI_PxSACT       : natural := 16#34#;  -- SATA Active (RW)
    constant AHCI_PxCI         : natural := 16#38#;  -- Command Issue (RW1S)
    constant AHCI_PxSNTF       : natural := 16#3C#;  -- SATA Notification (RWC)
    constant AHCI_PxFBS        : natural := 16#40#;  -- FIS-based Switching (RW)
    constant AHCI_PxDEVSLP     : natural := 16#44#;  -- Device Sleep (RW)

    ---------------------------------------------------------------------------
    -- CAP Register Bits (HBA Capabilities, Read-Only)
    ---------------------------------------------------------------------------
    constant CAP_NP_LO         : natural := 0;   -- Number of Ports (4:0) = NP-1
    constant CAP_NP_HI         : natural := 4;
    constant CAP_SXS           : natural := 5;   -- Supports External SATA
    constant CAP_EMS           : natural := 6;   -- Enclosure Management Supported
    constant CAP_CCCS          : natural := 7;   -- Command Completion Coalescing
    constant CAP_NCS_LO        : natural := 8;   -- Number of Command Slots (12:8)
    constant CAP_NCS_HI        : natural := 12;
    constant CAP_PSC           : natural := 13;  -- Partial State Capable
    constant CAP_SSC           : natural := 14;  -- Slumber State Capable
    constant CAP_PMD           : natural := 15;  -- PIO Multiple DRQ Block
    constant CAP_FBSS          : natural := 16;  -- FIS-based Switching
    constant CAP_SPM           : natural := 17;  -- Port Multiplier
    constant CAP_SAM           : natural := 18;  -- AHCI Mode Only
    constant CAP_RESERVED      : natural := 19;
    constant CAP_ISS_LO        : natural := 20;  -- Interface Speed (23:20)
    constant CAP_ISS_HI        : natural := 23;
    constant CAP_SCLO          : natural := 24;  -- Command List Override
    constant CAP_SAL           : natural := 25;  -- Activity LED
    constant CAP_SALP          : natural := 26;  -- Aggressive Link PM
    constant CAP_SSS           : natural := 27;  -- Staggered Spin-up
    constant CAP_SMPS          : natural := 28;  -- Mechanical Presence Switch
    constant CAP_SSNTF         : natural := 29;  -- SNotification Register
    constant CAP_SNCQ          : natural := 30;  -- Native Command Queuing
    constant CAP_S64A          : natural := 31;  -- 64-bit Addressing

    -- ISS (Interface Speed Support) values
    constant ISS_GEN1          : std_logic_vector(3 downto 0) := "0001";  -- 1.5 Gbps
    constant ISS_GEN2          : std_logic_vector(3 downto 0) := "0010";  -- 3.0 Gbps
    constant ISS_GEN3          : std_logic_vector(3 downto 0) := "0011";  -- 6.0 Gbps

    -- Our CAP value: 4 ports (NP=3), 32 slots (NCS=31), Gen1, S64A, NCQ
    -- SPM=1, FBSS=1, PSC=1, SSC=1, SALP=1, EMS=1
    constant AHCI_CAP_VALUE    : std_logic_vector(31 downto 0) :=
        x"E" &          -- S64A=1, SNCQ=1, SSNTF=1, SMPS=0
        "0101" &        -- SSS=0, SALP=1, SAL=0, SCLO=1
        ISS_GEN1 &      -- Gen1 (1.5 Gbps)
        "011" &         -- Reserved=0, SAM=1, SPM=1
        "1" &           -- FBSS=1
        "110" &         -- PMD=0, SSC=1, PSC=1
        "11111" &       -- NCS=31 (32 command slots)
        "010" &         -- CCCS=0, EMS=1, SXS=0
        "00011";        -- NP=3 (4 ports)

    ---------------------------------------------------------------------------
    -- CAP2 Register Bits (Extended Capabilities, Read-Only)
    ---------------------------------------------------------------------------
    constant CAP2_BOH          : natural := 0;   -- BIOS/OS Handoff
    constant CAP2_NVMP         : natural := 1;   -- NVMHCI Present
    constant CAP2_APST         : natural := 2;   -- Automatic Partial to Slumber Transitions

    -- CAP2 value: APST=1 (PxCMD.APSTE supported), BOH=0 (no BIOS handoff)
    constant AHCI_CAP2_VALUE   : std_logic_vector(31 downto 0) := x"00000004";

    ---------------------------------------------------------------------------
    -- PxFBS Register Bits (FIS-based Switching)
    ---------------------------------------------------------------------------
    constant PxFBS_EN          : natural := 0;   -- Enable (RW, only when ST=0 & FRE=1)
    constant PxFBS_DEC         : natural := 1;   -- Device Error Clear (W1S)
    constant PxFBS_SDE         : natural := 2;   -- Single Device Error (RO)
    constant PxFBS_DEV_LO      : natural := 8;   -- Device To Issue (11:8, RW)
    constant PxFBS_DEV_HI      : natural := 11;
    constant PxFBS_ADO_LO      : natural := 12;  -- Active Device Optimization (15:12, RO)
    constant PxFBS_ADO_HI      : natural := 15;
    constant PxFBS_DWE_LO      : natural := 16;  -- Device With Error (19:16, RO)
    constant PxFBS_DWE_HI      : natural := 19;

    ---------------------------------------------------------------------------
    -- ICC (Interface Communication Control) values
    ---------------------------------------------------------------------------
    constant ICC_NO_OP         : std_logic_vector(3 downto 0) := "0000";
    constant ICC_ACTIVE        : std_logic_vector(3 downto 0) := "0001";
    constant ICC_PARTIAL       : std_logic_vector(3 downto 0) := "0010";
    constant ICC_SLUMBER       : std_logic_vector(3 downto 0) := "0110";

    ---------------------------------------------------------------------------
    -- Enclosure Management Constants
    ---------------------------------------------------------------------------
    -- EM_LOC: size=4 dwords (16 bytes), offset=0x10 dwords (0x40 bytes from AHCI base)
    constant AHCI_EM_LOC_VALUE : std_logic_vector(31 downto 0) := x"00040010";
    constant AHCI_EM_BUF_BASE  : natural := 16#40#;  -- EM buffer byte offset

    -- EM_CTL bit positions
    constant EM_CTL_CTL_TM     : natural := 8;   -- Transmit Message (RW, self-clearing)
    constant EM_CTL_CTL_RST    : natural := 9;   -- Reset (RW, self-clearing)
    constant EM_CTL_LED        : natural := 16;  -- LED message type supported (RO)
    constant EM_CTL_SMB        : natural := 24;  -- SMBus message type (RO, =0)
    constant EM_CTL_XMT        : natural := 25;  -- Transmit only (RO, =1)
    constant EM_CTL_ALHD       : natural := 26;  -- Activity LED HW Driven (RO, =1)

    -- LED message bit positions within message dword
    constant EM_LED_ACTIVITY   : natural := 16;  -- Activity LED
    constant EM_LED_LOCATE     : natural := 17;  -- Locate LED
    constant EM_LED_FAULT      : natural := 18;  -- Fault LED

    ---------------------------------------------------------------------------
    -- GHC Register Bits (Global HBA Control)
    ---------------------------------------------------------------------------
    constant GHC_HR            : natural := 0;   -- HBA Reset (RW, self-clearing)
    constant GHC_IE            : natural := 1;   -- Interrupt Enable (RW)
    constant GHC_MRSM          : natural := 2;   -- MSI Revert to Single Msg (RO)
    -- Bits 30:3 reserved
    constant GHC_AE            : natural := 31;  -- AHCI Enable (RW, RO when 1)

    -- GHC initial value (AHCI mode only, so AE=1 and RO)
    constant AHCI_GHC_INIT     : std_logic_vector(31 downto 0) := x"80000000";

    ---------------------------------------------------------------------------
    -- PxIS Register Bits (Port Interrupt Status, RW1C)
    ---------------------------------------------------------------------------
    constant PxIS_DHRS         : natural := 0;   -- Device to Host Register FIS
    constant PxIS_PSS          : natural := 1;   -- PIO Setup FIS
    constant PxIS_DSS          : natural := 2;   -- DMA Setup FIS
    constant PxIS_SDBS         : natural := 3;   -- Set Device Bits
    constant PxIS_UFS          : natural := 4;   -- Unknown FIS
    constant PxIS_DPS          : natural := 5;   -- Descriptor Processed
    constant PxIS_PCS          : natural := 6;   -- Port Connect Change
    constant PxIS_DMPS         : natural := 7;   -- Device Mechanical Presence
    -- Bits 21:8 reserved
    constant PxIS_PRCS         : natural := 22;  -- PhyRdy Change
    constant PxIS_IPMS         : natural := 23;  -- Incorrect Port Multiplier
    constant PxIS_OFS          : natural := 24;  -- Overflow
    -- Bit 25 reserved
    constant PxIS_INFS         : natural := 26;  -- Interface Non-fatal Error
    constant PxIS_IFS          : natural := 27;  -- Interface Fatal Error
    constant PxIS_HBDS         : natural := 28;  -- Host Bus Data Error
    constant PxIS_HBFS         : natural := 29;  -- Host Bus Fatal Error
    constant PxIS_TFES         : natural := 30;  -- Task File Error
    constant PxIS_CPDS         : natural := 31;  -- Cold Port Detect

    -- All PxIS bits (for W1C mask)
    constant PxIS_ALL_MASK     : std_logic_vector(31 downto 0) := x"FDC000FF";

    ---------------------------------------------------------------------------
    -- PxIE Register Bits (Port Interrupt Enable)
    -- Same bit positions as PxIS
    ---------------------------------------------------------------------------
    constant PxIE_DHRE         : natural := 0;
    constant PxIE_PSE          : natural := 1;
    constant PxIE_DSE          : natural := 2;
    constant PxIE_SDBE         : natural := 3;
    constant PxIE_UFE          : natural := 4;
    constant PxIE_DPE          : natural := 5;
    constant PxIE_PCE          : natural := 6;
    constant PxIE_DMPE         : natural := 7;
    constant PxIE_PRCE         : natural := 22;
    constant PxIE_IPME         : natural := 23;
    constant PxIE_OFE          : natural := 24;
    constant PxIE_INFE         : natural := 26;
    constant PxIE_IFE          : natural := 27;
    constant PxIE_HBDE         : natural := 28;
    constant PxIE_HBFE         : natural := 29;
    constant PxIE_TFEE         : natural := 30;
    constant PxIE_CPDE         : natural := 31;

    ---------------------------------------------------------------------------
    -- PxCMD Register Bits (Command and Status)
    ---------------------------------------------------------------------------
    constant PxCMD_ST          : natural := 0;   -- Start (RW)
    constant PxCMD_SUD         : natural := 1;   -- Spin-Up Device (RW)
    constant PxCMD_POD         : natural := 2;   -- Power On Device (RW)
    constant PxCMD_CLO         : natural := 3;   -- Command List Override (RW)
    constant PxCMD_FRE         : natural := 4;   -- FIS Receive Enable (RW)
    -- Bits 7:5 reserved
    constant PxCMD_CCS_LO      : natural := 8;   -- Current Command Slot (RO)
    constant PxCMD_CCS_HI      : natural := 12;
    constant PxCMD_MPSS        : natural := 13;  -- Mechanical Presence Switch (RO)
    constant PxCMD_FR          : natural := 14;  -- FIS Receive Running (RO)
    constant PxCMD_CR          : natural := 15;  -- Command List Running (RO)
    constant PxCMD_CPS         : natural := 16;  -- Cold Presence State (RO)
    constant PxCMD_PMA         : natural := 17;  -- Port Multiplier Attached (RW)
    constant PxCMD_HPCP        : natural := 18;  -- Hot Plug Capable (RO)
    constant PxCMD_MPSP        : natural := 19;  -- Mechanical Presence Switch (RO)
    constant PxCMD_CPD         : natural := 20;  -- Cold Presence Detection (RO)
    constant PxCMD_ESP         : natural := 21;  -- External SATA Port (RO)
    constant PxCMD_FBSCP       : natural := 22;  -- FBS Capable (RO)
    constant PxCMD_APSTE       : natural := 23;  -- Auto Partial to Slumber (RW)
    constant PxCMD_ATAPI       : natural := 24;  -- Device is ATAPI (RW)
    constant PxCMD_DLAE        : natural := 25;  -- Drive LED on ATAPI (RW)
    constant PxCMD_ALPE        : natural := 26;  -- Aggressive Link PM Enable (RW)
    constant PxCMD_ASP         : natural := 27;  -- Aggressive Slumber/Partial (RW)
    constant PxCMD_ICC_LO      : natural := 28;  -- Interface Comm Control (RW)
    constant PxCMD_ICC_HI      : natural := 31;

    -- PxCMD RW mask (bits software can write)
    constant PxCMD_RW_MASK     : std_logic_vector(31 downto 0) := x"F3000017";
    -- PxCMD RO mask (bits HBA controls)
    constant PxCMD_RO_MASK     : std_logic_vector(31 downto 0) := x"0CFFFE00";

    ---------------------------------------------------------------------------
    -- PxTFD Register Bits (Task File Data, RO)
    ---------------------------------------------------------------------------
    constant PxTFD_STS_LO      : natural := 0;   -- Status (7:0)
    constant PxTFD_STS_HI      : natural := 7;
    constant PxTFD_ERR_LO      : natural := 8;   -- Error (15:8)
    constant PxTFD_ERR_HI      : natural := 15;

    ---------------------------------------------------------------------------
    -- PxSSTS Register Bits (SATA Status, RO)
    ---------------------------------------------------------------------------
    constant PxSSTS_DET_LO     : natural := 0;   -- Device Detection (3:0)
    constant PxSSTS_DET_HI     : natural := 3;
    constant PxSSTS_SPD_LO     : natural := 4;   -- Current Speed (7:4)
    constant PxSSTS_SPD_HI     : natural := 7;
    constant PxSSTS_IPM_LO     : natural := 8;   -- Interface Power Mgmt (11:8)
    constant PxSSTS_IPM_HI     : natural := 11;

    -- DET values
    constant DET_NO_DEVICE     : std_logic_vector(3 downto 0) := "0000";
    constant DET_DEV_NO_PHY    : std_logic_vector(3 downto 0) := "0001";
    constant DET_DEV_PHY_COMM  : std_logic_vector(3 downto 0) := "0011";
    constant DET_PHY_OFFLINE   : std_logic_vector(3 downto 0) := "0100";

    -- SPD values
    constant SPD_NO_DEVICE     : std_logic_vector(3 downto 0) := "0000";
    constant SPD_GEN1          : std_logic_vector(3 downto 0) := "0001";
    constant SPD_GEN2          : std_logic_vector(3 downto 0) := "0010";
    constant SPD_GEN3          : std_logic_vector(3 downto 0) := "0011";

    -- IPM values
    constant IPM_NOT_PRESENT   : std_logic_vector(3 downto 0) := "0000";
    constant IPM_ACTIVE        : std_logic_vector(3 downto 0) := "0001";
    constant IPM_PARTIAL       : std_logic_vector(3 downto 0) := "0010";
    constant IPM_SLUMBER       : std_logic_vector(3 downto 0) := "0110";
    constant IPM_DEVSLEEP      : std_logic_vector(3 downto 0) := "1000";

    ---------------------------------------------------------------------------
    -- PxSCTL Register Bits (SATA Control)
    ---------------------------------------------------------------------------
    constant PxSCTL_DET_LO     : natural := 0;   -- Device Detection Init (3:0)
    constant PxSCTL_DET_HI     : natural := 3;
    constant PxSCTL_SPD_LO     : natural := 4;   -- Speed Allowed (7:4)
    constant PxSCTL_SPD_HI     : natural := 7;
    constant PxSCTL_IPM_LO     : natural := 8;   -- Interface PM Transitions (11:8)
    constant PxSCTL_IPM_HI     : natural := 11;

    -- DET control values
    constant SCTL_DET_NONE     : std_logic_vector(3 downto 0) := "0000";  -- No action
    constant SCTL_DET_INIT     : std_logic_vector(3 downto 0) := "0001";  -- COMRESET
    constant SCTL_DET_DISABLE  : std_logic_vector(3 downto 0) := "0100";  -- Disable SATA

    ---------------------------------------------------------------------------
    -- PxSERR Register Bits (SATA Error, RW1C)
    ---------------------------------------------------------------------------
    -- Error bits (15:0)
    constant PxSERR_ERR_I      : natural := 0;   -- Recovered Data Integrity
    constant PxSERR_ERR_M      : natural := 1;   -- Recovered Communications
    constant PxSERR_ERR_T      : natural := 8;   -- Transient Data Integrity
    constant PxSERR_ERR_C      : natural := 9;   -- Persistent Comm/Data
    constant PxSERR_ERR_P      : natural := 10;  -- Protocol Error
    constant PxSERR_ERR_E      : natural := 11;  -- Internal Error
    -- Diagnostic bits (31:16)
    constant PxSERR_DIAG_N     : natural := 16;  -- PhyRdy Change
    constant PxSERR_DIAG_I     : natural := 17;  -- PHY Internal Error
    constant PxSERR_DIAG_W     : natural := 18;  -- Comm Wake
    constant PxSERR_DIAG_B     : natural := 19;  -- 10B to 8B Decode Error
    constant PxSERR_DIAG_D     : natural := 20;  -- Disparity Error
    constant PxSERR_DIAG_C     : natural := 21;  -- CRC Error
    constant PxSERR_DIAG_H     : natural := 22;  -- Handshake Error
    constant PxSERR_DIAG_S     : natural := 23;  -- Link Sequence Error
    constant PxSERR_DIAG_T     : natural := 24;  -- Transport State Transition
    constant PxSERR_DIAG_F     : natural := 25;  -- Unknown FIS Type
    constant PxSERR_DIAG_X     : natural := 26;  -- Exchanged

    -- All SERR bits (for W1C mask)
    constant PxSERR_ALL_MASK   : std_logic_vector(31 downto 0) := x"07FF0F03";

    ---------------------------------------------------------------------------
    -- Version Register Value (AHCI 1.3.1)
    ---------------------------------------------------------------------------
    constant AHCI_VERSION      : std_logic_vector(31 downto 0) := x"00010301";

    ---------------------------------------------------------------------------
    -- Port Implemented (4 ports, bits 3:0)
    ---------------------------------------------------------------------------
    constant AHCI_PI_VALUE     : std_logic_vector(31 downto 0) := x"0000000F";

    ---------------------------------------------------------------------------
    -- Utility Functions
    ---------------------------------------------------------------------------
    -- Get port register address
    function port_reg_addr(port_num : natural; offset : natural) return natural;

    -- Check if address is in port register range
    function is_port_addr(addr : natural) return boolean;

    -- Get port number from address
    function get_port_num(addr : natural) return natural;

    -- Get port register offset from address
    function get_port_offset(addr : natural) return natural;

end package ahci_regs_pkg;

package body ahci_regs_pkg is

    ---------------------------------------------------------------------------
    -- Get absolute address for a port register
    ---------------------------------------------------------------------------
    function port_reg_addr(port_num : natural; offset : natural) return natural is
    begin
        return AHCI_PORT_BASE + (port_num * AHCI_PORT_SIZE) + offset;
    end function;

    ---------------------------------------------------------------------------
    -- Check if address is in port register range
    ---------------------------------------------------------------------------
    function is_port_addr(addr : natural) return boolean is
    begin
        return addr >= AHCI_PORT_BASE and addr < (AHCI_PORT_BASE + 4 * AHCI_PORT_SIZE);
    end function;

    ---------------------------------------------------------------------------
    -- Get port number from address
    ---------------------------------------------------------------------------
    function get_port_num(addr : natural) return natural is
    begin
        return (addr - AHCI_PORT_BASE) / AHCI_PORT_SIZE;
    end function;

    ---------------------------------------------------------------------------
    -- Get port register offset from address
    ---------------------------------------------------------------------------
    function get_port_offset(addr : natural) return natural is
    begin
        return (addr - AHCI_PORT_BASE) mod AHCI_PORT_SIZE;
    end function;

end package body ahci_regs_pkg;
