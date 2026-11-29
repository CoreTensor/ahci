-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_dma_prdt.vhd
-- Standard: VHDL-2008
-- PRDT scatter-gather DMA engine
-- Handles 4KB boundary splits, partial beats
-- Batch-prefetches up to 8 PRDT entries per DMA request

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_pkg.all;
use work.axi_dma_pkg.all;
use work.safe_numeric_pkg.all;

entity ahci_dma_prdt is
    generic (
        -- Max PRDT entries per prefetch batch (1 beat = 1 entry = 16 bytes)
        G_PREFETCH_ENTRIES : positive range 1 to 15 := 8
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Control interface
        prdt_start      : in  std_logic;
        prdt_base       : in  std_logic_vector(63 downto 0);  -- PRDT base address
        prdt_count      : in  std_logic_vector(15 downto 0);  -- Number of PRDT entries
        prdt_direction  : in  std_logic;                       -- 0=read (dev->mem), 1=write (mem->dev)
        prdt_done       : out std_logic;
        prdt_error      : out std_logic;
        prdt_bytes_xfrd : out std_logic_vector(31 downto 0);  -- Total bytes transferred (for PRDBC)
        prdt_dps_pulse  : out std_logic;                      -- Pulse when PRDT I-bit entry completes

        -- DMA request interface (to arbiter)
        dma_req         : out std_logic;
        dma_addr        : out std_logic_vector(63 downto 0);
        dma_len         : out std_logic_vector(8 downto 0);   -- Length in beats (128-bit)
        dma_is_write    : out std_logic;                       -- 1=write to memory
        dma_wr_strb     : out std_logic_vector(15 downto 0);  -- WSTRB for partial last beat
        dma_grant       : in  std_logic;

        -- DMA data interface (for reads from memory to device)
        dma_rd_data     : in  std_logic_vector(127 downto 0);
        dma_rd_valid    : in  std_logic;
        dma_rd_last     : in  std_logic;
        dma_rd_ready    : out std_logic;

        -- DMA data interface (for writes to memory from device)
        dma_wr_data     : out std_logic_vector(127 downto 0);
        dma_wr_valid    : out std_logic;
        dma_wr_last     : out std_logic;
        dma_wr_ready    : in  std_logic;

        -- DMA read response error (from arbiter)
        dma_rd_rresp_err : in  std_logic;

        -- DMA write response (from arbiter)
        dma_wr_bresp_valid : in  std_logic;
        dma_wr_bresp_err   : in  std_logic;

        -- SATA data interface (to/from device)
        sata_data_out   : out std_logic_vector(127 downto 0);
        sata_data_valid : out std_logic;
        sata_data_last  : out std_logic;
        sata_data_ready : in  std_logic;

        sata_data_in    : in  std_logic_vector(127 downto 0);
        sata_data_in_valid : in  std_logic;
        sata_data_in_last  : in  std_logic;
        sata_data_in_ready : out std_logic
    );
end entity ahci_dma_prdt;

architecture rtl of ahci_dma_prdt is

    -- State machine
    type prdt_state_t is (
        PRDT_IDLE,
        PRDT_PREFETCH_REQ,
        PRDT_PREFETCH_WAIT,
        PRDT_CACHE_READ,      -- 1-cycle BRAM read latency
        PRDT_VALIDATE,
        PRDT_XFER_REQ,
        PRDT_XFER_READ,
        PRDT_XFER_WRITE,
        PRDT_WR_RESP,
        PRDT_ENTRY_DONE,
        PRDT_COMPLETE,
        PRDT_ST_ERROR
    );
    signal state : prdt_state_t := PRDT_IDLE;

    -- PRDT entry cache (batch-prefetched entries)
    type prdt_cache_t is array (0 to G_PREFETCH_ENTRIES-1) of std_logic_vector(127 downto 0);
    signal prdt_cache     : prdt_cache_t := (others => (others => '0'));
    signal cache_count    : unsigned(3 downto 0) := (others => '0');  -- entries in cache
    signal cache_idx      : unsigned(3 downto 0) := (others => '0');  -- current entry within cache
    signal cache_beat     : unsigned(3 downto 0) := (others => '0');  -- DMA beat counter during prefetch

    -- Registered read from prdt_cache (enables BRAM inference for large G_PREFETCH_ENTRIES)
    signal cache_rd_data  : std_logic_vector(127 downto 0) := (others => '0');

    -- PRDT iteration
    signal entry_idx      : unsigned(15 downto 0) := (others => '0');  -- global entry index
    signal entry_addr     : std_logic_vector(63 downto 0) := (others => '0');

    -- Current transfer parameters
    signal xfer_addr      : std_logic_vector(63 downto 0) := (others => '0');
    signal xfer_remaining : unsigned(21 downto 0) := (others => '0');
    signal xfer_chunk_len : unsigned(21 downto 0) := (others => '0');

    -- Byte counter
    signal bytes_transferred : unsigned(31 downto 0) := (others => '0');

    -- 4KB boundary handling
    constant PAGE_SIZE    : unsigned(21 downto 0) := to_unsigned(4096, 22);
    signal bytes_to_boundary : unsigned(21 downto 0) := (others => '0');

    -- PRDT I-bit (interrupt on completion of this entry)
    signal prdt_i_bit_r   : std_logic := '0';
    signal prdt_dps_pulse_r : std_logic := '0';

    -- Last beat accounting for current chunk
    signal last_beat_bytes : unsigned(4 downto 0) := to_unsigned(16, 5);
    signal last_beat_strb  : std_logic_vector(15 downto 0) := (others => '1');

    -- Track whether current chunk is last in entry (for WR_RESP -> next state)
    signal wr_chunk_is_last : std_logic := '0';

    -- Total PRDT count latched at start
    signal total_count    : unsigned(15 downto 0) := (others => '0');

    -- Output registers
    signal prdt_done_r    : std_logic := '0';
    signal prdt_error_r   : std_logic := '0';
    signal dma_req_r      : std_logic := '0';
    signal dma_addr_r     : std_logic_vector(63 downto 0) := (others => '0');
    signal dma_len_r      : std_logic_vector(8 downto 0) := (others => '0');
    signal dma_wr_strb_r  : std_logic_vector(15 downto 0) := (others => '1');
    signal dma_is_write_r : std_logic := '0';

    -- Data path registers
    signal dma_rd_ready_r : std_logic := '0';
    signal dma_wr_valid_r : std_logic := '0';
    signal dma_wr_data_r  : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_wr_last_r  : std_logic := '0';
    signal sata_data_out_r: std_logic_vector(127 downto 0) := (others => '0');
    signal sata_data_valid_r : std_logic := '0';
    signal sata_data_last_r  : std_logic := '0';
    signal sata_data_in_ready_r : std_logic := '0';

    -- How many entries to fetch in the next prefetch batch
    function prefetch_batch_size(
        remaining : unsigned(15 downto 0);
        max_batch : positive
    ) return unsigned is
        variable result : unsigned(15 downto 0);
    begin
        if remaining > to_unsigned(max_batch, 16) then
            result := to_unsigned(max_batch, 16);
        else
            result := remaining;
        end if;
        return result;
    end function;

begin

    -- Output assignments
    prdt_done       <= prdt_done_r;
    prdt_error      <= prdt_error_r;
    prdt_bytes_xfrd <= std_logic_vector(bytes_transferred);
    prdt_dps_pulse  <= prdt_dps_pulse_r;
    dma_req         <= dma_req_r;
    dma_addr        <= dma_addr_r;
    dma_len         <= dma_len_r;
    dma_is_write    <= dma_is_write_r;
    dma_wr_strb     <= dma_wr_strb_r;

    dma_rd_ready    <= dma_rd_ready_r;
    dma_wr_data     <= dma_wr_data_r;
    dma_wr_valid    <= dma_wr_valid_r;
    dma_wr_last     <= dma_wr_last_r;

    sata_data_out   <= sata_data_out_r;
    sata_data_valid <= sata_data_valid_r;
    sata_data_last  <= sata_data_last_r;
    sata_data_in_ready <= sata_data_in_ready_r;

    -- Calculate bytes to next 4KB boundary
    bytes_to_boundary <= PAGE_SIZE - resize(unsigned(xfer_addr(11 downto 0)), 22);

    -- Synchronous read from prdt_cache
    p_cache_rd : process(clk)
    begin
        if rising_edge(clk) then
            cache_rd_data <= prdt_cache(safe_to_nat(cache_idx));
        end if;
    end process;

    -- State machine
    process(clk)
        variable chunk_size  : unsigned(21 downto 0);
        variable chunk_beats : unsigned(8 downto 0);
        variable remainder   : unsigned(3 downto 0);
        variable batch_n     : unsigned(15 downto 0);
        variable dbc_val     : unsigned(21 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state              <= PRDT_IDLE;
                prdt_done_r        <= '0';
                prdt_error_r       <= '0';
                dma_req_r          <= '0';
                entry_idx          <= (others => '0');
                bytes_transferred  <= (others => '0');
                prdt_i_bit_r       <= '0';
                prdt_dps_pulse_r   <= '0';
                dma_rd_ready_r     <= '0';
                dma_wr_valid_r     <= '0';
                sata_data_valid_r  <= '0';
                sata_data_in_ready_r <= '0';
                total_count        <= (others => '0');
                cache_count        <= (others => '0');
                cache_idx          <= (others => '0');
                cache_beat         <= (others => '0');
            else
                -- Default: clear single-cycle signals
                prdt_done_r <= '0';
                prdt_error_r <= '0';
                prdt_dps_pulse_r <= '0';
                dma_wr_valid_r <= '0';
                dma_wr_last_r <= '0';
                sata_data_last_r <= '0';

                case state is
                    when PRDT_IDLE =>
                        dma_req_r <= '0';
                        if prdt_start = '1' then
                            entry_idx <= (others => '0');
                            bytes_transferred <= (others => '0');
                            total_count <= unsigned(prdt_count);

                            if unsigned(prdt_count) = 0 then
                                -- No PRDT entries
                                prdt_done_r <= '1';
                            else
                                -- Calculate first PRDT entry address
                                entry_addr <= std_logic_vector(unsigned(prdt_base));
                                state <= PRDT_PREFETCH_REQ;
                            end if;
                        end if;

                    when PRDT_PREFETCH_REQ =>
                        -- Calculate how many entries to fetch in this batch
                        batch_n := prefetch_batch_size(
                            total_count - entry_idx, G_PREFETCH_ENTRIES);

                        -- Request batch fetch (1 beat = 1 entry = 16 bytes)
                        dma_addr_r <= entry_addr;
                        dma_len_r <= std_logic_vector(resize(batch_n, 9));
                        dma_is_write_r <= '0';
                        dma_wr_strb_r <= (others => '1');
                        dma_req_r <= '1';
                        cache_count <= resize(batch_n, 4);
                        cache_beat <= (others => '0');

                        if dma_grant = '1' then
                            dma_req_r <= '0';
                            state <= PRDT_PREFETCH_WAIT;
                        end if;

                    when PRDT_PREFETCH_WAIT =>
                        -- Receive prefetched PRDT entries into cache
                        dma_rd_ready_r <= '1';

                        if dma_rd_valid = '1' then
                            if dma_rd_rresp_err = '1' then
                                dma_rd_ready_r <= '0';
                                state <= PRDT_ST_ERROR;
                            else
                                prdt_cache(safe_to_nat(cache_beat)) <= dma_rd_data;
                                cache_beat <= cache_beat + 1;

                                if dma_rd_last = '1' then
                                    dma_rd_ready_r <= '0';
                                    cache_idx <= (others => '0');
                                    -- Go to CACHE_READ for 1-cycle BRAM latency
                                    state <= PRDT_CACHE_READ;
                                end if;
                            end if;
                        end if;

                    when PRDT_CACHE_READ =>
                        -- 1-cycle BRAM read latency: cache_rd_data loads
                        -- from prdt_cache(cache_idx) via the sync read above
                        state <= PRDT_VALIDATE;

                    when PRDT_VALIDATE =>
                        -- Validate PRDT entry fields from registered cache read
                        dbc_val := unsigned(cache_rd_data(117 downto 96));

                        -- Check DBC: AHCI spec requires even byte count (bit 0 = 1)
                        -- DBC=0 means 1 byte, which is invalid (must be >= 2 bytes, even)
                        -- DBC field 21:0 zero-based; max valid = 0x3FFFFF (4MB-1)
                        if dbc_val(0) = '0' then
                            -- DBC bit 0 = 0 means odd byte count (zero-based: 0→1B, 2→3B)
                            -- AHCI spec: byte count must be even. Error.
                            state <= PRDT_ST_ERROR;
                        else
                            -- Valid entry: setup transfer parameters
                            xfer_addr <= cache_rd_data(63 downto 1) & '0';  -- DBA (word aligned)
                            xfer_remaining <= dbc_val + 1;  -- DBC is zero-based

                            -- Extract I-bit (interrupt on completion)
                            prdt_i_bit_r <= cache_rd_data(127);

                            state <= PRDT_XFER_REQ;
                        end if;

                    when PRDT_XFER_REQ =>
                        -- Calculate chunk size (limited by 4KB boundary)
                        if xfer_remaining > bytes_to_boundary then
                            chunk_size := bytes_to_boundary;
                        else
                            chunk_size := xfer_remaining;
                        end if;
                        xfer_chunk_len <= chunk_size;

                        -- Convert bytes to beats: ceil(bytes / 16)
                        chunk_beats := resize(bytes_to_beats(chunk_size), 9);
                        remainder := chunk_size(3 downto 0);

                        -- Compute last-beat bytes/strb for this chunk
                        -- compute_wstrb(0) returns xFFFF (full beat)
                        last_beat_strb  <= compute_wstrb(resize(remainder, 16));
                        dma_wr_strb_r   <= compute_wstrb(resize(remainder, 16));
                        if remainder = 0 then
                            last_beat_bytes <= to_unsigned(16, 5);
                        else
                            last_beat_bytes <= resize(remainder, 5);
                        end if;

                        -- Request DMA transfer
                        -- prdt_direction: 0=read cmd (dev->mem), 1=write cmd (mem->dev)
                        -- DMA is_write is inverted: dev->mem needs DMA write, mem->dev needs DMA read
                        dma_addr_r <= xfer_addr;
                        dma_len_r <= std_logic_vector(chunk_beats);
                        dma_is_write_r <= not prdt_direction;
                        dma_req_r <= '1';

                        if dma_grant = '1' then
                            dma_req_r <= '0';
                            if prdt_direction = '0' then
                                state <= PRDT_XFER_WRITE;  -- dev->mem: SATA data_in -> DMA write
                            else
                                state <= PRDT_XFER_READ;   -- mem->dev: DMA read -> SATA data_out
                            end if;
                        end if;

                    when PRDT_XFER_READ =>
                        -- Read from memory, send to SATA device
                        dma_rd_ready_r <= sata_data_ready;

                        if dma_rd_valid = '1' and dma_rd_rresp_err = '1' then
                            dma_rd_ready_r <= '0';
                            state <= PRDT_ST_ERROR;
                        elsif dma_rd_valid = '1' and dma_rd_ready_r = '1' then
                            sata_data_out_r <= dma_rd_data;
                            sata_data_valid_r <= '1';

                            -- Update counters (handle partial last beat)
                            if dma_rd_last = '1' then
                                bytes_transferred <= bytes_transferred + resize(last_beat_bytes, 32);
                            else
                                bytes_transferred <= bytes_transferred + AXI_BEAT_BYTES;
                            end if;

                            if dma_rd_last = '1' then
                                xfer_remaining <= xfer_remaining - xfer_chunk_len;
                                xfer_addr <= std_logic_vector(unsigned(xfer_addr) + resize(xfer_chunk_len, 64));
                                dma_rd_ready_r <= '0';
                                sata_data_valid_r <= '0';

                                if xfer_remaining <= xfer_chunk_len then
                                    sata_data_last_r <= '1';
                                    state <= PRDT_ENTRY_DONE;
                                else
                                    state <= PRDT_XFER_REQ;  -- Next chunk
                                end if;
                            end if;
                        else
                            sata_data_valid_r <= '0';
                        end if;

                    when PRDT_XFER_WRITE =>
                        -- Read from SATA device, write to memory
                        sata_data_in_ready_r <= dma_wr_ready;

                        if sata_data_in_valid = '1' and sata_data_in_ready_r = '1' then
                            dma_wr_data_r <= sata_data_in;
                            dma_wr_valid_r <= '1';

                            -- Update counters (handle partial last beat)
                            if sata_data_in_last = '1' then
                                bytes_transferred <= bytes_transferred + resize(last_beat_bytes, 32);
                            else
                                bytes_transferred <= bytes_transferred + AXI_BEAT_BYTES;
                            end if;

                            if sata_data_in_last = '1' then
                                xfer_remaining <= xfer_remaining - xfer_chunk_len;
                                xfer_addr <= std_logic_vector(unsigned(xfer_addr) + resize(xfer_chunk_len, 64));
                                sata_data_in_ready_r <= '0';
                                dma_wr_last_r <= '1';

                                -- Record whether this is the last chunk
                                if xfer_remaining <= xfer_chunk_len then
                                    wr_chunk_is_last <= '1';
                                else
                                    wr_chunk_is_last <= '0';
                                end if;
                                state <= PRDT_WR_RESP;
                            end if;
                        end if;

                    when PRDT_WR_RESP =>
                        -- Wait for write response from arbiter
                        if dma_wr_bresp_valid = '1' then
                            if dma_wr_bresp_err = '1' then
                                state <= PRDT_ST_ERROR;
                            elsif wr_chunk_is_last = '1' then
                                state <= PRDT_ENTRY_DONE;
                            else
                                state <= PRDT_XFER_REQ;  -- Next chunk
                            end if;
                        end if;

                    when PRDT_ENTRY_DONE =>
                        -- PRDT entry complete, pulse DPS if I-bit set
                        if prdt_i_bit_r = '1' then
                            prdt_dps_pulse_r <= '1';
                        end if;

                        -- Advance global entry index
                        entry_idx <= entry_idx + 1;

                        if entry_idx + 1 >= total_count then
                            -- All entries processed
                            state <= PRDT_COMPLETE;
                        elsif cache_idx + 1 < cache_count then
                            -- More entries in cache: advance and read next
                            cache_idx <= cache_idx + 1;
                            state <= PRDT_CACHE_READ;
                        else
                            -- Cache exhausted: prefetch next batch
                            entry_addr <= std_logic_vector(
                                unsigned(entry_addr) +
                                shift_left(resize(cache_count, 64), 4));
                            state <= PRDT_PREFETCH_REQ;
                        end if;

                    when PRDT_COMPLETE =>
                        prdt_done_r <= '1';
                        state <= PRDT_IDLE;

                    when PRDT_ST_ERROR =>
                        prdt_error_r <= '1';
                        state <= PRDT_IDLE;

                    when others =>
                        state <= PRDT_IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
