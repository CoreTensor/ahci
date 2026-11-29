-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- ahci_regs_hba.vhd
-- Standard: VHDL-2008
-- AHCI Global HBA Registers (CAP, GHC, IS, PI, VS, CAP2)
-- Reference: AHCI 1.3.1 Specification, Section 3.1

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.ahci_regs_pkg.all;
use work.axi4lite_pkg.all;
use work.axi_dma_pkg.all;
use work.safe_numeric_pkg.all;

entity ahci_regs_hba is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- AXI4-Lite slave interface (from PCIe bridge)
        s_axi_in        : in  axi4lite_slave_in_t;
        s_axi_out       : out axi4lite_slave_out_t;

        -- Global control outputs
        hba_reset       : out std_logic;         -- GHC.HR
        int_enable      : out std_logic;         -- GHC.IE
        ahci_enable     : out std_logic;         -- GHC.AE

        -- Per-port interrupt status inputs (for aggregation)
        port_is         : in  std_logic_vector(3 downto 0);

        -- Global interrupt output
        int_pending     : out std_logic;

        -- Port register interface (directly routed to ahci_regs_port instances)
        port_addr       : out std_logic_vector(9 downto 0);
        port_wr_en      : out std_logic_vector(3 downto 0);
        port_rd_en      : out std_logic_vector(3 downto 0);
        port_wr_data    : out std_logic_vector(31 downto 0);
        port_rd_data    : in  std_logic_vector(127 downto 0); -- 32 bits per port

        -- Enclosure Management LED outputs
        em_led_activity : out std_logic_vector(3 downto 0);
        em_led_locate   : out std_logic_vector(3 downto 0);
        em_led_fault    : out std_logic_vector(3 downto 0);

        -- Port activity input (for HW-driven activity LED)
        port_activity   : in  std_logic_vector(3 downto 0)
    );
end entity ahci_regs_hba;

architecture rtl of ahci_regs_hba is

    -- Register storage
    signal reg_cap      : std_logic_vector(31 downto 0) := AHCI_CAP_VALUE;
    signal reg_ghc      : std_logic_vector(31 downto 0) := AHCI_GHC_INIT;
    signal reg_is       : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_pi       : std_logic_vector(31 downto 0) := AHCI_PI_VALUE;
    signal reg_vs       : std_logic_vector(31 downto 0) := AHCI_VERSION;
    signal reg_ccc_ctl  : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_ccc_ports: std_logic_vector(31 downto 0) := (others => '0');
    signal reg_cap2     : std_logic_vector(31 downto 0) := AHCI_CAP2_VALUE;
    -- BOHC: compatibility stub only.  CAP2.BOH=0 means BIOS/OS handoff
    -- is not supported, so BOHC register behavior is undefined per
    -- AHCI 1.3.1 §3.1.  We allow SW reads/writes but no functional logic.
    signal reg_bohc     : std_logic_vector(31 downto 0) := (others => '0');

    -- Enclosure Management
    type em_buffer_t is array(0 to 3) of std_logic_vector(31 downto 0);
    signal em_buffer    : em_buffer_t := (others => (others => '0'));
    signal em_ctl_tm    : std_logic := '0';  -- Transmit Message (self-clearing)
    signal em_ctl_rst   : std_logic := '0';  -- Reset (self-clearing)
    signal em_led_locate_r : std_logic_vector(3 downto 0) := (others => '0');
    signal em_led_fault_r  : std_logic_vector(3 downto 0) := (others => '0');

    -- AXI state machine
    type axi_state_t is (AXI_IDLE, AXI_READ, AXI_READ_RESP, AXI_WRITE, AXI_WRITE_RESP);
    signal axi_state : axi_state_t := AXI_IDLE;

    -- Address capture
    signal addr_latch   : std_logic_vector(11 downto 0) := (others => '0');
    signal write_data   : std_logic_vector(31 downto 0) := (others => '0');
    signal read_data    : std_logic_vector(31 downto 0) := (others => '0');

    -- Control signals
    signal hba_reset_r  : std_logic := '0';
    signal int_enable_r : std_logic := '0';
    signal ahci_enable_r: std_logic := '1';

    -- IS aggregation
    signal is_aggregated: std_logic_vector(31 downto 0) := (others => '0');

    -- AXI output registers
    signal axi_out_r    : axi4lite_slave_out_t := AXI4LITE_SLAVE_OUT_INIT;

    -- Port access decoding
    signal is_port_access : std_logic := '0';
    signal port_num       : natural range 0 to 3 := 0;

begin

    -- Output assignments
    s_axi_out   <= axi_out_r;
    hba_reset   <= hba_reset_r;
    int_enable  <= int_enable_r;
    ahci_enable <= ahci_enable_r;

    -- Enclosure Management LED outputs
    em_led_activity <= port_activity;  -- HW-driven (ALHD=1)
    em_led_locate   <= em_led_locate_r;
    em_led_fault    <= em_led_fault_r;

    -- Interrupt aggregation: IS[3:0] reflects port_is inputs
    is_aggregated(3 downto 0) <= port_is;
    is_aggregated(31 downto 4) <= (others => '0');
    int_pending <= '1' when reg_is(3 downto 0) /= "0000" and int_enable_r = '1' else '0';

    -- Address decode
    is_port_access <= '1' when unsigned(addr_latch) >= AHCI_PORT_BASE else '0';
    port_num <= safe_to_nat(unsigned(addr_latch(9 downto 7))) when is_port_access = '1' else 0;
    port_addr <= addr_latch(9 downto 0);

    -- AXI4-Lite state machine
    process(clk)
        variable addr_v : natural;
        variable port_offset : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                axi_state     <= AXI_IDLE;
                axi_out_r     <= AXI4LITE_SLAVE_OUT_INIT;
                reg_ghc       <= AHCI_GHC_INIT;
                reg_is        <= (others => '0');
                hba_reset_r   <= '0';
                int_enable_r  <= '0';
                ahci_enable_r <= '1';
                port_wr_en    <= (others => '0');
                port_rd_en    <= (others => '0');
                em_ctl_tm     <= '0';
                em_ctl_rst    <= '0';
                em_led_locate_r <= (others => '0');
                em_led_fault_r  <= (others => '0');
                em_buffer     <= (others => (others => '0'));
            else
                -- Default: clear single-cycle signals
                hba_reset_r <= '0';
                port_wr_en  <= (others => '0');
                port_rd_en  <= (others => '0');

                -- Update IS from port interrupts (bits can only be set by HW, cleared by SW W1C)
                reg_is(3 downto 0) <= reg_is(3 downto 0) or port_is;

                -- EM transmit: latch LED state from buffer, clear TM
                if em_ctl_tm = '1' then
                    -- LED message format per AHCI 1.3.1:
                    -- Each buffer dword is a LED message for a port.
                    -- Bits: [18]=fault, [17]=locate, [16]=activity (SW-controlled)
                    -- We latch locate and fault (activity is HW-driven via ALHD)
                    for i in 0 to 3 loop
                        em_led_locate_r(i) <= em_buffer(i)(17);  -- EM_LED_LOCATE
                        em_led_fault_r(i)  <= em_buffer(i)(18);  -- EM_LED_FAULT
                    end loop;
                    em_ctl_tm <= '0';
                end if;

                -- EM reset: clear LEDs, buffer, RST
                if em_ctl_rst = '1' then
                    em_led_locate_r <= (others => '0');
                    em_led_fault_r  <= (others => '0');
                    em_buffer       <= (others => (others => '0'));
                    em_ctl_rst      <= '0';
                end if;

                case axi_state is
                    when AXI_IDLE =>
                        axi_out_r.arready <= '1';
                        axi_out_r.awready <= '1';
                        axi_out_r.wready  <= '0';
                        axi_out_r.rvalid  <= '0';
                        axi_out_r.bvalid  <= '0';

                        if s_axi_in.arvalid = '1' then
                            addr_latch <= s_axi_in.araddr(11 downto 0);
                            axi_out_r.arready <= '0';
                            axi_out_r.awready <= '0';
                            axi_state <= AXI_READ;
                        elsif s_axi_in.awvalid = '1' then
                            addr_latch <= s_axi_in.awaddr(11 downto 0);
                            axi_out_r.arready <= '0';
                            axi_out_r.awready <= '0';
                            axi_out_r.wready  <= '1';
                            axi_state <= AXI_WRITE;
                        end if;

                    when AXI_READ =>
                        -- Decode address and set up read data
                        addr_v := safe_to_nat(addr_latch(7 downto 0));

                        if is_port_access = '1' then
                            -- Port register read - route to port module
                            port_rd_en(port_num) <= '1';
                            axi_out_r.rdata <= port_rd_data(port_num * 32 + 31 downto port_num * 32);
                        else
                            -- Global register read - assign directly to rdata
                            if addr_v >= AHCI_EM_BUF_BASE and addr_v < AHCI_EM_BUF_BASE + 16 then
                                -- EM buffer read (0x40-0x4C)
                                axi_out_r.rdata <= em_buffer((addr_v - AHCI_EM_BUF_BASE) / 4);
                            else
                            case addr_v is
                                when AHCI_GHC_CAP =>
                                    axi_out_r.rdata <= reg_cap;
                                when AHCI_GHC_GHC =>
                                    axi_out_r.rdata <= reg_ghc;
                                when AHCI_GHC_IS =>
                                    axi_out_r.rdata <= reg_is;
                                when AHCI_GHC_PI =>
                                    axi_out_r.rdata <= reg_pi;
                                when AHCI_GHC_VS =>
                                    axi_out_r.rdata <= reg_vs;
                                when AHCI_GHC_CCC_CTL =>
                                    axi_out_r.rdata <= reg_ccc_ctl;
                                when AHCI_GHC_CCC_PORTS =>
                                    axi_out_r.rdata <= reg_ccc_ports;
                                when AHCI_GHC_EM_LOC =>
                                    axi_out_r.rdata <= AHCI_EM_LOC_VALUE;
                                when AHCI_GHC_EM_CTL =>
                                    -- Construct EM_CTL: fixed attribute bits + dynamic TM/RST
                                    axi_out_r.rdata <= (others => '0');
                                    axi_out_r.rdata(EM_CTL_ALHD) <= '1';  -- Activity LED HW Driven
                                    axi_out_r.rdata(EM_CTL_XMT)  <= '1';  -- Transmit only
                                    axi_out_r.rdata(EM_CTL_LED)  <= '1';  -- LED type supported
                                    axi_out_r.rdata(EM_CTL_CTL_TM)  <= em_ctl_tm;
                                    axi_out_r.rdata(EM_CTL_CTL_RST) <= em_ctl_rst;
                                when AHCI_GHC_CAP2 =>
                                    axi_out_r.rdata <= reg_cap2;
                                when AHCI_GHC_BOHC =>
                                    axi_out_r.rdata <= reg_bohc;
                                when others =>
                                    axi_out_r.rdata <= (others => '0');
                            end case;
                            end if;
                        end if;

                        axi_out_r.rresp  <= AXI_RESP_OKAY;
                        axi_out_r.rvalid <= '1';
                        axi_state <= AXI_READ_RESP;

                    when AXI_READ_RESP =>
                        -- Keep rvalid asserted, wait for rready
                        axi_out_r.rvalid <= '1';
                        if s_axi_in.rready = '1' then
                            axi_out_r.rvalid <= '0';
                            axi_state <= AXI_IDLE;
                        end if;

                    when AXI_WRITE =>
                        if s_axi_in.wvalid = '1' then
                            write_data <= s_axi_in.wdata;
                            axi_out_r.wready <= '0';

                            addr_v := safe_to_nat(addr_latch(7 downto 0));

                            if is_port_access = '1' then
                                -- Port register write - route to port module
                                port_wr_en(port_num) <= '1';
                                port_wr_data <= s_axi_in.wdata;
                            else
                                -- Global register write
                                if addr_v >= AHCI_EM_BUF_BASE and addr_v < AHCI_EM_BUF_BASE + 16 then
                                    -- EM buffer write (0x40-0x4C)
                                    em_buffer((addr_v - AHCI_EM_BUF_BASE) / 4) <= s_axi_in.wdata;
                                else
                                case addr_v is
                                    when AHCI_GHC_GHC =>
                                        -- GHC: HR is self-clearing, AE is RO once set
                                        if s_axi_in.wdata(GHC_HR) = '1' then
                                            hba_reset_r <= '1';
                                        end if;
                                        int_enable_r <= s_axi_in.wdata(GHC_IE);
                                        -- AE can only transition 0->1, not 1->0
                                        if s_axi_in.wdata(GHC_AE) = '1' then
                                            ahci_enable_r <= '1';
                                            reg_ghc(GHC_AE) <= '1';
                                        end if;
                                        reg_ghc(GHC_IE) <= s_axi_in.wdata(GHC_IE);

                                    when AHCI_GHC_IS =>
                                        -- IS: W1C (write 1 to clear)
                                        reg_is <= reg_is and not s_axi_in.wdata;

                                    when AHCI_GHC_CCC_CTL =>
                                        reg_ccc_ctl <= s_axi_in.wdata;

                                    when AHCI_GHC_CCC_PORTS =>
                                        reg_ccc_ports <= s_axi_in.wdata;

                                    when AHCI_GHC_EM_CTL =>
                                        -- TM and RST are write-1-to-set, self-clearing
                                        if s_axi_in.wdata(EM_CTL_CTL_TM) = '1' then
                                            em_ctl_tm <= '1';
                                        end if;
                                        if s_axi_in.wdata(EM_CTL_CTL_RST) = '1' then
                                            em_ctl_rst <= '1';
                                        end if;

                                    when AHCI_GHC_BOHC =>
                                        -- Stub: CAP2.BOH=0, no handoff logic (see signal decl)
                                        reg_bohc <= s_axi_in.wdata;

                                    when others =>
                                        -- Read-only or reserved
                                        null;
                                end case;
                                end if;
                            end if;

                            axi_state <= AXI_WRITE_RESP;
                        end if;

                    when AXI_WRITE_RESP =>
                        axi_out_r.bresp  <= AXI_RESP_OKAY;
                        axi_out_r.bvalid <= '1';
                        -- Wait one cycle for bvalid to be visible before checking bready
                        if axi_out_r.bvalid = '1' and s_axi_in.bready = '1' then
                            axi_out_r.bvalid <= '0';
                            axi_state <= AXI_IDLE;
                        end if;

                    when others =>
                        axi_state <= AXI_IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
