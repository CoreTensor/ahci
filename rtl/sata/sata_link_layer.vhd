-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_link_layer.vhd
-- Standard: VHDL-2008
-- SATA Link Layer: primitive handling, flow control, CRC, scrambling
-- Reference: Serial ATA Revision 3.0, Chapter 9

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity sata_link_layer is
    generic (
        G_FRAME_TIMEOUT : natural := 2**20;  -- ~10ms @ 100MHz; RX frame / TX WTRM
        G_HOLD_TIMEOUT  : natural := 2**20   -- ~10ms @ 100MHz; remote HOLD during TX
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- PHY interface
        phy_ready       : in  std_logic;
        phy_tx_data     : out std_logic_vector(31 downto 0);
        phy_tx_primitive: out std_logic;
        phy_tx_valid    : out std_logic;
        phy_tx_ready    : in  std_logic;
        phy_rx_data     : in  std_logic_vector(31 downto 0);
        phy_rx_primitive: in  std_logic;
        phy_rx_valid    : in  std_logic;

        -- Transport layer TX interface
        tx_fis_data     : in  std_logic_vector(31 downto 0);
        tx_fis_valid    : in  std_logic;
        tx_fis_first    : in  std_logic;         -- First dword of FIS
        tx_fis_last     : in  std_logic;         -- Last dword of FIS
        tx_fis_ready    : out std_logic;

        -- Transport layer RX interface
        rx_fis_data     : out std_logic_vector(31 downto 0);
        rx_fis_valid    : out std_logic;
        rx_fis_first    : out std_logic;         -- First dword of FIS
        rx_fis_last     : out std_logic;         -- Last dword of FIS
        rx_fis_ready    : in  std_logic;

        -- Power management interface (from/to microcode via CSRs)
        pm_req_type     : in  std_logic_vector(1 downto 0);  -- 01=partial, 10=slumber
        pm_req_valid    : in  std_logic;
        pm_req_ack      : out std_logic;
        pm_req_nak      : out std_logic;
        dev_pm_req_type : out std_logic_vector(1 downto 0);  -- 01=partial, 10=slumber
        dev_pm_req_valid: out std_logic;
        dev_pm_accept   : in  std_logic;
        dev_pm_reject   : in  std_logic;
        pm_active       : out std_logic;  -- '1' when in PM state
        pm_wake         : out std_logic;  -- single-cycle wake event

        -- DMA terminate notification
        dmat_received   : out std_logic;

        -- Status
        link_state      : out link_state_t;
        link_error      : out std_logic;
        crc_error       : out std_logic;
        frame_error     : out std_logic
    );
end entity sata_link_layer;

architecture rtl of sata_link_layer is

    -- Link state machine
    signal state : link_state_t := LINK_RESET;

    -- TX state
    signal tx_state : link_state_t := LINK_IDLE;

    -- CRC and scrambler
    signal tx_crc      : std_logic_vector(31 downto 0) := SATA_CRC32_INIT;
    signal tx_scrambler: std_logic_vector(15 downto 0) := SATA_SCRAMBLER_INIT;
    signal rx_crc      : std_logic_vector(31 downto 0) := SATA_CRC32_INIT;
    signal rx_scrambler: std_logic_vector(15 downto 0) := SATA_SCRAMBLER_INIT;

    -- TX data pipeline
    signal tx_data_r     : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_scrambled  : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_ready_r    : std_logic := '0';

    -- RX data pipeline
    signal rx_data_r     : std_logic_vector(31 downto 0) := (others => '0');
    signal rx_descrambled: std_logic_vector(31 downto 0) := (others => '0');
    signal rx_valid_r    : std_logic := '0';
    signal rx_first_r    : std_logic := '0';
    signal rx_last_r     : std_logic := '0';

    -- Flow control
    signal hold_req      : std_logic := '0';
    signal holda_sent    : std_logic := '0';
    signal remote_hold   : std_logic := '0';
    signal remote_holda  : std_logic := '0';

    -- Received primitive latch
    signal last_rx_prim  : std_logic_vector(31 downto 0) := (others => '0');

    -- Status registers
    signal link_error_r  : std_logic := '0';
    signal crc_error_r   : std_logic := '0';
    signal frame_error_r : std_logic := '0';

    -- TX output registers
    signal phy_tx_data_r      : std_logic_vector(31 downto 0) := (others => '0');
    signal phy_tx_primitive_r : std_logic := '0';
    signal phy_tx_valid_r     : std_logic := '0';

    -- RX output registers
    signal rx_fis_data_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal rx_fis_valid_r : std_logic := '0';
    signal rx_fis_first_r : std_logic := '0';
    signal rx_fis_last_r  : std_logic := '0';

    -- RX state tracking
    signal rx_in_frame   : std_logic := '0';
    signal rx_dword_cnt  : natural range 0 to SATA_MAX_FIS_DWORDS - 1 := 0;

    -- RX delay-by-one: buffer each dword, forward previous.
    -- Strips the CRC dword (last before EOF) from the data stream.
    signal rx_pending_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal rx_pending_valid : std_logic := '0';
    signal rx_pending_first : std_logic := '0';

    -- TX state tracking
    signal tx_in_frame   : std_logic := '0';
    signal tx_dword_cnt  : natural range 0 to SATA_MAX_FIS_DWORDS - 1 := 0;
    signal tx_crc_pending: std_logic := '0';

    -- TX dword capture: prevents pipeline bubble on first='1'
    -- first_pending: captured when first='1' seen in LINK_IDLE
    -- second_pending: captured in LINK_TX_XRDY (pipeline overshoot: sender
    --   sees old ready='1' and sends one extra beat after ready deasserts)
    signal tx_first_data    : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_first_pending : std_logic := '0';
    signal tx_second_data   : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_second_pending: std_logic := '0';
    signal tx_second_last   : std_logic := '0';

    -- DMAT received pulse
    signal dmat_received_r   : std_logic := '0';

    -- CONT TX suppression
    signal last_tx_prim_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_prim_repeat_cnt: natural range 0 to 3 := 0;
    signal cont_active_r     : std_logic := '0';
    signal cont_scrambler    : std_logic_vector(15 downto 0) := SATA_SCRAMBLER_INIT;

    -- CONT RX expansion: after receiving CONT, subsequent non-primitive
    -- dwords are scrambled fill data (not FIS data).  Must be filtered.
    signal rx_cont_active    : std_logic := '0';

    -- Timeout counter for stuck RX frame, remote HOLD, and TX WTRM
    function max_of(a, b : natural) return natural is
    begin
        if a > b then return a; else return b; end if;
    end function;
    signal timeout_cnt       : natural range 0 to max_of(G_FRAME_TIMEOUT, G_HOLD_TIMEOUT) := 0;

    -- SYNC_ESCAPE recovery
    signal sync_escape_cnt   : natural range 0 to 6 := 0;

    -- PM signals
    signal pm_req_ack_r      : std_logic := '0';
    signal pm_req_nak_r      : std_logic := '0';
    signal dev_pm_req_type_r : std_logic_vector(1 downto 0) := "00";
    signal dev_pm_req_valid_r: std_logic := '0';
    signal pm_active_r       : std_logic := '0';
    signal pm_wake_r         : std_logic := '0';
    signal pm_tx_pending     : std_logic := '0';  -- host PM request pending TX
    signal pm_tx_type        : std_logic_vector(1 downto 0) := "00";
    signal dev_pm_pending    : std_logic := '0';  -- device PM request pending response

begin

    -- Output assignments
    link_state    <= state;
    link_error    <= link_error_r;
    crc_error     <= crc_error_r;
    frame_error   <= frame_error_r;
    dmat_received <= dmat_received_r;

    tx_fis_ready <= tx_ready_r;

    phy_tx_data      <= phy_tx_data_r;
    phy_tx_primitive <= phy_tx_primitive_r;
    phy_tx_valid     <= phy_tx_valid_r;

    rx_fis_data  <= rx_fis_data_r;
    rx_fis_valid <= rx_fis_valid_r;
    rx_fis_first <= rx_fis_first_r;
    rx_fis_last  <= rx_fis_last_r;

    pm_req_ack      <= pm_req_ack_r;
    pm_req_nak      <= pm_req_nak_r;
    dev_pm_req_type <= dev_pm_req_type_r;
    dev_pm_req_valid<= dev_pm_req_valid_r;
    pm_active       <= pm_active_r;
    pm_wake         <= pm_wake_r;

    -- Main state machine
    process(clk)
        variable scrambled_data   : std_logic_vector(31 downto 0);
        variable descrambled_data : std_logic_vector(31 downto 0);
        variable tx_data_v        : std_logic_vector(31 downto 0);
        variable tx_prim_v        : std_logic;
        variable tx_valid_v       : std_logic;
        variable rx_crc_v         : std_logic_vector(31 downto 0);
        variable tx_crc_v         : std_logic_vector(31 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state            <= LINK_RESET;
                tx_state         <= LINK_IDLE;
                tx_crc           <= SATA_CRC32_INIT;
                tx_scrambler     <= SATA_SCRAMBLER_INIT;
                rx_crc           <= SATA_CRC32_INIT;
                rx_scrambler     <= SATA_SCRAMBLER_INIT;
                tx_ready_r       <= '0';
                rx_in_frame      <= '0';
                tx_in_frame      <= '0';
                hold_req         <= '0';
                holda_sent       <= '0';
                remote_hold      <= '0';
                remote_holda     <= '0';
                link_error_r     <= '0';
                crc_error_r      <= '0';
                frame_error_r    <= '0';
                phy_tx_valid_r   <= '0';
                phy_tx_primitive_r <= '0';
                rx_fis_valid_r   <= '0';
                rx_fis_first_r   <= '0';
                rx_fis_last_r    <= '0';
                rx_dword_cnt     <= 0;
                tx_dword_cnt     <= 0;
                tx_crc_pending   <= '0';
                rx_pending_valid <= '0';
                rx_pending_first <= '0';
                tx_first_pending <= '0';
                tx_second_pending <= '0';
                pm_req_ack_r     <= '0';
                pm_req_nak_r     <= '0';
                dev_pm_req_type_r  <= "00";
                dev_pm_req_valid_r <= '0';
                pm_active_r      <= '0';
                pm_wake_r        <= '0';
                pm_tx_pending    <= '0';
                pm_tx_type       <= "00";
                dev_pm_pending   <= '0';
                dmat_received_r  <= '0';
                last_tx_prim_r   <= (others => '0');
                tx_prim_repeat_cnt <= 0;
                cont_active_r    <= '0';
                cont_scrambler   <= SATA_SCRAMBLER_INIT;
                sync_escape_cnt  <= 0;
                timeout_cnt      <= 0;
                rx_cont_active   <= '0';
            elsif phy_ready = '1' then

                -- Transition from LINK_RESET to LINK_IDLE on PHY ready
                if state = LINK_RESET then
                    state <= LINK_IDLE;
                end if;

                -- Default: clear single-cycle signals
                rx_fis_valid_r  <= '0';
                rx_fis_first_r  <= '0';
                rx_fis_last_r   <= '0';
                crc_error_r     <= '0';
                frame_error_r   <= '0';
                link_error_r    <= '0';
                dmat_received_r <= '0';
                pm_req_ack_r    <= '0';
                pm_req_nak_r    <= '0';
                pm_wake_r       <= '0';

                -- Default TX output variables (state machines override)
                tx_data_v  := SATA_PRIM_SYNC;
                tx_prim_v  := '1';
                tx_valid_v := '0';

                -- Capture host PM request
                if pm_req_valid = '1' and pm_tx_pending = '0' and
                   state = LINK_IDLE and tx_state = LINK_IDLE then
                    pm_tx_pending <= '1';
                    pm_tx_type    <= pm_req_type;
                end if;

                -- Capture device PM accept/reject response
                if dev_pm_pending = '1' then
                    if dev_pm_accept = '1' then
                        dev_pm_pending <= '0';
                        dev_pm_req_valid_r <= '0';
                    elsif dev_pm_reject = '1' then
                        dev_pm_pending <= '0';
                        dev_pm_req_valid_r <= '0';
                    end if;
                end if;

                -- RX primitive processing
                if phy_rx_valid = '1' and phy_rx_primitive = '1' then
                    last_rx_prim <= phy_rx_data;
                    -- Any real primitive (except CONT itself) ends CONT fill
                    if phy_rx_data /= SATA_PRIM_CONT then
                        rx_cont_active <= '0';
                    end if;

                    case phy_rx_data is
                        when SATA_PRIM_X_RDY =>
                            -- Remote wants to transmit
                            if state = LINK_IDLE or
                               state = LINK_RX_GOOD_CRC or
                               state = LINK_RX_BAD_CRC then
                                state <= LINK_RX_WAIT;
                            elsif rx_in_frame = '1' then
                                -- Protocol error: X_RDY during active RX frame
                                rx_in_frame  <= '0';
                                link_error_r <= '1';
                                state        <= LINK_SYNC_ESCAPE;
                                sync_escape_cnt <= 0;
                            end if;

                        when SATA_PRIM_SOF =>
                            -- Start of frame
                            if state = LINK_RX_WAIT or state = LINK_RX_RDY then
                                state <= LINK_RX_SOF;
                                rx_in_frame <= '1';
                                rx_dword_cnt <= 0;
                                rx_crc <= SATA_CRC32_INIT;
                                rx_scrambler <= SATA_SCRAMBLER_INIT;
                                rx_pending_valid <= '0';
                            else
                                frame_error_r <= '1';
                            end if;

                        when SATA_PRIM_EOF =>
                            -- End of frame
                            if rx_in_frame = '1' then
                                state <= LINK_RX_EOF;
                                rx_in_frame <= '0';
                            end if;

                        when SATA_PRIM_HOLD =>
                            -- Remote is holding
                            remote_hold <= '1';

                        when SATA_PRIM_HOLDA =>
                            -- Remote acknowledged our hold
                            remote_holda <= '1';

                        when SATA_PRIM_R_RDY =>
                            -- Remote ready to receive
                            if tx_state = LINK_TX_XRDY then
                                tx_state <= LINK_TX_SOF;
                            end if;

                        when SATA_PRIM_R_OK =>
                            -- Remote accepted frame
                            if tx_state = LINK_TX_WTRM then
                                tx_state <= LINK_TX_SYNC_OUT;
                                tx_in_frame <= '0';
                            end if;

                        when SATA_PRIM_R_ERR =>
                            -- Remote rejected frame
                            if tx_state = LINK_TX_WTRM then
                                link_error_r <= '1';
                                tx_state <= LINK_IDLE;
                                tx_in_frame <= '0';
                            end if;

                        when SATA_PRIM_PMACK =>
                            -- Device accepted our PM request
                            if pm_tx_pending = '1' then
                                pm_req_ack_r  <= '1';
                                pm_tx_pending <= '0';
                                pm_active_r   <= '1';
                                if pm_tx_type = SATA_PM_TYPE_PARTIAL then
                                    state <= LINK_PM_PARTIAL;
                                else
                                    state <= LINK_PM_SLUMBER;
                                end if;
                            end if;
                            -- Device accepted our response to its PM request
                            if dev_pm_pending = '0' and dev_pm_accept = '1' then
                                pm_active_r <= '1';
                                if dev_pm_req_type_r = SATA_PM_TYPE_PARTIAL then
                                    state <= LINK_PM_PARTIAL;
                                else
                                    state <= LINK_PM_SLUMBER;
                                end if;
                            end if;

                        when SATA_PRIM_PMNAK =>
                            -- Device rejected our PM request
                            if pm_tx_pending = '1' then
                                pm_req_nak_r  <= '1';
                                pm_tx_pending <= '0';
                                state <= LINK_IDLE;
                            end if;

                        when SATA_PRIM_PMREQ_P =>
                            -- Device requests Partial power state
                            if state = LINK_IDLE and tx_state = LINK_IDLE then
                                dev_pm_req_type_r  <= SATA_PM_TYPE_PARTIAL;
                                dev_pm_req_valid_r <= '1';
                                dev_pm_pending     <= '1';
                            end if;

                        when SATA_PRIM_PMREQ_S =>
                            -- Device requests Slumber power state
                            if state = LINK_IDLE and tx_state = LINK_IDLE then
                                dev_pm_req_type_r  <= SATA_PM_TYPE_SLUMBER;
                                dev_pm_req_valid_r <= '1';
                                dev_pm_pending     <= '1';
                            end if;

                        when SATA_PRIM_DMAT =>
                            -- DMA Terminate: abort current transfer
                            dmat_received_r <= '1';
                            if tx_in_frame = '1' then
                                -- During TX: abort frame, signal error
                                link_error_r <= '1';
                                tx_in_frame  <= '0';
                                tx_state     <= LINK_IDLE;
                            end if;
                            if rx_in_frame = '1' then
                                -- During RX: abort, send R_ERR
                                rx_in_frame <= '0';
                                state       <= LINK_RX_BAD_CRC;
                            end if;

                        when SATA_PRIM_CONT =>
                            -- Continue primitive: subsequent non-primitive
                            -- dwords are scrambled fill (not FIS data)
                            rx_cont_active <= '1';

                        when SATA_PRIM_SYNC =>
                            -- Sync primitive (idle)
                            if state = LINK_TX_SYNC_OUT then
                                state <= LINK_IDLE;
                            end if;
                            -- R_OK/R_ERR persistence: stay in state until
                            -- remote acknowledges with SYNC
                            if state = LINK_RX_GOOD_CRC or
                               state = LINK_RX_BAD_CRC then
                                state <= LINK_IDLE;
                            end if;
                            remote_hold <= '0';
                            remote_holda <= '0';

                        when others =>
                            null;
                    end case;
                end if;

                -- RX data processing (non-primitive)
                -- Delay-by-one: buffer each dword, forward PREVIOUS dword.
                -- This strips the CRC dword (last before EOF) from the stream.
                rx_crc_v := rx_crc;
                if phy_rx_valid = '1' and phy_rx_primitive = '0' and
                   rx_in_frame = '1' and rx_cont_active = '0' then
                    -- Descramble incoming dword
                    descrambled_data := sata_scramble_dword(rx_scrambler, phy_rx_data);
                    rx_descrambled <= descrambled_data;
                    rx_scrambler <= sata_advance_scrambler(rx_scrambler);

                    -- Forward the PREVIOUS buffered dword (if any)
                    if rx_pending_valid = '1' then
                        rx_fis_data_r  <= rx_pending_data;
                        rx_fis_valid_r <= '1';
                        rx_fis_first_r <= rx_pending_first;
                        if rx_dword_cnt < SATA_MAX_FIS_DWORDS - 1 then
                            rx_dword_cnt <= rx_dword_cnt + 1;
                        end if;
                        -- CRC covers forwarded data dwords only (not CRC dword)
                        rx_crc_v := sata_crc32_half_hi(
                            sata_crc32_half_lo(rx_crc_v, rx_pending_data),
                            rx_pending_data);
                        rx_crc <= rx_crc_v;
                    end if;

                    -- Buffer the new dword
                    rx_pending_data  <= descrambled_data;
                    rx_pending_valid <= '1';
                    rx_pending_first <= '1' when rx_pending_valid = '0' else '0';

                    state <= LINK_RX_DATA;
                end if;

                -- RX frame completion (check CRC)
                -- rx_pending_data holds the CRC dword (last before EOF)
                -- rx_crc has CRC computed over all data dwords (excluding CRC dword)
                if state = LINK_RX_EOF then
                    if rx_pending_valid = '1' and rx_pending_data = rx_crc then
                        -- CRC good, send R_OK
                        rx_fis_last_r <= '1';
                        state <= LINK_RX_GOOD_CRC;
                    else
                        -- CRC bad, send R_ERR
                        crc_error_r <= '1';
                        state <= LINK_RX_BAD_CRC;
                    end if;
                    rx_pending_valid <= '0';
                end if;

                -- State machine: TX path (writes to tx_data_v/tx_prim_v/tx_valid_v)
                case tx_state is
                    when LINK_IDLE =>
                        tx_ready_r <= '1';
                        tx_first_pending <= '0';
                        tx_second_pending <= '0';
                        tx_data_v  := SATA_PRIM_SYNC;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';

                        -- Host PM request: send PMREQ_P or PMREQ_S
                        if pm_tx_pending = '1' then
                            tx_ready_r <= '0';
                            if pm_tx_type = SATA_PM_TYPE_PARTIAL then
                                tx_data_v := SATA_PRIM_PMREQ_P;
                            else
                                tx_data_v := SATA_PRIM_PMREQ_S;
                            end if;
                        -- Device PM response: send PMACK or PMNAK
                        elsif dev_pm_accept = '1' then
                            tx_data_v := SATA_PRIM_PMACK;
                        elsif dev_pm_reject = '1' then
                            tx_data_v := SATA_PRIM_PMNAK;
                        -- Check if transport layer wants to transmit
                        elsif tx_fis_valid = '1' and tx_fis_first = '1' then
                            tx_ready_r <= '0';
                            tx_first_data <= tx_fis_data;  -- capture dword 0
                            tx_first_pending <= '1';
                            tx_state <= LINK_TX_XRDY;
                            tx_crc <= SATA_CRC32_INIT;
                            tx_scrambler <= SATA_SCRAMBLER_INIT;
                            tx_dword_cnt <= 0;
                        end if;

                    when LINK_TX_XRDY =>
                        -- Send X_RDY, wait for R_RDY
                        tx_data_v  := SATA_PRIM_X_RDY;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';
                        -- Capture pipeline overshoot: sender saw old ready='1'
                        -- and sent one extra dword after we deasserted ready
                        if tx_fis_valid = '1' and tx_second_pending = '0' then
                            tx_second_data    <= tx_fis_data;
                            tx_second_last    <= tx_fis_last;
                            tx_second_pending <= '1';
                        end if;

                    when LINK_TX_SOF =>
                        -- Send SOF
                        tx_data_v  := SATA_PRIM_SOF;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';
                        tx_in_frame <= '1';
                        tx_state <= LINK_TX_DATA;

                    when LINK_TX_DATA =>
                        -- Send FIS data
                        -- Single-cycle CRC via variable for correct back-to-back
                        tx_crc_v := tx_crc;
                        if remote_hold = '1' then
                            -- Remote is holding, send HOLDA
                            tx_data_v  := SATA_PRIM_HOLDA;
                            tx_prim_v  := '1';
                            tx_valid_v := '1';
                            tx_state <= LINK_TX_HOLD_DATA;
                        elsif tx_first_pending = '1' and phy_tx_ready = '1' then
                            -- Process captured first dword
                            tx_crc_v := sata_crc32_half_hi(
                                sata_crc32_half_lo(tx_crc_v, tx_first_data),
                                tx_first_data);
                            tx_crc <= tx_crc_v;

                            scrambled_data := sata_scramble_dword(tx_scrambler, tx_first_data);
                            tx_data_v  := scrambled_data;
                            tx_prim_v  := '0';
                            tx_valid_v := '1';

                            tx_scrambler <= sata_advance_scrambler(tx_scrambler);
                            tx_dword_cnt <= tx_dword_cnt + 1;
                            tx_first_pending <= '0';
                            -- Don't re-enable ready yet if we have second pending
                            if tx_second_pending = '0' then
                                tx_ready_r <= '1';
                            end if;
                        elsif tx_second_pending = '1' and phy_tx_ready = '1' then
                            -- Process pipeline overshoot dword
                            tx_crc_v := sata_crc32_half_hi(
                                sata_crc32_half_lo(tx_crc_v, tx_second_data),
                                tx_second_data);
                            tx_crc <= tx_crc_v;

                            scrambled_data := sata_scramble_dword(tx_scrambler, tx_second_data);
                            tx_data_v  := scrambled_data;
                            tx_prim_v  := '0';
                            tx_valid_v := '1';

                            tx_scrambler <= sata_advance_scrambler(tx_scrambler);
                            tx_dword_cnt <= tx_dword_cnt + 1;
                            tx_second_pending <= '0';
                            if tx_second_last = '1' then
                                tx_ready_r <= '0';
                                tx_crc_pending <= '1';
                                tx_state <= LINK_TX_EOF;
                            else
                                tx_ready_r <= '1';
                            end if;
                        elsif tx_fis_valid = '1' and phy_tx_ready = '1' then
                            -- Single-cycle CRC update
                            tx_crc_v := sata_crc32_half_hi(
                                sata_crc32_half_lo(tx_crc_v, tx_fis_data),
                                tx_fis_data);
                            tx_crc <= tx_crc_v;

                            -- Scramble and send data
                            scrambled_data := sata_scramble_dword(tx_scrambler, tx_fis_data);
                            tx_data_v  := scrambled_data;
                            tx_prim_v  := '0';
                            tx_valid_v := '1';

                            -- Advance scrambler
                            tx_scrambler <= sata_advance_scrambler(tx_scrambler);
                            tx_dword_cnt <= tx_dword_cnt + 1;
                            tx_ready_r <= '1';

                            if tx_fis_last = '1' then
                                tx_ready_r <= '0';
                                tx_crc_pending <= '1';
                                tx_state <= LINK_TX_EOF;
                            end if;
                        else
                            -- No data yet: send HOLD, stay in LINK_TX_DATA.
                            -- Keep ready='1' — the in-flight dword arrives
                            -- next cycle and gets processed normally.
                            tx_data_v  := SATA_PRIM_HOLD;
                            tx_prim_v  := '1';
                            tx_valid_v := '1';
                        end if;

                    when LINK_TX_HOLD_DATA =>
                        -- Remote holding, wait for release
                        tx_data_v  := SATA_PRIM_HOLDA;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';

                        if remote_hold = '0' then
                            tx_state <= LINK_TX_DATA;
                        end if;

                    when LINK_TX_EOF =>
                        if tx_crc_pending = '1' then
                            -- tx_crc has correct final value (updated via
                            -- variable in LINK_TX_DATA, committed to signal)
                            scrambled_data := sata_scramble_dword(tx_scrambler, tx_crc);
                            tx_data_v  := scrambled_data;
                            tx_prim_v  := '0';
                            tx_valid_v := '1';
                            tx_crc_pending <= '0';
                        else
                            -- Send EOF
                            tx_data_v  := SATA_PRIM_EOF;
                            tx_prim_v  := '1';
                            tx_valid_v := '1';
                            tx_state <= LINK_TX_WTRM;
                        end if;

                    when LINK_TX_WTRM =>
                        -- Send WTRM, wait for R_OK or R_ERR
                        tx_data_v  := SATA_PRIM_WTRM;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';

                    when LINK_TX_SYNC_OUT =>
                        -- Frame accepted, return to idle
                        tx_data_v  := SATA_PRIM_SYNC;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';
                        tx_state <= LINK_IDLE;

                    when others =>
                        -- Reset TX state machine to clean state
                        tx_state <= LINK_IDLE;
                        tx_in_frame <= '0';
                        tx_crc_pending <= '0';
                        tx_crc <= SATA_CRC32_INIT;
                        tx_scrambler <= SATA_SCRAMBLER_INIT;
                end case;

                -- State machine: RX primitive responses (overrides TX vars)
                case state is
                    when LINK_RX_WAIT =>
                        -- Send R_RDY
                        tx_data_v  := SATA_PRIM_R_RDY;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';
                        state <= LINK_RX_RDY;

                    when LINK_RX_RDY =>
                        -- Continue sending R_RDY until SOF
                        tx_data_v  := SATA_PRIM_R_RDY;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';

                    when LINK_RX_GOOD_CRC =>
                        -- Send R_OK until remote sends SYNC
                        tx_data_v  := SATA_PRIM_R_OK;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';

                    when LINK_RX_BAD_CRC =>
                        -- Send R_ERR until remote sends SYNC
                        tx_data_v  := SATA_PRIM_R_ERR;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';

                    when LINK_RX_DATA =>
                        -- During data reception, respond to HOLD with HOLDA
                        if remote_hold = '1' then
                            tx_data_v  := SATA_PRIM_HOLDA;
                        else
                            tx_data_v  := SATA_PRIM_R_IP;
                        end if;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';

                    when LINK_PM_PARTIAL | LINK_PM_SLUMBER =>
                        -- In PM state, suppress TX (send nothing or SYNC)
                        tx_data_v  := SATA_PRIM_SYNC;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';

                    when LINK_SYNC_ESCAPE =>
                        -- Send SYNC primitives to recover from protocol error
                        tx_data_v  := SATA_PRIM_SYNC;
                        tx_prim_v  := '1';
                        tx_valid_v := '1';
                        if sync_escape_cnt >= 5 then
                            sync_escape_cnt <= 0;
                            state <= LINK_IDLE;
                        else
                            sync_escape_cnt <= sync_escape_cnt + 1;
                        end if;

                    when others =>
                        null;
                end case;

                -- CONT TX suppression: if same primitive sent 2+ consecutive
                -- cycles, replace with CONT + scrambled data per SATA spec.
                -- Disabled during SYNC_ESCAPE (must send raw SYNC primitives).
                -- Operates on tx_data_v/tx_prim_v (variable, immediate)
                if tx_prim_v = '1' and tx_valid_v = '1' and
                   state /= LINK_SYNC_ESCAPE then
                    if tx_data_v = last_tx_prim_r then
                        if tx_prim_repeat_cnt >= 2 then
                            if cont_active_r = '0' then
                                -- First suppression: send CONT primitive
                                tx_data_v := SATA_PRIM_CONT;
                                tx_prim_v := '1';
                                cont_active_r <= '1';
                                cont_scrambler <= SATA_SCRAMBLER_INIT;
                            else
                                -- Subsequent: send scrambled data
                                tx_data_v := sata_scramble_dword(
                                    cont_scrambler, (others => '0'));
                                tx_prim_v := '0';
                                cont_scrambler <= sata_advance_scrambler(
                                    cont_scrambler);
                            end if;
                        else
                            tx_prim_repeat_cnt <= tx_prim_repeat_cnt + 1;
                            cont_active_r <= '0';
                        end if;
                    else
                        last_tx_prim_r <= tx_data_v;
                        tx_prim_repeat_cnt <= 0;
                        cont_active_r <= '0';
                    end if;
                else
                    -- Non-primitive TX (data): reset repeat tracking
                    last_tx_prim_r <= (others => '0');
                    tx_prim_repeat_cnt <= 0;
                    cont_active_r <= '0';
                end if;

                -- Commit TX output from variables
                phy_tx_data_r      <= tx_data_v;
                phy_tx_primitive_r <= tx_prim_v;
                phy_tx_valid_r     <= tx_valid_v;

                -- Timeout management: detects stuck RX/TX states
                -- Default: count up while in a timed state
                if state = LINK_RX_DATA and rx_in_frame = '1' then
                    -- RX frame timeout: reset on each valid dword
                    if phy_rx_valid = '1' and phy_rx_primitive = '0' then
                        timeout_cnt <= 0;
                    elsif timeout_cnt >= G_FRAME_TIMEOUT then
                        link_error_r <= '1';
                        rx_in_frame  <= '0';
                        state        <= LINK_SYNC_ESCAPE;
                        sync_escape_cnt <= 0;
                        timeout_cnt  <= 0;
                    else
                        timeout_cnt <= timeout_cnt + 1;
                    end if;
                elsif tx_state = LINK_TX_HOLD_DATA then
                    -- TX HOLD timeout: remote HOLD stuck
                    if timeout_cnt >= G_HOLD_TIMEOUT then
                        link_error_r <= '1';
                        tx_in_frame  <= '0';
                        tx_state     <= LINK_IDLE;
                        state        <= LINK_SYNC_ESCAPE;
                        sync_escape_cnt <= 0;
                        timeout_cnt  <= 0;
                    else
                        timeout_cnt <= timeout_cnt + 1;
                    end if;
                elsif tx_state = LINK_TX_WTRM then
                    -- TX WTRM timeout: no R_OK/R_ERR after frame
                    if timeout_cnt >= G_FRAME_TIMEOUT then
                        link_error_r <= '1';
                        tx_in_frame  <= '0';
                        tx_state     <= LINK_IDLE;
                        state        <= LINK_SYNC_ESCAPE;
                        sync_escape_cnt <= 0;
                        timeout_cnt  <= 0;
                    else
                        timeout_cnt <= timeout_cnt + 1;
                    end if;
                else
                    timeout_cnt <= 0;
                end if;

                -- PM wake detection: COMWAKE from PHY or any activity exits PM state
                if (state = LINK_PM_PARTIAL or state = LINK_PM_SLUMBER) then
                    -- Wake on COMWAKE (phy_ready stays '1' during transition)
                    -- or on any non-SYNC primitive (link partner waking)
                    if phy_rx_valid = '1' and phy_rx_primitive = '1' and
                       phy_rx_data /= SATA_PRIM_SYNC then
                        state       <= LINK_IDLE;
                        pm_active_r <= '0';
                        pm_wake_r   <= '1';
                    end if;
                end if;

            else
                -- PHY not ready
                -- If we were in PM state, signal wake
                if pm_active_r = '1' then
                    pm_wake_r   <= '1';
                    pm_active_r <= '0';
                end if;
                state <= LINK_RESET;
                tx_state <= LINK_IDLE;
                phy_tx_valid_r <= '0';
            end if;
        end if;
    end process;

end architecture rtl;
