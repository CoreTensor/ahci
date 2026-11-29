-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- mock_sata_phy.vhd
-- Standard: VHDL-2008
-- Simulation PHY for SATA link layer testing
-- Provides OOB response, primitive detection, and dword-level interface

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity mock_sata_phy is
    generic (
        -- Timing parameters (cycles)
        G_OOB_RESPONSE_DELAY : natural := 4;    -- Cycles before responding to OOB
        G_ALIGN_COUNT        : natural := 8;    -- ALIGNs to send during calibration
        G_ERROR_INJECT_RATE  : natural := 0     -- 0=no errors, N=1-in-N error rate
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- PHY control
        phy_reset       : in  std_logic;        -- Reset PHY (trigger COMRESET response)
        phy_enable      : in  std_logic;        -- Enable PHY operation

        -- OOB signaling interface (directly from link layer)
        oob_tx_comreset : in  std_logic;        -- Host sending COMRESET
        oob_tx_comwake  : in  std_logic;        -- Host sending COMWAKE
        oob_rx_cominit  : out std_logic;        -- Device COMINIT detected
        oob_rx_comwake  : out std_logic;        -- Device COMWAKE detected

        -- Transmit interface (link layer to device)
        tx_data         : in  std_logic_vector(31 downto 0);
        tx_charisk      : in  std_logic_vector(3 downto 0);  -- K-character flags
        tx_valid        : in  std_logic;
        tx_ready        : out std_logic;

        -- Receive interface (device to link layer)
        rx_data         : out std_logic_vector(31 downto 0);
        rx_charisk      : out std_logic_vector(3 downto 0);
        rx_valid        : out std_logic;
        rx_primitive    : out std_logic;        -- Received data is a primitive

        -- Status
        phy_ready       : out std_logic;        -- PHY is ready for data
        link_up         : out std_logic;        -- Link established

        -- Connection to mock device
        dev_tx_data     : out std_logic_vector(31 downto 0);
        dev_tx_valid    : out std_logic;
        dev_rx_data     : in  std_logic_vector(31 downto 0);
        dev_rx_valid    : in  std_logic;
        dev_rx_primitive: in  std_logic
    );
end entity mock_sata_phy;

architecture sim of mock_sata_phy is

    -- OOB state machine
    type oob_state_t is (
        OOB_IDLE,
        OOB_WAIT_COMRESET,
        OOB_COMRESET_DETECT,
        OOB_COMINIT_SEND,
        OOB_WAIT_COMWAKE,
        OOB_COMWAKE_SEND,
        OOB_CALIBRATE,
        OOB_ALIGN_SEND,
        OOB_READY
    );
    signal oob_state : oob_state_t := OOB_IDLE;

    -- Counters
    signal oob_delay_cnt  : natural := 0;
    signal align_cnt      : natural := 0;
    signal align_interval : natural := 0;

    -- Registered outputs
    signal oob_rx_cominit_r : std_logic := '0';
    signal oob_rx_comwake_r : std_logic := '0';
    signal phy_ready_r      : std_logic := '0';
    signal link_up_r        : std_logic := '0';

    -- RX data from device or internal
    signal rx_data_r        : std_logic_vector(31 downto 0) := (others => '0');
    signal rx_valid_r       : std_logic := '0';
    signal rx_charisk_r     : std_logic_vector(3 downto 0) := (others => '0');
    signal rx_primitive_r   : std_logic := '0';

    -- Internal primitive insertion
    signal insert_align     : std_logic := '0';

    -- Error injection counter
    signal error_cnt        : natural := 0;

begin

    -- Output assignments
    oob_rx_cominit <= oob_rx_cominit_r;
    oob_rx_comwake <= oob_rx_comwake_r;
    phy_ready      <= phy_ready_r;
    link_up        <= link_up_r;
    tx_ready       <= phy_ready_r;  -- Can accept TX when PHY ready

    rx_data        <= rx_data_r;
    rx_charisk     <= rx_charisk_r;
    rx_valid       <= rx_valid_r;
    rx_primitive   <= rx_primitive_r;

    -- Forward TX to device
    dev_tx_data  <= tx_data;
    dev_tx_valid <= tx_valid and phy_ready_r;

    -- OOB State Machine
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or phy_reset = '1' then
                oob_state       <= OOB_IDLE;
                oob_delay_cnt   <= 0;
                align_cnt       <= 0;
                align_interval  <= 0;
                oob_rx_cominit_r<= '0';
                oob_rx_comwake_r<= '0';
                phy_ready_r     <= '0';
                link_up_r       <= '0';
                rx_valid_r      <= '0';
                rx_primitive_r  <= '0';
                insert_align    <= '0';
            elsif phy_enable = '1' then

                -- Default: clear single-cycle signals
                oob_rx_cominit_r <= '0';
                oob_rx_comwake_r <= '0';
                rx_valid_r       <= '0';
                rx_primitive_r   <= '0';
                insert_align     <= '0';

                case oob_state is
                    when OOB_IDLE =>
                        -- Wait for host COMRESET
                        if oob_tx_comreset = '1' then
                            oob_delay_cnt <= G_OOB_RESPONSE_DELAY;
                            oob_state <= OOB_COMRESET_DETECT;
                        end if;

                    when OOB_COMRESET_DETECT =>
                        -- Delay before responding with COMINIT
                        if oob_delay_cnt > 0 then
                            oob_delay_cnt <= oob_delay_cnt - 1;
                        else
                            oob_state <= OOB_COMINIT_SEND;
                        end if;

                    when OOB_COMINIT_SEND =>
                        -- Send COMINIT response
                        oob_rx_cominit_r <= '1';
                        oob_delay_cnt <= G_OOB_RESPONSE_DELAY;
                        oob_state <= OOB_WAIT_COMWAKE;

                    when OOB_WAIT_COMWAKE =>
                        -- Wait for host COMWAKE
                        if oob_tx_comwake = '1' then
                            oob_delay_cnt <= G_OOB_RESPONSE_DELAY;
                            oob_state <= OOB_COMWAKE_SEND;
                        elsif oob_delay_cnt > 0 then
                            oob_delay_cnt <= oob_delay_cnt - 1;
                        end if;

                    when OOB_COMWAKE_SEND =>
                        -- Send COMWAKE response
                        if oob_delay_cnt > 0 then
                            oob_delay_cnt <= oob_delay_cnt - 1;
                        else
                            oob_rx_comwake_r <= '1';
                            oob_state <= OOB_CALIBRATE;
                        end if;

                    when OOB_CALIBRATE =>
                        -- Brief calibration period before sending ALIGNs
                        oob_delay_cnt <= G_OOB_RESPONSE_DELAY;
                        align_cnt <= G_ALIGN_COUNT;
                        oob_state <= OOB_ALIGN_SEND;

                    when OOB_ALIGN_SEND =>
                        -- Send ALIGN primitives
                        if align_cnt > 0 then
                            rx_data_r     <= SATA_PRIM_ALIGN;
                            rx_charisk_r  <= "0001";  -- First byte is K-character
                            rx_valid_r    <= '1';
                            rx_primitive_r<= '1';
                            align_cnt     <= align_cnt - 1;
                        else
                            -- Send SYNC to indicate ready
                            rx_data_r     <= SATA_PRIM_SYNC;
                            rx_charisk_r  <= "0001";
                            rx_valid_r    <= '1';
                            rx_primitive_r<= '1';
                            phy_ready_r   <= '1';
                            link_up_r     <= '1';
                            oob_state     <= OOB_READY;
                        end if;

                    when OOB_READY =>
                        -- Normal operation - forward device data
                        if dev_rx_valid = '1' then
                            rx_data_r     <= dev_rx_data;
                            rx_charisk_r  <= "0001" when dev_rx_primitive = '1' else "0000";
                            rx_valid_r    <= '1';
                            rx_primitive_r<= dev_rx_primitive;
                        end if;

                        -- Periodic ALIGN insertion (every 256 dwords)
                        if align_interval >= 255 then
                            align_interval <= 0;
                            insert_align   <= '1';
                            -- Insert ALIGN instead of device data
                            rx_data_r     <= SATA_PRIM_ALIGN;
                            rx_charisk_r  <= "0001";
                            rx_valid_r    <= '1';
                            rx_primitive_r<= '1';
                        else
                            align_interval <= align_interval + 1;
                        end if;

                        -- Handle new COMRESET (link reset)
                        if oob_tx_comreset = '1' then
                            phy_ready_r <= '0';
                            link_up_r   <= '0';
                            oob_state   <= OOB_COMRESET_DETECT;
                            oob_delay_cnt <= G_OOB_RESPONSE_DELAY;
                        end if;

                    when others =>
                        oob_state <= OOB_IDLE;

                end case;
            end if;
        end if;
    end process;

    -- Error injection process (optional)
    gen_error_inject: if G_ERROR_INJECT_RATE > 0 generate
        process(clk)
        begin
            if rising_edge(clk) then
                if rst = '1' then
                    error_cnt <= 0;
                elsif rx_valid_r = '1' and rx_primitive_r = '0' then
                    if error_cnt >= G_ERROR_INJECT_RATE - 1 then
                        error_cnt <= 0;
                        -- Inject CRC error by flipping a bit
                        rx_data_r(0) <= not rx_data_r(0);
                    else
                        error_cnt <= error_cnt + 1;
                    end if;
                end if;
            end if;
        end process;
    end generate;

end architecture sim;
