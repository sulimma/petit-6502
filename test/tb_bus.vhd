library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_bus is
end entity;

architecture test of tb_bus is
  subtype byte_t is std_logic_vector(7 downto 0);
  subtype address_t is std_logic_vector(15 downto 0);
  type memory_t is array (0 to 65535) of byte_t;
  type bus_write_t is record
    address : address_t;
    data : byte_t;
  end record;
  type write_trace_t is array (natural range <>) of bus_write_t;

  constant period : time := 10 ns;
  constant max_cycles : positive := 200;
  constant done_address : address_t := x"8019";
  constant expected_writes : write_trace_t := (
    (x"0003", x"A6"),  -- STX $FC,Y: $FC + $07 wraps to $03, data comes from X
    (x"0010", x"4E"),  -- $3C + memory[$2103] after crossing the page with Y
    (x"0011", x"4E"),  -- TAX, then STX
    (x"0003", x"A6"),  -- ASL $03 first writes the original byte
    (x"0003", x"4C"),  -- ASL $03 then writes the shifted byte
    (x"0013", x"07")   -- BCS skipped the store at $8015, Y still holds $07
  );

  function initial_memory return memory_t is
    variable image : memory_t := (others => x"EA");
  begin
    image(16#FFFC#) := x"00";
    image(16#FFFD#) := x"80";
    image(16#2103#) := x"12";
    image(16#8000# to 16#801B#) := (
      x"A9", x"3C",          -- $8000 LDA #$3C
      x"A2", x"A6",          -- $8002 LDX #$A6
      x"A0", x"07",          -- $8004 LDY #$07
      x"96", x"FC",          -- $8006 STX $FC,Y
      x"18",                 -- $8008 CLC
      x"79", x"FC", x"20",   -- $8009 ADC $20FC,Y
      x"85", x"10",          -- $800C STA $10
      x"AA",                 -- $800E TAX
      x"86", x"11",          -- $800F STX $11
      x"06", x"03",          -- $8011 ASL $03
      x"B0", x"02",          -- $8013 BCS $8017
      x"85", x"12",          -- $8015 STA $12 (must be skipped)
      x"84", x"13",          -- $8017 STY $13
      x"4C", x"19", x"80"    -- $8019 JMP $8019
    );
    return image;
  end function;

  signal clk : std_logic := '0';
  signal reset : std_logic := '1';
  signal address : address_t;
  signal read_data : byte_t := x"EA";
  signal write_data : byte_t;
  signal write_enable, sync : std_logic;
begin
  clk <= not clk after period / 2;
  reset <= '0' after 4 * period;

  dut : entity work.cpu6502_au10p
    port map (
      clk_i => clk, reset_i => reset, irq_i => '0', nmi_i => '0',
      data_i => read_data, addr_o => address, data_o => write_data,
      write_o => write_enable, sync_o => sync
    );

  memory_bus : process(clk)
    variable memory : memory_t := initial_memory;
    variable offset : natural;
    variable next_write : natural := expected_writes'low;
    variable cycle : natural := 0;
  begin
    if rising_edge(clk) then
      cycle := cycle + 1;
      assert cycle <= max_cycles
        report "Timeout waiting for the terminal fetch; matched writes: " &
               natural'image(next_write)
        severity failure;
      assert not is_x(address) and (write_enable = '0' or write_enable = '1')
        report "Unknown address or write enable on the memory bus" severity failure;
      offset := to_integer(unsigned(address));

      -- The core issues requests before the edge. A read response appears
      -- after the edge and remains available through the next request.
      if write_enable = '1' then
        assert next_write <= expected_writes'high
          report "Unexpected write at $" & to_hstring(address) & " with $" &
                 to_hstring(write_data)
          severity failure;
        if next_write <= expected_writes'high then
          assert address = expected_writes(next_write).address and
                 write_data = expected_writes(next_write).data
            report "Write " & natural'image(next_write) & " expected $" &
                   to_hstring(expected_writes(next_write).data) & " at $" &
                   to_hstring(expected_writes(next_write).address) & ", got $" &
                   to_hstring(write_data) & " at $" & to_hstring(address)
            severity failure;
          next_write := next_write + 1;
        end if;
        memory(offset) := write_data;
      else
        read_data <= memory(offset);
        if reset = '0' and sync = '1' and address = done_address then
          assert next_write = expected_writes'length
            report "Terminal fetch arrived before all expected writes" severity failure;
          report "TEST_PASS: memory bus" severity note;
          std.env.finish;
        end if;
      end if;
    end if;
  end process;
end architecture;
