-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_port_fsm.vhd
-- Standard: VHDL-2008
-- Port state machine enforcing AHCI command/FIS ordering
-- Reference: AHCI 1.3.1 Specification, Section 5

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.ahci_pkg.all;

entity ahci_port_fsm is
    generic (
        G_PORT_NUM    : natural := 0;
        G_TIMEOUT_VAL : unsigned(25 downto 0) := to_unsigned(50000000, 26)
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- From registers
        cmd_st          : in  std_logic;         -- PxCMD.ST
        cmd_fre         : in  std_logic;         -- PxCMD.FRE
        cmd_clo         : in  std_logic;         -- PxCMD.CLO (command list override)
        sctl_det        : in  std_logic_vector(3 downto 0);  -- PxSCTL.DET

        -- To registers
        cmd_cr          : out std_logic;         -- PxCMD.CR (command running)
        cmd_fr          : out std_logic;         -- PxCMD.FR (FIS receive running)

        -- PHY/Link status
        phy_ready       : in  std_logic;
        link_up         : in  std_logic;

        -- OOB control
        oob_start       : out std_logic;         -- Start OOB sequence
        oob_done        : in  std_logic;         -- OOB complete

        -- Device detection status
        det_status      : out std_logic_vector(3 downto 0);  -- For PxSSTS.DET

        -- FIS receive control
        fis_rx_enable   : out std_logic;         -- Enable FIS receive buffer writes
        fis_rx_running  : in  std_logic;         -- FIS receive active

        -- Command engine control
        cmd_engine_en   : out std_logic;         -- Enable command processing
        cmd_engine_busy : in  std_logic;         -- Command engine busy

        -- Power management status
        pm_active       : in  std_logic;         -- Link in PM state
        pm_wake         : in  std_logic;         -- Wake from PM event

        -- Error recovery
        error_active    : in  std_logic;         -- Error condition active
        error_clear     : out std_logic;         -- Clear error (reset recovery)

        -- Hot plug interrupt pulses
        pcs_set         : out std_logic;         -- Port Connect Change (PxIS.PCS)
        prcs_set        : out std_logic;         -- PhyRdy Change (PxIS.PRCS)

        -- CLO handler
        clo_clear_bsy   : out std_logic;         -- Clear BSY/DRQ in TFD

        -- State output
        port_state      : out std_logic_vector(3 downto 0)
    );
end entity ahci_port_fsm;

architecture rtl of ahci_port_fsm is

    -- Port state machine states
    type port_state_t is (
        PORT_RESET,          -- Initial/reset state
        PORT_IDLE,           -- Idle, waiting for commands
        PORT_WAIT_CLB_FB,    -- Waiting for CLB/FB to be set
        PORT_FIS_RX_ENABLE,  -- FRE set, enabling FIS receive
        PORT_LINK_BRINGUP,   -- OOB in progress
        PORT_RUNNING,        -- Normal operation
        PORT_STOPPING,       -- ST cleared, draining commands
        PORT_ERROR_RECOVERY  -- Error recovery in progress
    );
    signal state : port_state_t := PORT_RESET;

    -- State encoding for output
    constant STATE_RESET          : std_logic_vector(3 downto 0) := "0000";
    constant STATE_IDLE           : std_logic_vector(3 downto 0) := "0001";
    constant STATE_WAIT_CLB_FB    : std_logic_vector(3 downto 0) := "0010";
    constant STATE_FIS_RX_ENABLE  : std_logic_vector(3 downto 0) := "0011";
    constant STATE_LINK_BRINGUP   : std_logic_vector(3 downto 0) := "0100";
    constant STATE_RUNNING        : std_logic_vector(3 downto 0) := "0101";
    constant STATE_STOPPING       : std_logic_vector(3 downto 0) := "0110";
    constant STATE_ERROR_RECOVERY : std_logic_vector(3 downto 0) := "0111";

    -- Internal signals
    signal cmd_cr_r      : std_logic := '0';
    signal cmd_fr_r      : std_logic := '0';
    signal oob_start_r   : std_logic := '0';
    signal fis_rx_en_r   : std_logic := '0';
    signal cmd_engine_en_r : std_logic := '0';
    signal error_clear_r : std_logic := '0';
    signal det_status_r  : std_logic_vector(3 downto 0) := DET_NO_DEVICE;

    -- Timeout counter (for CR/FR clear timeout)
    -- AHCI spec requires up to 500ms for port operations; 26-bit counter = 670ms @ 100MHz
    signal timeout_cnt   : unsigned(25 downto 0) := (others => '0');

    -- Edge detection for SCTL.DET
    signal sctl_det_prev : std_logic_vector(3 downto 0) := (others => '0');

    -- Hot plug edge detection
    signal link_up_prev    : std_logic := '0';
    signal phy_ready_prev  : std_logic := '0';
    signal pcs_set_r       : std_logic := '0';
    signal prcs_set_r      : std_logic := '0';
    signal clo_clear_bsy_r : std_logic := '0';

begin

    -- Output assignments
    cmd_cr        <= cmd_cr_r;
    cmd_fr        <= cmd_fr_r;
    oob_start     <= oob_start_r;
    fis_rx_enable <= fis_rx_en_r;
    cmd_engine_en <= cmd_engine_en_r;
    error_clear   <= error_clear_r;
    det_status    <= det_status_r;
    pcs_set       <= pcs_set_r;
    prcs_set      <= prcs_set_r;
    clo_clear_bsy <= clo_clear_bsy_r;

    -- State encoding for debug
    with state select port_state <=
        STATE_RESET          when PORT_RESET,
        STATE_IDLE           when PORT_IDLE,
        STATE_WAIT_CLB_FB    when PORT_WAIT_CLB_FB,
        STATE_FIS_RX_ENABLE  when PORT_FIS_RX_ENABLE,
        STATE_LINK_BRINGUP   when PORT_LINK_BRINGUP,
        STATE_RUNNING        when PORT_RUNNING,
        STATE_STOPPING       when PORT_STOPPING,
        STATE_ERROR_RECOVERY when PORT_ERROR_RECOVERY,
        STATE_RESET          when others;

    -- Main state machine
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state          <= PORT_RESET;
                cmd_cr_r       <= '0';
                cmd_fr_r       <= '0';
                oob_start_r    <= '0';
                fis_rx_en_r    <= '0';
                cmd_engine_en_r<= '0';
                error_clear_r  <= '0';
                det_status_r   <= DET_NO_DEVICE;
                timeout_cnt    <= (others => '0');
                sctl_det_prev  <= (others => '0');
                link_up_prev   <= '0';
                phy_ready_prev <= '0';
                pcs_set_r      <= '0';
                prcs_set_r     <= '0';
                clo_clear_bsy_r<= '0';
            else
                -- Default: clear single-cycle signals
                oob_start_r    <= '0';
                error_clear_r  <= '0';
                pcs_set_r      <= '0';
                prcs_set_r     <= '0';
                clo_clear_bsy_r<= '0';

                -- Track SCTL.DET changes
                sctl_det_prev <= sctl_det;

                -- Hot plug edge detection: PCS on any link_up transition
                link_up_prev <= link_up;
                if link_up /= link_up_prev then
                    pcs_set_r <= '1';
                end if;

                -- PRCS on any phy_ready transition
                phy_ready_prev <= phy_ready;
                if phy_ready /= phy_ready_prev then
                    prcs_set_r <= '1';
                end if;

                case state is
                    when PORT_RESET =>
                        cmd_cr_r       <= '0';
                        cmd_fr_r       <= '0';
                        fis_rx_en_r    <= '0';
                        cmd_engine_en_r<= '0';
                        det_status_r   <= DET_NO_DEVICE;

                        -- Check if software wants to initialize link
                        if sctl_det = SCTL_DET_INIT then
                            oob_start_r <= '1';
                            state <= PORT_LINK_BRINGUP;
                        else
                            state <= PORT_IDLE;
                        end if;

                    when PORT_IDLE =>
                        -- Waiting for software to configure port
                        cmd_cr_r <= '0';
                        cmd_engine_en_r <= '0';

                        -- Check for COMRESET request (SCTL.DET = 1)
                        if sctl_det = SCTL_DET_INIT and sctl_det_prev /= SCTL_DET_INIT then
                            oob_start_r <= '1';
                            state <= PORT_LINK_BRINGUP;

                        -- Check for FRE set (enable FIS receive)
                        elsif cmd_fre = '1' then
                            if link_up = '1' then
                                fis_rx_en_r <= '1';
                                cmd_fr_r <= '1';
                                state <= PORT_FIS_RX_ENABLE;
                            else
                                state <= PORT_WAIT_CLB_FB;
                            end if;
                        end if;

                    when PORT_WAIT_CLB_FB =>
                        -- Waiting for link to come up before enabling FIS receive
                        if link_up = '1' then
                            fis_rx_en_r <= '1';
                            cmd_fr_r <= '1';
                            state <= PORT_FIS_RX_ENABLE;
                        elsif sctl_det = SCTL_DET_INIT and sctl_det_prev /= SCTL_DET_INIT then
                            oob_start_r <= '1';
                            state <= PORT_LINK_BRINGUP;
                        end if;

                    when PORT_LINK_BRINGUP =>
                        -- OOB in progress
                        det_status_r <= DET_DEV_NO_PHY;

                        if oob_done = '1' then
                            if link_up = '1' then
                                det_status_r <= DET_DEV_PHY_COMM;
                                -- If FRE was set, enable FIS receive
                                if cmd_fre = '1' then
                                    fis_rx_en_r <= '1';
                                    cmd_fr_r <= '1';
                                    state <= PORT_FIS_RX_ENABLE;
                                else
                                    state <= PORT_IDLE;
                                end if;
                            else
                                det_status_r <= DET_NO_DEVICE;
                                state <= PORT_IDLE;
                            end if;
                        end if;

                        -- Handle COMRESET abort
                        if sctl_det = SCTL_DET_NONE and sctl_det_prev = SCTL_DET_INIT then
                            state <= PORT_IDLE;
                        end if;

                    when PORT_FIS_RX_ENABLE =>
                        -- FIS receive enabled, waiting for ST
                        cmd_fr_r <= fis_rx_running;

                        if cmd_st = '1' then
                            -- ST set - start command processing
                            cmd_cr_r <= '1';
                            cmd_engine_en_r <= '1';
                            state <= PORT_RUNNING;

                        elsif cmd_fre = '0' then
                            -- FRE cleared - disable FIS receive
                            fis_rx_en_r <= '0';
                            timeout_cnt <= (others => '0');
                            state <= PORT_STOPPING;
                        end if;

                        -- Handle link loss
                        if link_up = '0' then
                            det_status_r <= DET_NO_DEVICE;
                            state <= PORT_ERROR_RECOVERY;
                        end if;

                    when PORT_RUNNING =>
                        -- Normal operation
                        cmd_cr_r <= '1';
                        cmd_fr_r <= fis_rx_running;
                        cmd_engine_en_r <= '1';

                        -- Check for ST clear
                        if cmd_st = '0' then
                            -- ST cleared - need to drain commands
                            cmd_engine_en_r <= '0';
                            timeout_cnt <= (others => '0');
                            state <= PORT_STOPPING;
                        end if;

                        -- Check for error
                        if error_active = '1' then
                            state <= PORT_ERROR_RECOVERY;
                        end if;

                        -- Handle link loss
                        if link_up = '0' then
                            det_status_r <= DET_NO_DEVICE;
                            state <= PORT_ERROR_RECOVERY;
                        end if;

                        -- Handle CLO (command list override)
                        if cmd_clo = '1' then
                            clo_clear_bsy_r <= '1';
                        end if;

                    when PORT_STOPPING =>
                        -- Draining commands, waiting for CR/FR to clear
                        cmd_engine_en_r <= '0';

                        -- Check if FRE also cleared
                        if cmd_fre = '0' and fis_rx_en_r = '1' then
                            fis_rx_en_r <= '0';
                        end if;

                        -- Wait for command engine to finish
                        if cmd_engine_busy = '0' and cmd_cr_r = '1' then
                            cmd_cr_r <= '0';
                        end if;

                        -- Wait for FIS RX to finish
                        if fis_rx_running = '0' and cmd_fr_r = '1' then
                            cmd_fr_r <= '0';
                        end if;

                        -- Transition when both are confirmed idle (check actual conditions, not CR/FR bits)
                        -- CR/FR bits cleared above may not be visible until next cycle
                        if cmd_engine_busy = '0' and fis_rx_running = '0' and
                           (cmd_fr_r = '0' or fis_rx_en_r = '0') then
                            -- Both engines are truly idle
                            cmd_cr_r <= '0';  -- Ensure cleared
                            cmd_fr_r <= '0';
                            state <= PORT_IDLE;

                        -- Timeout check
                        elsif timeout_cnt >= G_TIMEOUT_VAL then
                            -- Force clear (error)
                            cmd_cr_r <= '0';
                            cmd_fr_r <= '0';
                            state <= PORT_IDLE;

                        else
                            timeout_cnt <= timeout_cnt + 1;
                        end if;

                    when PORT_ERROR_RECOVERY =>
                        -- Error recovery - wait for software to clear error
                        cmd_engine_en_r <= '0';
                        cmd_cr_r <= '0';

                        -- Software must clear ST, then set ST again
                        if cmd_st = '0' then
                            error_clear_r <= '1';
                            state <= PORT_IDLE;
                        end if;

                        -- Handle COMRESET for recovery
                        if sctl_det = SCTL_DET_INIT and sctl_det_prev /= SCTL_DET_INIT then
                            error_clear_r <= '1';
                            oob_start_r <= '1';
                            state <= PORT_LINK_BRINGUP;
                        end if;

                    when others =>
                        state <= PORT_RESET;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
