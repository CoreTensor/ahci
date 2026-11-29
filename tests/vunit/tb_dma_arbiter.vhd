-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_dma_arbiter.vhd
-- Standard: VHDL-2008
-- Testbench for generic dma_arbiter: 2R+2W, fixed priority

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi_dma_pkg.all;
use work.axi4_pkg.all;

entity tb_dma_arbiter is
end entity tb_dma_arbiter;

architecture sim of tb_dma_arbiter is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Channel record signals (named, assembled into arrays below)
    signal cmd_rd_req        : dma_rd_req_t := DMA_RD_REQ_INIT;
    signal cmd_rd_resp       : dma_rd_resp_t;
    signal cmd_rd_data_ready : std_logic := '1';

    signal fis_wr_req   : dma_wr_req_t := DMA_WR_REQ_INIT;
    signal fis_wr_data  : dma_wr_data_t := DMA_WR_DATA_INIT;
    signal fis_wr_resp  : dma_wr_resp_t;

    signal prdt_rd_req        : dma_rd_req_t := DMA_RD_REQ_INIT;
    signal prdt_rd_resp       : dma_rd_resp_t;
    signal prdt_rd_data_ready : std_logic := '1';

    signal prdt_wr_req   : dma_wr_req_t := DMA_WR_REQ_INIT;
    signal prdt_wr_data  : dma_wr_data_t := DMA_WR_DATA_INIT;
    signal prdt_wr_resp  : dma_wr_resp_t;

    -- Array signals for generic arbiter
    signal rd_req_a   : dma_rd_req_array_t(0 to 1)  := (others => DMA_RD_REQ_INIT);
    signal rd_resp_a  : dma_rd_resp_array_t(0 to 1);
    signal rd_rdy_a   : std_logic_vector(0 to 1)     := (others => '1');
    signal wr_req_a   : dma_wr_req_array_t(0 to 1)   := (others => DMA_WR_REQ_INIT);
    signal wr_data_a  : dma_wr_data_array_t(0 to 1)  := (others => DMA_WR_DATA_INIT);
    signal wr_resp_a  : dma_wr_resp_array_t(0 to 1);

    -- AXI4 record signals
    signal m_axi_out : axi4_m2s_t;
    signal m_axi_in  : axi4_s2m_t := AXI4_S2M_INIT;

    signal axi_error : std_logic;

    -- Test control
    signal test_done : boolean := false;

    -- AXI slave tracking
    signal axi_ar_accepted : natural := 0;
    signal axi_r_beats     : natural := 0;
    signal axi_aw_accepted : natural := 0;
    signal axi_w_beats     : natural := 0;
    signal axi_b_sent      : natural := 0;
    signal counter_rst      : std_logic := '0';

    -- Captured burst info
    signal last_ar_addr : std_logic_vector(63 downto 0) := (others => '0');
    signal last_ar_len  : std_logic_vector(7 downto 0) := (others => '0');
    signal last_aw_addr : std_logic_vector(63 downto 0) := (others => '0');
    signal last_aw_len  : std_logic_vector(7 downto 0) := (others => '0');

    -- Captured WSTRB from last write beat
    signal last_w_strb  : std_logic_vector(15 downto 0) := (others => '0');

    -- BRESP injection control
    signal inject_bresp_err : std_logic := '0';

    -- RRESP injection control
    signal inject_rresp_err : std_logic := '0';

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- Named -> array assembly
    rd_req_a(0)  <= cmd_rd_req;
    rd_req_a(1)  <= prdt_rd_req;
    cmd_rd_resp  <= rd_resp_a(0);
    prdt_rd_resp <= rd_resp_a(1);
    rd_rdy_a     <= (cmd_rd_data_ready, prdt_rd_data_ready);

    wr_req_a(0)  <= fis_wr_req;
    wr_req_a(1)  <= prdt_wr_req;
    wr_data_a(0) <= fis_wr_data;
    wr_data_a(1) <= prdt_wr_data;
    fis_wr_resp  <= wr_resp_a(0);
    prdt_wr_resp <= wr_resp_a(1);

    -- DUT
    u_dut : entity work.dma_arbiter
        generic map (
            G_NUM_RD_CH   => 2,
            G_NUM_WR_CH   => 2,
            G_ROUND_ROBIN => false
        )
        port map (
            clk           => clk,
            rst           => rst,
            rd_req        => rd_req_a,
            rd_resp       => rd_resp_a,
            rd_data_ready => rd_rdy_a,
            wr_req        => wr_req_a,
            wr_data       => wr_data_a,
            wr_resp       => wr_resp_a,
            m_axi_out     => m_axi_out,
            m_axi_in      => m_axi_in,
            axi_error     => axi_error
        );

    -----------------------------------------------------------------
    -- AXI slave model (single process to avoid multi-driver on record)
    -----------------------------------------------------------------
    axi_slave : process(clk)
        variable burst_cnt : natural := 0;
        variable burst_len : natural := 0;
        variable bvalid_pending : boolean := false;
    begin
        if rising_edge(clk) then
            if rst = '1' or counter_rst = '1' then
                m_axi_in.arready <= '0';
                m_axi_in.rvalid  <= '0';
                m_axi_in.rlast   <= '0';
                m_axi_in.awready <= '0';
                m_axi_in.wready  <= '0';
                m_axi_in.bvalid  <= '0';
                burst_cnt := 0;
                burst_len := 0;
                bvalid_pending := false;
                if counter_rst = '1' then
                    axi_ar_accepted <= 0;
                    axi_r_beats <= 0;
                    axi_aw_accepted <= 0;
                    axi_w_beats <= 0;
                    axi_b_sent <= 0;
                end if;
            else
                -- AR channel
                if m_axi_out.arvalid = '1' and m_axi_in.arready = '0' and m_axi_in.rvalid = '0' then
                    m_axi_in.arready <= '1';
                    last_ar_addr <= m_axi_out.araddr;
                    last_ar_len  <= m_axi_out.arlen;
                    burst_len := to_integer(unsigned(m_axi_out.arlen)) + 1;
                    burst_cnt := 0;
                    axi_ar_accepted <= axi_ar_accepted + 1;
                else
                    m_axi_in.arready <= '0';
                end if;

                -- R channel
                if burst_len > 0 and m_axi_in.rvalid = '0' then
                    m_axi_in.rvalid <= '1';
                    m_axi_in.rdata  <= std_logic_vector(to_unsigned(burst_cnt + 16#D000#, 128));
                    if inject_rresp_err = '1' then
                        m_axi_in.rresp <= "10";
                    else
                        m_axi_in.rresp <= "00";
                    end if;
                    burst_cnt := burst_cnt + 1;
                    if burst_cnt = burst_len then
                        m_axi_in.rlast <= '1';
                    end if;
                elsif m_axi_in.rvalid = '1' and m_axi_out.rready = '1' then
                    axi_r_beats <= axi_r_beats + 1;
                    if m_axi_in.rlast = '1' then
                        m_axi_in.rvalid <= '0';
                        m_axi_in.rlast  <= '0';
                        burst_len := 0;
                    else
                        m_axi_in.rdata <= std_logic_vector(to_unsigned(burst_cnt + 16#D000#, 128));
                        burst_cnt := burst_cnt + 1;
                        if burst_cnt = burst_len then
                            m_axi_in.rlast <= '1';
                        end if;
                    end if;
                end if;

                -- AW channel
                if m_axi_out.awvalid = '1' and m_axi_in.awready = '0' then
                    m_axi_in.awready <= '1';
                    last_aw_addr <= m_axi_out.awaddr;
                    last_aw_len  <= m_axi_out.awlen;
                    axi_aw_accepted <= axi_aw_accepted + 1;
                else
                    m_axi_in.awready <= '0';
                end if;

                -- W channel
                m_axi_in.wready <= '0';
                if m_axi_out.wvalid = '1' then
                    m_axi_in.wready <= '1';
                end if;
                if m_axi_out.wvalid = '1' and m_axi_in.wready = '1' then
                    axi_w_beats <= axi_w_beats + 1;
                    last_w_strb <= m_axi_out.wstrb;
                end if;
                if m_axi_out.wlast = '1' and m_axi_out.wvalid = '1' then
                    bvalid_pending := true;
                end if;

                -- B channel (decoupled from wready/wlast timing)
                if bvalid_pending and m_axi_in.bvalid = '0' then
                    m_axi_in.bvalid <= '1';
                    if inject_bresp_err = '1' then
                        m_axi_in.bresp <= "10";
                    else
                        m_axi_in.bresp <= "00";
                    end if;
                    bvalid_pending := false;
                elsif m_axi_in.bvalid = '1' and m_axi_out.bready = '1' then
                    m_axi_in.bvalid <= '0';
                    m_axi_in.bresp <= "00";
                    axi_b_sent <= axi_b_sent + 1;
                end if;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------
    -- Test process
    -----------------------------------------------------------------
    main : process
    begin
        report "DMA Arbiter Testbench Starting";

        rst <= '1';
        wait for CLK_PERIOD * 5;
        rst <= '0';
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------
        -- Test 1: CMD fetch read (1 beat)
        -----------------------------------------------------------------
        report "Test 1: CMD fetch read - 1 beat";
        cmd_rd_req.addr  <= x"0000000000001000";
        cmd_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        cmd_rd_req.valid <= '1';
        cmd_rd_data_ready <= '1';
        wait for CLK_PERIOD;
        cmd_rd_req.valid <= '0';

        for timeout in 0 to 50 loop
            exit when cmd_rd_resp.data_last = '1' and cmd_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        assert cmd_rd_resp.data_valid = '1'
            report "Test 1: CMD data not valid" severity error;
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 2: PRDT read - 4 beats
        -----------------------------------------------------------------
        report "Test 2: PRDT read - 4 beats";
        counter_rst <= '1';
        wait for CLK_PERIOD;
        counter_rst <= '0';
        wait for CLK_PERIOD;

        prdt_rd_req.addr  <= x"0000000000002000";
        prdt_rd_req.len   <= std_logic_vector(to_unsigned(4, 9));
        prdt_rd_req.valid <= '1';
        prdt_rd_data_ready <= '1';
        wait for CLK_PERIOD;
        prdt_rd_req.valid <= '0';

        for timeout in 0 to 100 loop
            exit when prdt_rd_resp.data_last = '1' and prdt_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 5;

        assert axi_ar_accepted = 1
            report "Test 2: Expected 1 AR burst, got " &
                   integer'image(axi_ar_accepted) severity error;

        -----------------------------------------------------------------
        -- Test 3: PRDT read - 256 beats (max AXI burst)
        -----------------------------------------------------------------
        report "Test 3: PRDT read - 256 beats";
        counter_rst <= '1';
        wait for CLK_PERIOD;
        counter_rst <= '0';
        wait for CLK_PERIOD;

        prdt_rd_req.addr  <= x"0000000000004000";
        prdt_rd_req.len   <= std_logic_vector(to_unsigned(256, 9));
        prdt_rd_req.valid <= '1';
        prdt_rd_data_ready <= '1';
        wait for CLK_PERIOD;
        prdt_rd_req.valid <= '0';

        for timeout in 0 to 2000 loop
            exit when prdt_rd_resp.data_last = '1' and prdt_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 5;

        assert axi_ar_accepted = 1
            report "Test 3: Expected 1 AR burst for 256 beats, got " &
                   integer'image(axi_ar_accepted) severity error;

        -----------------------------------------------------------------
        -- Test 4: PRDT write - 2 beats
        -----------------------------------------------------------------
        report "Test 4: PRDT write - 2 beats";
        counter_rst <= '1';
        wait for CLK_PERIOD;
        counter_rst <= '0';
        wait for CLK_PERIOD;

        prdt_wr_req.addr  <= x"0000000000005000";
        prdt_wr_req.len   <= std_logic_vector(to_unsigned(2, 9));
        prdt_wr_req.valid <= '1';
        wait for CLK_PERIOD;
        prdt_wr_req.valid <= '0';

        -- Wait for req_ready grant
        for timeout in 0 to 50 loop
            exit when prdt_wr_resp.req_ready = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 2;

        -- Send 2 write data beats
        prdt_wr_data.data  <= x"DEADBEEFCAFEBABE1234567800000001";
        prdt_wr_data.strb  <= x"FFFF";
        prdt_wr_data.valid <= '1';
        prdt_wr_data.last  <= '0';
        -- Wait for data_ready
        for timeout in 0 to 50 loop
            exit when prdt_wr_resp.data_ready = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;

        prdt_wr_data.data  <= x"AABBCCDD11223344EEFF001122334455";
        prdt_wr_data.last  <= '1';
        -- Wait for data_ready
        for timeout in 0 to 50 loop
            exit when prdt_wr_resp.data_ready = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;

        prdt_wr_data.valid <= '0';
        prdt_wr_data.last  <= '0';

        -- Wait for bresp forwarding
        for timeout in 0 to 50 loop
            exit when prdt_wr_resp.bresp_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 5;
        assert axi_aw_accepted >= 1
            report "Test 4: AXI AW not accepted" severity error;

        -----------------------------------------------------------------
        -- Test 5: Priority - CMD > FIS > PRDT
        -----------------------------------------------------------------
        report "Test 5: Priority arbitration";
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 3;

        -- Assert CMD and PRDT simultaneously
        cmd_rd_req.addr  <= x"0000000000006000";
        cmd_rd_req.len   <= std_logic_vector(to_unsigned(2, 9));
        cmd_rd_req.valid <= '1';
        cmd_rd_data_ready <= '1';
        prdt_rd_req.addr  <= x"0000000000007000";
        prdt_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        prdt_rd_req.valid <= '1';
        prdt_rd_data_ready <= '1';
        wait for CLK_PERIOD;
        cmd_rd_req.valid <= '0';

        -- CMD should win first
        for timeout in 0 to 20 loop
            exit when cmd_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        assert cmd_rd_resp.data_valid = '1'
            report "CMD should get priority over PRDT" severity error;

        -- Wait for CMD to finish
        for timeout in 0 to 50 loop
            exit when cmd_rd_resp.data_last = '1' and cmd_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;

        -- PRDT request still held
        for timeout in 0 to 50 loop
            exit when prdt_rd_resp.data_last = '1' and prdt_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        prdt_rd_req.valid <= '0';
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------
        -- Test 6: FIS write - single beat
        -----------------------------------------------------------------
        report "Test 6: FIS write - single beat";
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 3;

        fis_wr_req.addr  <= x"0000000000008000";
        fis_wr_req.len   <= std_logic_vector(to_unsigned(1, 9));
        fis_wr_req.valid <= '1';
        wait for CLK_PERIOD;
        fis_wr_req.valid <= '0';

        -- Wait for req_ready
        for timeout in 0 to 50 loop
            exit when fis_wr_resp.req_ready = '1';
            wait for CLK_PERIOD;
        end loop;

        -- Send data
        fis_wr_data.data  <= x"AABBCCDD11223344EEFF001199887766";
        fis_wr_data.strb  <= x"FFFF";
        fis_wr_data.valid <= '1';
        fis_wr_data.last  <= '1';

        for timeout in 0 to 50 loop
            exit when fis_wr_resp.data_ready = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;
        fis_wr_data.valid <= '0';
        fis_wr_data.last  <= '0';

        -- Wait for bresp
        for timeout in 0 to 50 loop
            exit when fis_wr_resp.bresp_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 5;
        assert axi_aw_accepted >= 1
            report "Test 6: FIS write AW not accepted" severity error;

        -----------------------------------------------------------------
        -- Test 7: FIS write with partial WSTRB
        -----------------------------------------------------------------
        report "Test 7: FIS write partial WSTRB";
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 3;

        fis_wr_req.addr  <= x"000000000000A000";
        fis_wr_req.len   <= std_logic_vector(to_unsigned(1, 9));
        fis_wr_req.valid <= '1';
        wait for CLK_PERIOD;
        fis_wr_req.valid <= '0';

        for timeout in 0 to 50 loop
            exit when fis_wr_resp.req_ready = '1';
            wait for CLK_PERIOD;
        end loop;

        fis_wr_data.data  <= x"11111111000000000000000044332211";
        fis_wr_data.strb  <= x"000F";
        fis_wr_data.valid <= '1';
        fis_wr_data.last  <= '1';
        for timeout in 0 to 50 loop
            exit when fis_wr_resp.data_ready = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;
        fis_wr_data.valid <= '0';
        fis_wr_data.last  <= '0';
        -- Wait for bresp
        for timeout in 0 to 50 loop
            exit when fis_wr_resp.bresp_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 5;
        assert last_w_strb = x"000F"
            report "Test 7: Expected WSTRB=0x000F, got 0x" & to_hstring(last_w_strb) severity error;

        -----------------------------------------------------------------
        -- Test 8: FIS write BRESP error forwarding
        -----------------------------------------------------------------
        report "Test 8: FIS write BRESP error forwarding";
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 3;
        inject_bresp_err <= '1';

        fis_wr_req.addr  <= x"000000000000D000";
        fis_wr_req.len   <= std_logic_vector(to_unsigned(1, 9));
        fis_wr_req.valid <= '1';
        wait for CLK_PERIOD;
        fis_wr_req.valid <= '0';

        for timeout in 0 to 50 loop
            exit when fis_wr_resp.req_ready = '1';
            wait for CLK_PERIOD;
        end loop;

        fis_wr_data.data  <= x"FEEDFACE00000000DEADBEEF12345678";
        fis_wr_data.strb  <= x"FFFF";
        fis_wr_data.valid <= '1';
        fis_wr_data.last  <= '1';
        for timeout in 0 to 50 loop
            exit when fis_wr_resp.data_ready = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;
        fis_wr_data.valid <= '0';
        fis_wr_data.last  <= '0';

        -- Wait for bresp with error
        for timeout in 0 to 50 loop
            exit when fis_wr_resp.bresp_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        assert fis_wr_resp.bresp_error = '1'
            report "Test 8: Expected bresp_error=1 for FIS write" severity error;
        inject_bresp_err <= '0';
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------
        -- Test 9: PRDT write BRESP error forwarding
        -----------------------------------------------------------------
        report "Test 9: PRDT write BRESP error forwarding";
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 3;
        inject_bresp_err <= '1';

        prdt_wr_req.addr  <= x"000000000000E000";
        prdt_wr_req.len   <= std_logic_vector(to_unsigned(1, 9));
        prdt_wr_req.valid <= '1';
        wait for CLK_PERIOD;
        prdt_wr_req.valid <= '0';

        for timeout in 0 to 50 loop
            exit when prdt_wr_resp.req_ready = '1';
            wait for CLK_PERIOD;
        end loop;

        prdt_wr_data.data  <= x"BAADF00D00000000CAFEBABE87654321";
        prdt_wr_data.strb  <= x"FFFF";
        prdt_wr_data.valid <= '1';
        prdt_wr_data.last  <= '1';
        for timeout in 0 to 50 loop
            exit when prdt_wr_resp.data_ready = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;
        prdt_wr_data.valid <= '0';
        prdt_wr_data.last  <= '0';

        -- Wait for bresp with error
        for timeout in 0 to 50 loop
            exit when prdt_wr_resp.bresp_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        assert prdt_wr_resp.bresp_error = '1'
            report "Test 9: Expected bresp_error=1 for PRDT write" severity error;
        inject_bresp_err <= '0';
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------
        -- Test 10: 64-bit address passthrough
        -----------------------------------------------------------------
        report "Test 10: 64-bit address passthrough";
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 3;
        counter_rst <= '1';
        wait for CLK_PERIOD;
        counter_rst <= '0';
        wait for CLK_PERIOD;

        cmd_rd_req.addr  <= x"DEADBEEF12345000";
        cmd_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        cmd_rd_req.valid <= '1';
        cmd_rd_data_ready <= '1';
        wait for CLK_PERIOD;
        cmd_rd_req.valid <= '0';

        -- Wait for AR acceptance and check address
        for timeout in 0 to 50 loop
            exit when axi_ar_accepted >= 1;
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;
        assert last_ar_addr = x"DEADBEEF12345000"
            report "Test 10: 64-bit addr not passed through" severity error;

        -- Wait for completion
        for timeout in 0 to 50 loop
            exit when cmd_rd_resp.data_last = '1' and cmd_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------
        -- Test 11: CMD read with RRESP=SLVERR
        -----------------------------------------------------------------
        report "Test 11: CMD read RRESP error forwarding";
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 3;
        inject_rresp_err <= '1';

        cmd_rd_req.addr  <= x"000000000000F000";
        cmd_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        cmd_rd_req.valid <= '1';
        cmd_rd_data_ready <= '1';
        wait for CLK_PERIOD;
        cmd_rd_req.valid <= '0';

        for timeout in 0 to 50 loop
            exit when cmd_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        assert cmd_rd_resp.rresp_error = '1'
            report "Test 11: Expected rresp_error=1 for CMD read" severity error;
        inject_rresp_err <= '0';
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------
        -- Test 12: PRDT read with RRESP=SLVERR
        -----------------------------------------------------------------
        report "Test 12: PRDT read RRESP error forwarding";
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 3;
        inject_rresp_err <= '1';

        prdt_rd_req.addr  <= x"000000000000F100";
        prdt_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        prdt_rd_req.valid <= '1';
        prdt_rd_data_ready <= '1';
        wait for CLK_PERIOD;
        prdt_rd_req.valid <= '0';

        for timeout in 0 to 50 loop
            exit when prdt_rd_resp.data_valid = '1';
            wait for CLK_PERIOD;
        end loop;
        assert prdt_rd_resp.rresp_error = '1'
            report "Test 12: Expected rresp_error=1 for PRDT read" severity error;
        inject_rresp_err <= '0';
        wait for CLK_PERIOD * 5;

        report "All DMA arbiter tests passed!";
        test_done <= true;
        wait;
    end process;

end architecture sim;
