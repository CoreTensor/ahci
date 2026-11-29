-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- sata_phy_if.vhd
-- Standard: VHDL-2008
-- PHY wrapper providing dword-level interface to SATA link layer
-- Handles OOB sequencing, primitive detection, and elastic buffering

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.sata_pkg.all;

entity sata_phy_if is
    generic (
        G_ELASTIC_BUF_DEPTH     : natural := 16;     -- Elastic buffer depth (dwords)
        -- OOB timing generics (default to sata_pkg sim-scale values)
        -- Hardware note: real SATA OOB bursts are ~106.7ns (COMRESET) or
        -- ~55ns (COMWAKE).  Scale these for target clock frequency.
        G_OOB_COMRESET_BURST    : natural := OOB_COMRESET_BURST_CYCLES;
        G_OOB_COMRESET_GAP      : natural := OOB_COMRESET_GAP_CYCLES;
        G_OOB_COMRESET_COUNT    : natural := OOB_COMRESET_COUNT;
        G_OOB_COMWAKE_BURST     : natural := OOB_COMWAKE_BURST_CYCLES;
        G_OOB_COMWAKE_GAP       : natural := OOB_COMWAKE_GAP_CYCLES;
        G_OOB_COMWAKE_COUNT     : natural := OOB_COMWAKE_COUNT;
        G_OOB_TIMEOUT           : natural := 200;
        G_ALIGN_INSERT_INTERVAL : natural := 255
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Control interface
        phy_reset       : in  std_logic;         -- Reset PHY and restart OOB
        phy_enable      : in  std_logic;         -- Enable PHY

        -- Status
        phy_ready       : out std_logic;         -- PHY operational
        link_up         : out std_logic;         -- Link established
        oob_complete    : out std_logic;         -- OOB sequence complete
        speed_neg       : out std_logic_vector(1 downto 0);  -- Negotiated speed

        -- OOB status
        oob_state       : out oob_state_t;       -- Current OOB state
        oob_error       : out std_logic;         -- OOB error occurred

        -- TX interface (to PHY)
        tx_data         : in  std_logic_vector(31 downto 0);
        tx_primitive    : in  std_logic;         -- TX data is a primitive
        tx_valid        : in  std_logic;
        tx_ready        : out std_logic;

        -- RX interface (from PHY)
        rx_data         : out std_logic_vector(31 downto 0);
        rx_primitive    : out std_logic;         -- RX data is a primitive
        rx_valid        : out std_logic;
        rx_align        : out std_logic;         -- ALIGN primitive received

        -- External PHY interface (directly to transceiver or mock)
        ext_tx_data     : out std_logic_vector(31 downto 0);
        ext_tx_charisk  : out std_logic_vector(3 downto 0);
        ext_tx_valid    : out std_logic;

        ext_rx_data     : in  std_logic_vector(31 downto 0);
        ext_rx_charisk  : in  std_logic_vector(3 downto 0);
        ext_rx_valid    : in  std_logic;

        -- OOB signals (directly to transceiver)
        oob_tx_comreset : out std_logic;
        oob_tx_comwake  : out std_logic;
        oob_rx_cominit  : in  std_logic;
        oob_rx_comwake  : in  std_logic
    );
end entity sata_phy_if;

architecture rtl of sata_phy_if is

    -- OOB state machine
    signal oob_state_r : oob_state_t := OOB_IDLE;

    -- OOB timing counters
    signal oob_burst_cnt   : natural range 0 to 15 := 0;
    signal oob_gap_cnt     : natural range 0 to 15 := 0;
    signal oob_pair_cnt    : natural range 0 to 7 := 0;
    signal oob_wait_cnt    : natural range 0 to 255 := 0;
    signal align_rx_cnt    : natural range 0 to 15 := 0;
    signal align_tx_cnt    : natural range 0 to 15 := 0;

    -- Status registers
    signal phy_ready_r     : std_logic := '0';
    signal link_up_r       : std_logic := '0';
    signal oob_complete_r  : std_logic := '0';
    signal oob_error_r     : std_logic := '0';
    signal speed_neg_r     : std_logic_vector(1 downto 0) := SATA_SPEED_GEN1;  -- Gen1 default

    -- OOB output registers
    signal oob_tx_comreset_r : std_logic := '0';
    signal oob_tx_comwake_r  : std_logic := '0';

    -- TX path
    signal tx_ready_r      : std_logic := '0';
    signal align_insert    : std_logic := '0';
    signal align_insert_cnt: natural range 0 to G_ALIGN_INSERT_INTERVAL := 0;

    -- RX path
    signal rx_data_r       : std_logic_vector(31 downto 0) := (others => '0');
    signal rx_valid_r      : std_logic := '0';
    signal rx_primitive_r  : std_logic := '0';
    signal rx_align_r      : std_logic := '0';

    -- Async FIFO for RX clock domain crossing
    -- Write side: data from ext_rx_* (potentially async PHY RX clock domain)
    -- Read side: system clk domain
    -- Data format: 36 bits = ext_rx_data(31:0) & ext_rx_charisk(3:0)
    constant FIFO_DATA_WIDTH : natural := 36;
    signal fifo_wr_data  : std_logic_vector(FIFO_DATA_WIDTH - 1 downto 0);
    signal fifo_wr_en    : std_logic;
    signal fifo_wr_full  : std_logic;
    signal fifo_rd_data  : std_logic_vector(FIFO_DATA_WIDTH - 1 downto 0);
    signal fifo_rd_en    : std_logic;
    signal fifo_rd_empty : std_logic;

    -- CDC synchronizers for OOB signals (standard 2FF synchronizer)
    signal oob_cominit_sync : std_logic_vector(1 downto 0) := (others => '0');
    signal oob_comwake_sync : std_logic_vector(1 downto 0) := (others => '0');
    signal oob_cominit_s    : std_logic := '0';  -- Synchronized COMINIT
    signal oob_comwake_s    : std_logic := '0';  -- Synchronized COMWAKE

    -- Synthesis attributes for synchronizer registers
    attribute ASYNC_REG : string;
    attribute ASYNC_REG of oob_cominit_sync : signal is "TRUE";
    attribute ASYNC_REG of oob_comwake_sync : signal is "TRUE";

begin

    -- Output assignments
    phy_ready    <= phy_ready_r;
    link_up      <= link_up_r;
    oob_complete <= oob_complete_r;
    oob_state    <= oob_state_r;
    oob_error    <= oob_error_r;
    speed_neg    <= speed_neg_r;

    oob_tx_comreset <= oob_tx_comreset_r;
    oob_tx_comwake  <= oob_tx_comwake_r;

    tx_ready     <= tx_ready_r;

    -- 2FF CDC synchronizers for OOB input signals
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                oob_cominit_sync <= (others => '0');
                oob_comwake_sync <= (others => '0');
                oob_cominit_s    <= '0';
                oob_comwake_s    <= '0';
            else
                -- Shift in new samples (standard 2FF CDC)
                oob_cominit_sync <= oob_cominit_sync(0) & oob_rx_cominit;
                oob_comwake_sync <= oob_comwake_sync(0) & oob_rx_comwake;
                -- Synchronized outputs (after 2 FFs)
                oob_cominit_s <= oob_cominit_sync(1);
                oob_comwake_s <= oob_comwake_sync(1);
            end if;
        end if;
    end process;
    rx_data      <= rx_data_r;
    rx_valid     <= rx_valid_r;
    rx_primitive <= rx_primitive_r;
    rx_align     <= rx_align_r;

    -- OOB and PHY control state machine
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                oob_state_r      <= OOB_IDLE;
                oob_burst_cnt    <= 0;
                oob_gap_cnt      <= 0;
                oob_pair_cnt     <= 0;
                oob_wait_cnt     <= 0;
                align_rx_cnt     <= 0;
                align_tx_cnt     <= 0;
                phy_ready_r      <= '0';
                link_up_r        <= '0';
                oob_complete_r   <= '0';
                oob_error_r      <= '0';
                oob_tx_comreset_r<= '0';
                oob_tx_comwake_r <= '0';
                tx_ready_r       <= '0';
            elsif phy_enable = '1' then
                case oob_state_r is
                    when OOB_IDLE =>
                        if phy_reset = '1' then
                            oob_state_r <= OOB_COMRESET_SEND;
                            oob_burst_cnt <= G_OOB_COMRESET_BURST;
                            oob_pair_cnt  <= G_OOB_COMRESET_COUNT;
                        end if;

                    when OOB_COMRESET_SEND =>
                        -- Send COMRESET bursts
                        oob_tx_comreset_r <= '1';
                        if oob_burst_cnt > 0 then
                            oob_burst_cnt <= oob_burst_cnt - 1;
                        else
                            oob_tx_comreset_r <= '0';
                            if oob_pair_cnt > 0 then
                                oob_gap_cnt  <= G_OOB_COMRESET_GAP;
                                oob_pair_cnt <= oob_pair_cnt - 1;
                                oob_state_r  <= OOB_WAIT_COMINIT;
                            else
                                oob_wait_cnt <= G_OOB_TIMEOUT;
                                oob_state_r  <= OOB_WAIT_COMINIT;
                            end if;
                        end if;

                    when OOB_WAIT_COMINIT =>
                        oob_tx_comreset_r <= '0';
                        -- Wait for gap or device COMINIT (use synchronized signal)
                        if oob_cominit_s = '1' then
                            oob_state_r <= OOB_COMINIT_RECV;
                        elsif oob_gap_cnt > 0 then
                            oob_gap_cnt <= oob_gap_cnt - 1;
                        elsif oob_pair_cnt > 0 then
                            oob_burst_cnt <= G_OOB_COMRESET_BURST;
                            oob_state_r <= OOB_COMRESET_SEND;
                        elsif oob_wait_cnt > 0 then
                            oob_wait_cnt <= oob_wait_cnt - 1;
                        else
                            -- Timeout - no device
                            oob_error_r <= '1';
                            oob_state_r <= OOB_IDLE;
                        end if;

                    when OOB_COMINIT_RECV =>
                        -- Device responded with COMINIT, now send COMWAKE
                        oob_burst_cnt <= G_OOB_COMWAKE_BURST;
                        oob_pair_cnt  <= G_OOB_COMWAKE_COUNT;
                        oob_state_r   <= OOB_COMWAKE_SEND;

                    when OOB_COMWAKE_SEND =>
                        oob_tx_comwake_r <= '1';
                        if oob_burst_cnt > 0 then
                            oob_burst_cnt <= oob_burst_cnt - 1;
                        else
                            oob_tx_comwake_r <= '0';
                            if oob_pair_cnt > 0 then
                                oob_gap_cnt  <= G_OOB_COMWAKE_GAP;
                                oob_pair_cnt <= oob_pair_cnt - 1;
                                oob_state_r  <= OOB_WAIT_COMWAKE_RECV;
                            else
                                oob_wait_cnt <= G_OOB_TIMEOUT;
                                oob_state_r  <= OOB_WAIT_COMWAKE_RECV;
                            end if;
                        end if;

                    when OOB_WAIT_COMWAKE_RECV =>
                        oob_tx_comwake_r <= '0';
                        -- Use synchronized signal for COMWAKE detection
                        if oob_comwake_s = '1' then
                            oob_state_r <= OOB_COMWAKE_RECV;
                        elsif oob_gap_cnt > 0 then
                            oob_gap_cnt <= oob_gap_cnt - 1;
                        elsif oob_pair_cnt > 0 then
                            oob_burst_cnt <= G_OOB_COMWAKE_BURST;
                            oob_state_r <= OOB_COMWAKE_SEND;
                        elsif oob_wait_cnt > 0 then
                            oob_wait_cnt <= oob_wait_cnt - 1;
                        else
                            oob_error_r <= '1';
                            oob_state_r <= OOB_IDLE;
                        end if;

                    when OOB_COMWAKE_RECV =>
                        -- Device responded with COMWAKE, start calibration
                        align_rx_cnt <= 0;
                        oob_state_r  <= OOB_CALIBRATE;

                    when OOB_CALIBRATE =>
                        -- Wait for calibration, then send ALIGNs
                        align_tx_cnt <= OOB_ALIGN_TX_COUNT;
                        oob_state_r  <= OOB_ALIGN_SEND;

                    when OOB_ALIGN_SEND =>
                        -- Send ALIGN primitives, wait for device ALIGNs
                        if ext_rx_valid = '1' and ext_rx_data = SATA_PRIM_ALIGN then
                            align_rx_cnt <= align_rx_cnt + 1;
                            if align_rx_cnt >= OOB_ALIGN_RX_MIN then
                                -- Received enough ALIGNs, link is up
                                oob_complete_r <= '1';
                                phy_ready_r    <= '1';
                                link_up_r      <= '1';
                                tx_ready_r     <= '1';
                                oob_state_r    <= work.sata_pkg.OOB_COMPLETE;
                            end if;
                        end if;

                    when work.sata_pkg.OOB_COMPLETE =>
                        -- OOB done, normal operation
                        -- Monitor for COMRESET request (hot unplug, etc.)
                        if phy_reset = '1' then
                            phy_ready_r    <= '0';
                            link_up_r      <= '0';
                            oob_complete_r <= '0';
                            tx_ready_r     <= '0';
                            oob_state_r    <= OOB_COMRESET_SEND;
                            oob_burst_cnt  <= G_OOB_COMRESET_BURST;
                            oob_pair_cnt   <= G_OOB_COMRESET_COUNT;
                        end if;

                    when others =>
                        oob_state_r <= OOB_IDLE;

                end case;
            end if;
        end if;
    end process;

    -- TX path: handle ALIGN insertion and primitive encoding
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                ext_tx_valid  <= '0';
                ext_tx_data   <= (others => '0');
                ext_tx_charisk<= (others => '0');
                align_insert  <= '0';
                align_insert_cnt <= 0;
            elsif phy_ready_r = '1' then
                -- Normal TX operation
                if align_insert_cnt >= G_ALIGN_INSERT_INTERVAL then
                    -- Insert ALIGN primitive
                    ext_tx_data    <= SATA_PRIM_ALIGN;
                    ext_tx_charisk <= SATA_CHARISK_PRIMITIVE;
                    ext_tx_valid   <= '1';
                    align_insert_cnt <= 0;
                    align_insert <= '1';
                elsif tx_valid = '1' then
                    ext_tx_data    <= tx_data;
                    ext_tx_charisk <= SATA_CHARISK_PRIMITIVE when tx_primitive = '1' else SATA_CHARISK_DATA;
                    ext_tx_valid   <= '1';
                    align_insert_cnt <= align_insert_cnt + 1;
                    align_insert <= '0';
                else
                    -- Idle: send SYNC or ALIGN
                    ext_tx_data    <= SATA_PRIM_SYNC;
                    ext_tx_charisk <= SATA_CHARISK_PRIMITIVE;
                    ext_tx_valid   <= '1';
                    align_insert   <= '0';
                end if;
            elsif oob_state_r = OOB_ALIGN_SEND then
                -- During OOB, send ALIGNs
                ext_tx_data    <= SATA_PRIM_ALIGN;
                ext_tx_charisk <= SATA_CHARISK_PRIMITIVE;
                ext_tx_valid   <= '1';
            else
                ext_tx_valid <= '0';
            end if;
        end if;
    end process;

    -- Async FIFO for RX CDC (PHY RX clock -> system clock)
    -- When PHY is synchronous, both clocks are the same (works as pass-through FIFO)
    -- When PHY has recovered clock, connect wr_clk to PHY RX clock
    fifo_wr_data <= ext_rx_data & ext_rx_charisk;
    fifo_wr_en   <= ext_rx_valid and not fifo_wr_full;

    u_rx_fifo : entity work.sata_async_fifo
        generic map (
            G_DATA_WIDTH => FIFO_DATA_WIDTH,
            G_DEPTH_LOG2 => 4  -- 16 entries
        )
        port map (
            -- Write side: PHY RX domain (currently using clk; change to phy_rx_clk for async)
            wr_clk   => clk,
            wr_rst   => rst,
            wr_en    => fifo_wr_en,
            wr_data  => fifo_wr_data,
            wr_full  => fifo_wr_full,
            -- Read side: system clock domain
            rd_clk   => clk,
            rd_rst   => rst,
            rd_en    => fifo_rd_en,
            rd_data  => fifo_rd_data,
            rd_empty => fifo_rd_empty
        );

    -- Read from FIFO when not empty and PHY ready
    fifo_rd_en <= not fifo_rd_empty and phy_ready_r;

    -- RX path: detect primitives and filter ALIGNs (reads from async FIFO)
    process(clk)
        variable fifo_rx_data    : std_logic_vector(31 downto 0);
        variable fifo_rx_charisk : std_logic_vector(3 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rx_data_r      <= (others => '0');
                rx_valid_r     <= '0';
                rx_primitive_r <= '0';
                rx_align_r     <= '0';
            else
                -- Default: clear single-cycle align signal
                rx_align_r <= '0';

            if phy_ready_r = '1' and fifo_rd_en = '1' then
                fifo_rx_data    := fifo_rd_data(35 downto 4);
                fifo_rx_charisk := fifo_rd_data(3 downto 0);
                rx_data_r <= fifo_rx_data;

                -- Check if received data is a primitive (K-character in first byte)
                if fifo_rx_charisk(0) = '1' then
                    rx_primitive_r <= '1';

                    -- Filter out ALIGNs (don't pass to link layer, just signal)
                    if fifo_rx_data = SATA_PRIM_ALIGN then
                        rx_valid_r <= '0';
                        rx_align_r <= '1';
                    else
                        rx_valid_r <= '1';
                    end if;
                else
                    rx_primitive_r <= '0';
                    rx_valid_r     <= '1';
                end if;
            else
                rx_valid_r <= '0';
            end if;
            end if; -- rst
        end if;
    end process;

end architecture rtl;
