-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_fpga_oob_resp.vhd
-- Standard: VHDL-2008
-- Synthesizable OOB responder for ECP5 FPGA testing
-- Detects COMRESET -> pulses COMINIT, detects COMWAKE -> pulses COMWAKE
-- After OOB done: drives ALIGN primitives on rx_data
-- Uses sata_pkg OOB constants (burst=8/4 cycles, count=6 pairs)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity sata_fpga_oob_resp is
    generic (
        G_OOB_RESPONSE_DELAY : natural := 4;
        G_ALIGN_COUNT        : natural := OOB_ALIGN_TX_COUNT
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- OOB sideband (directly from host sata_phy_if)
        oob_tx_comreset : in  std_logic;
        oob_tx_comwake  : in  std_logic;
        oob_rx_cominit  : out std_logic;
        oob_rx_comwake  : out std_logic;

        -- ext_rx output (device -> host PHY ext_rx port)
        ext_rx_data     : out std_logic_vector(31 downto 0);
        ext_rx_charisk  : out std_logic_vector(3 downto 0);
        ext_rx_valid    : out std_logic;

        -- Status
        oob_done        : out std_logic
    );
end entity sata_fpga_oob_resp;

architecture rtl of sata_fpga_oob_resp is

    type state_t is (
        ST_IDLE,
        ST_COMRESET_WAIT,
        ST_COMINIT_SEND,
        ST_COMWAKE_WAIT,
        ST_COMWAKE_SEND,
        ST_CALIBRATE,
        ST_ALIGN_SEND,
        ST_READY
    );
    signal state : state_t := ST_IDLE;

    signal delay_cnt : natural range 0 to 255 := 0;
    signal align_cnt : natural range 0 to 255 := 0;
    signal align_interval : natural range 0 to 255 := 0;
    signal pulse_cnt : natural range 0 to 31 := 0;

    signal cominit_r : std_logic := '0';
    signal comwake_r : std_logic := '0';
    signal oob_done_r : std_logic := '0';

    -- Hold OOB pulses long enough for host 2FF synchronizer + FSM to catch them
    constant OOB_PULSE_WIDTH : natural := 16;

begin

    oob_rx_cominit <= cominit_r;
    oob_rx_comwake <= comwake_r;
    oob_done       <= oob_done_r;

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state       <= ST_IDLE;
                delay_cnt   <= 0;
                align_cnt   <= 0;
                align_interval <= 0;
                cominit_r   <= '0';
                comwake_r   <= '0';
                oob_done_r  <= '0';
                ext_rx_data    <= (others => '0');
                ext_rx_charisk <= (others => '0');
                ext_rx_valid   <= '0';
            else
                -- Defaults
                cominit_r   <= '0';
                comwake_r   <= '0';
                ext_rx_valid <= '0';

                case state is
                    when ST_IDLE =>
                        oob_done_r <= '0';
                        if oob_tx_comreset = '1' then
                            delay_cnt <= G_OOB_RESPONSE_DELAY;
                            state <= ST_COMRESET_WAIT;
                        end if;

                    when ST_COMRESET_WAIT =>
                        if delay_cnt > 0 then
                            delay_cnt <= delay_cnt - 1;
                        else
                            pulse_cnt <= 0;
                            state <= ST_COMINIT_SEND;
                        end if;

                    when ST_COMINIT_SEND =>
                        cominit_r <= '1';
                        if pulse_cnt < OOB_PULSE_WIDTH then
                            pulse_cnt <= pulse_cnt + 1;
                        else
                            pulse_cnt <= 0;
                            delay_cnt <= G_OOB_RESPONSE_DELAY;
                            state <= ST_COMWAKE_WAIT;
                        end if;

                    when ST_COMWAKE_WAIT =>
                        if oob_tx_comwake = '1' then
                            delay_cnt <= G_OOB_RESPONSE_DELAY;
                            state <= ST_COMWAKE_SEND;
                        elsif delay_cnt > 0 then
                            delay_cnt <= delay_cnt - 1;
                        end if;

                    when ST_COMWAKE_SEND =>
                        if delay_cnt > 0 then
                            delay_cnt <= delay_cnt - 1;
                        else
                            comwake_r <= '1';
                            if pulse_cnt < OOB_PULSE_WIDTH then
                                pulse_cnt <= pulse_cnt + 1;
                            else
                                pulse_cnt <= 0;
                                state <= ST_CALIBRATE;
                            end if;
                        end if;

                    when ST_CALIBRATE =>
                        align_cnt <= G_ALIGN_COUNT;
                        state <= ST_ALIGN_SEND;

                    when ST_ALIGN_SEND =>
                        if align_cnt > 0 then
                            ext_rx_data    <= SATA_PRIM_ALIGN;
                            ext_rx_charisk <= SATA_CHARISK_PRIMITIVE;
                            ext_rx_valid   <= '1';
                            align_cnt      <= align_cnt - 1;
                        else
                            -- Send initial SYNC, transition to ready
                            ext_rx_data    <= SATA_PRIM_SYNC;
                            ext_rx_charisk <= SATA_CHARISK_PRIMITIVE;
                            ext_rx_valid   <= '1';
                            oob_done_r     <= '1';
                            align_interval <= 0;
                            state          <= ST_READY;
                        end if;

                    when ST_READY =>
                        -- Send SYNC continuously (device idle), with periodic ALIGN
                        if align_interval >= 255 then
                            ext_rx_data    <= SATA_PRIM_ALIGN;
                            ext_rx_charisk <= SATA_CHARISK_PRIMITIVE;
                            ext_rx_valid   <= '1';
                            align_interval <= 0;
                        else
                            ext_rx_data    <= SATA_PRIM_SYNC;
                            ext_rx_charisk <= SATA_CHARISK_PRIMITIVE;
                            ext_rx_valid   <= '1';
                            align_interval <= align_interval + 1;
                        end if;

                        -- Handle re-COMRESET
                        if oob_tx_comreset = '1' then
                            oob_done_r <= '0';
                            delay_cnt <= G_OOB_RESPONSE_DELAY;
                            state <= ST_COMRESET_WAIT;
                        end if;

                    when others =>
                        state <= ST_IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
