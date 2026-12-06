library ieee;
use ieee.std_logic_1164.all;
library xpm;
use xpm.vcomponents.all;

entity tb_klaus is
end entity;

architecture test of tb_klaus is
  subtype word_t is std_logic_vector(15 downto 0);
  constant period : time := 10 ns;
  constant entry_pc : word_t := x"0400";
  constant success_pc : word_t := x"3469";
  signal clk : std_logic := '0';
  signal reset : std_logic := '1';
  signal addr : word_t;
  signal din, dout : std_logic_vector(7 downto 0);
  signal wr, sync : std_logic;
begin
  clk <= not clk after period / 2;
  reset <= '0' after 16 * period;

  cpu : entity work.cpu6502_au10p
    port map (
      clk_i => clk, reset_i => reset, irq_i => '0', nmi_i => '0',
      addr_o => addr, data_i => din, data_o => dout, write_o => wr, sync_o => sync
    );

  ram : xpm_memory_spram
    generic map (
      MEMORY_PRIMITIVE => "block", MEMORY_SIZE => 65536 * 8,
      MEMORY_INIT_FILE => "klaus.mem", USE_MEM_INIT => 1,
      ADDR_WIDTH_A => 16, WRITE_DATA_WIDTH_A => 8, BYTE_WRITE_WIDTH_A => 8,
      READ_DATA_WIDTH_A => 8, READ_LATENCY_A => 1, WRITE_MODE_A => "no_change",
      SIM_ASSERT_CHK => 1
    )
    port map (
      clka => clk, ena => '1', regcea => '1', rsta => '0', sleep => '0',
      addra => addr, dina => dout, douta => din, wea(0) => wr,
      injectsbiterra => '0', injectdbiterra => '0', sbiterra => open, dbiterra => open
    );

  monitor : process(clk)
    variable previous : word_t;
    variable cycles, fetches, repeats : natural := 0;
    variable progress : natural := 1000000;
  begin
    if rising_edge(clk) and reset = '0' then
      cycles := cycles + 1;
      assert cycles <= 120000000
        report "Timeout after fetch $" & to_hstring(previous) severity failure;
      assert not is_x(addr) and (wr = '0' or wr = '1')
        report "Unknown bus address or write enable" severity failure;
      if cycles = progress then
        report "Cycles " & natural'image(cycles) & " last PC $" & to_hstring(previous);
        progress := progress + 5000000;
      end if;
      if sync = '1' then
        assert wr = '0' report "Write during opcode fetch" severity failure;
        if fetches = 0 then
          assert addr = entry_pc report "Bad first fetch $" & to_hstring(addr) severity failure;
          report "First fetch $" & to_hstring(addr);
        end if;
        fetches := fetches + 1;
        if addr = previous then
          repeats := repeats + 1;
        else
          repeats := 0;
        end if;
        previous := addr;
        -- Both the error traps and the final JMP repeatedly fetch the same PC.
        if repeats = 2 then
          if addr = success_pc then
            report "TEST_PASS: Klaus 6502 at $" & to_hstring(addr) &
                   " after " & natural'image(cycles) & " cycles";
            std.env.finish;
          else
            report "Klaus trap at $" & to_hstring(addr) & " after " &
                   natural'image(cycles) & " cycles, " & natural'image(fetches) &
                   " fetches" severity failure;
          end if;
        end if;
      end if;
    end if;
  end process;
end architecture;
