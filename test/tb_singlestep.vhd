library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_singlestep is
  generic (G_VECTORS : string := "vectors.txt");
end entity;

architecture test of tb_singlestep is
  subtype byte_t is std_logic_vector(7 downto 0);
  subtype address_t is std_logic_vector(15 downto 0);
  subtype word_number_t is natural range 0 to 65535;
  type byte_array_t is array (natural range <>) of byte_t;
  type natural_array_t is array (natural range <>) of natural;
  type bus_sample_t is record
    address : word_number_t;
    data : byte_t;
    write_enable, sync : std_logic;
  end record;

  constant period : time := 10 ns;
  constant phase_timeout : positive := 128;
  constant test_cycle_limit : positive := 256;
  constant bootstrap_base : word_number_t := 16#0200#;
  constant bootstrap_fetches : natural_array_t := (0, 2, 3, 5, 7, 9, 10, 12, 13);
  constant status_mask : byte_t := x"CF";
  constant capture_code : byte_array_t := (
    x"8D", x"00", x"03",       -- STA $0300
    x"8E", x"01", x"03",       -- STX $0301
    x"8C", x"02", x"03",       -- STY $0302
    x"08"                      -- PHP: the write exposes P and the pre-push S
  );

  signal clk : std_logic := '0';
  signal reset : std_logic := '1';
  signal address : address_t;
  signal read_data : byte_t := x"EA";
  signal write_data : byte_t;
  signal write_enable, sync : std_logic;

  function as_byte(value : natural) return byte_t is
  begin
    return std_logic_vector(to_unsigned(value, byte_t'length));
  end function;

  function hex_address(value : word_number_t) return string is
  begin
    return to_hstring(std_logic_vector(to_unsigned(value, address_t'length)));
  end function;
begin
  clk <= not clk after period / 2;

  dut : entity work.cpu6502_au10p
    port map (
      clk_i => clk, reset_i => reset, irq_i => '0', nmi_i => '0',
      data_i => read_data, addr_o => address, data_o => write_data,
      write_o => write_enable, sync_o => sync
    );

  run_vectors : process
    type header_field_t is (
      opcode, case_id, initial_pc, initial_s, initial_a, initial_x, initial_y, initial_p,
      final_pc, final_s, final_a, final_x, final_y, final_p,
      initial_entries, final_entries, cycle_entries
    );
    type header_t is array (header_field_t) of natural;
    type memory_t is array (word_number_t) of byte_t;
    type stamp_t is array (word_number_t) of natural;
    type cell_t is record
      address : word_number_t;
      data : byte_t;
    end record;
    type cell_array_t is array (positive range <>) of cell_t;

    file vectors : text open read_mode is G_VECTORS;
    variable input_line : line;
    variable header : header_t := (others => 0);
    variable memory, bootstrap_memory : memory_t := (others => x"EA");
    variable stamps : stamp_t := (others => 0);
    variable initial_cell : cell_t;
    variable final_cells : cell_array_t(1 to 65536);
    variable expected_address : word_number_t;
    variable expected_data : byte_t;
    variable expected_write : natural range 0 to 1;
    variable sample : bus_sample_t;
    variable vector_number, fetch_count, cycle_number, capture_count : natural := 0;
    variable capture_offset : word_number_t;
    variable data_number : natural;
    variable phase : string(1 to 9) := "bootstrap";

    impure function label_for_cycle return string is
    begin
      return "Opcode $" & to_hstring(as_byte(header(opcode))) & " case " &
             natural'image(header(case_id)) & " " & phase & " cycle " &
             natural'image(cycle_number);
    end function;

    procedure next_line is
    begin
      assert not endfile(vectors)
        report label_for_cycle & ": incomplete vector file" severity failure;
      readline(vectors, input_line);
    end procedure;

    procedure read_number(variable value : out natural; constant upper : in natural) is
      variable parsed : integer;
      variable good : boolean;
    begin
      read(input_line, parsed, good);
      assert good report label_for_cycle & ": expected a decimal integer" severity failure;
      assert parsed >= 0 and parsed <= upper
        report label_for_cycle & ": input value out of range" severity failure;
      value := parsed;
    end procedure;

    procedure read_cell(variable cell : out cell_t) is
      variable value : natural;
    begin
      next_line;
      read_number(cell.address, word_number_t'high);
      read_number(value, 255);
      cell.data := as_byte(value);
    end procedure;

    procedure sample_bus(variable transaction : out bus_sample_t) is
    begin
      wait until rising_edge(clk);
      assert not is_x(address) and (write_enable = '0' or write_enable = '1') and
             (sync = '0' or sync = '1')
        report label_for_cycle & ": unknown bus address or control" severity failure;
      transaction := (to_integer(unsigned(address)), write_data, write_enable, sync);
    end procedure;

    procedure respond_bootstrap(constant transaction : in bus_sample_t) is
    begin
      if transaction.write_enable = '1' then
        bootstrap_memory(transaction.address) := transaction.data;
      else
        read_data <= bootstrap_memory(transaction.address);
      end if;
    end procedure;

  begin
    assert not endfile(vectors) report "Empty SingleStep vector file" severity failure;
    while not endfile(vectors) loop
      vector_number := vector_number + 1;
      phase := "bootstrap";
      cycle_number := 0;

      next_line;
      for field in header_field_t loop
        case field is
          when opcode | initial_s | initial_a | initial_x | initial_y | initial_p |
               final_s | final_a | final_x | final_y | final_p =>
            read_number(header(field), 255);
          when initial_pc | final_pc =>
            read_number(header(field), word_number_t'high);
          when initial_entries | final_entries =>
            read_number(header(field), memory_t'length);
          when cycle_entries =>
            read_number(header(field), test_cycle_limit);
          when case_id =>
            read_number(header(field), natural'high);
        end case;
      end loop;
      assert header(cycle_entries) > 0
        report label_for_cycle & ": empty test cycle sequence" severity failure;

      for i in 1 to header(initial_entries) loop
        read_cell(initial_cell);
        memory(initial_cell.address) := initial_cell.data;
        stamps(initial_cell.address) := vector_number;
      end loop;
      for i in 1 to header(final_entries) loop
        read_cell(final_cells(i));
      end loop;
      assert stamps(header(initial_pc)) = vector_number and
             memory(header(initial_pc)) = as_byte(header(opcode))
        report label_for_cycle & ": initial memory does not contain the opcode" severity failure;

      -- This overlay is private. PHA and PLP balance S, and PLP runs
      -- after the last flag-changing setup instruction.
      bootstrap_memory(bootstrap_base to bootstrap_base + 15) := (
        x"A2", as_byte(header(initial_s)), x"9A",
        x"A2", as_byte(header(initial_x)),
        x"A0", as_byte(header(initial_y)),
        x"A9", as_byte(header(initial_p)), x"48",
        x"A9", as_byte(header(initial_a)), x"28",
        x"4C", as_byte(header(initial_pc) mod 256), as_byte(header(initial_pc) / 256)
      );
      bootstrap_memory(16#FFFC#) := as_byte(bootstrap_base mod 256);
      bootstrap_memory(16#FFFD#) := as_byte(bootstrap_base / 256);
      reset <= '1';
      for i in 1 to 4 loop
        sample_bus(sample);
        respond_bootstrap(sample);
      end loop;
      wait until falling_edge(clk);
      reset <= '0';

      fetch_count := 0;
      for i in 1 to phase_timeout loop
        cycle_number := i;
        sample_bus(sample);
        if sample.sync = '1' then
          assert sample.write_enable = '0'
            report label_for_cycle & ": opcode fetch asserted write" severity failure;
          exit when fetch_count = bootstrap_fetches'length;
          assert sample.address = bootstrap_base + bootstrap_fetches(fetch_count)
            report label_for_cycle & ": unexpected bootstrap fetch at $" &
                   hex_address(sample.address)
            severity failure;
          fetch_count := fetch_count + 1;
        end if;
        respond_bootstrap(sample);
        assert i < phase_timeout
          report label_for_cycle & ": timeout waiting for the tested instruction" severity failure;
      end loop;

      phase := "execute  ";
      for i in 1 to header(cycle_entries) loop
        cycle_number := i - 1;
        if i > 1 then
          sample_bus(sample);
          assert sample.sync = '0'
            report label_for_cycle & ": unexpected next-instruction fetch at $" &
                   hex_address(sample.address)
            severity failure;
        end if;
        next_line;
        read_number(expected_address, word_number_t'high);
        read_number(data_number, 255);
        expected_data := as_byte(data_number);
        read_number(expected_write, 1);

        assert sample.address = expected_address
          report label_for_cycle & ": address expected $" & hex_address(expected_address) &
                 ", got $" & hex_address(sample.address)
          severity failure;
        assert (sample.write_enable = '1') = (expected_write = 1)
          report label_for_cycle & ": expected write flag " & natural'image(expected_write) &
                 ", got " & std_logic'image(sample.write_enable)
          severity failure;
        if sample.write_enable = '1' then
          assert sample.data = expected_data
            report label_for_cycle & ": write expected $" & to_hstring(expected_data) &
                   ", got $" & to_hstring(sample.data)
            severity failure;
          memory(sample.address) := sample.data;
          stamps(sample.address) := vector_number;
        else
          assert stamps(sample.address) = vector_number
            report label_for_cycle & ": read from unspecified memory at $" &
                   hex_address(sample.address)
            severity failure;
          assert memory(sample.address) = expected_data
            report label_for_cycle & ": read expected $" & to_hstring(expected_data) &
                   ", memory contains $" & to_hstring(memory(sample.address))
            severity failure;
          read_data <= memory(sample.address);
        end if;
      end loop;

      cycle_number := header(cycle_entries);
      sample_bus(sample);
      assert sample.sync = '1' and sample.write_enable = '0' and
             sample.address = header(final_pc)
        report label_for_cycle & ": expected final opcode fetch at $" &
               hex_address(header(final_pc)) & ", got $" & hex_address(sample.address) &
               " with sync " & std_logic'image(sample.sync) &
               " and write " & std_logic'image(sample.write_enable)
        severity failure;
      for i in 1 to header(final_entries) loop
        assert stamps(final_cells(i).address) = vector_number and
               memory(final_cells(i).address) = final_cells(i).data
          report label_for_cycle & ": final RAM at $" & hex_address(final_cells(i).address) &
                 " expected $" & to_hstring(final_cells(i).data) & ", got $" &
                 to_hstring(memory(final_cells(i).address))
          severity failure;
      end loop;

      -- The next fetch already marks the tested instruction's completion.
      -- Inject this read-only overlay only now, including if PC wraps or
      -- aliases setup code, the stack, or memory the instruction changed.
      phase := "capture  ";
      read_data <= capture_code(0);
      capture_count := 0;
      for i in 1 to phase_timeout loop
        cycle_number := i;
        sample_bus(sample);
        if sample.write_enable = '1' then
          case capture_count is
            when 0 =>
              assert sample.address = 16#0300# and sample.data = as_byte(header(final_a))
                report label_for_cycle & ": final A expected $" &
                       to_hstring(as_byte(header(final_a))) & ", got $" & to_hstring(sample.data)
                severity failure;
            when 1 =>
              assert sample.address = 16#0301# and sample.data = as_byte(header(final_x))
                report label_for_cycle & ": final X expected $" &
                       to_hstring(as_byte(header(final_x))) & ", got $" & to_hstring(sample.data)
                severity failure;
            when 2 =>
              assert sample.address = 16#0302# and sample.data = as_byte(header(final_y))
                report label_for_cycle & ": final Y expected $" &
                       to_hstring(as_byte(header(final_y))) & ", got $" & to_hstring(sample.data)
                severity failure;
            when 3 =>
              assert sample.address = 16#0100# + header(final_s)
                report label_for_cycle & ": final S stack address expected $" &
                       hex_address(16#0100# + header(final_s)) & ", got $" &
                       hex_address(sample.address) severity failure;
              assert (sample.data and status_mask) = (as_byte(header(final_p)) and status_mask)
                report label_for_cycle & ": final P expected $" &
                       to_hstring(as_byte(header(final_p))) & ", got $" & to_hstring(sample.data) &
                       " (mask $CF)" severity failure;
            when others => null;
          end case;
          capture_count := capture_count + 1;
          exit when capture_count = 4;
        else
          capture_offset := (sample.address - header(final_pc)) mod 65536;
          if capture_offset <= capture_code'high then
            read_data <= capture_code(capture_offset);
          else
            read_data <= x"EA";
          end if;
        end if;
        assert i < phase_timeout
          report label_for_cycle & ": timeout reading final registers" severity failure;
      end loop;
    end loop;
    report "TEST_PASS: SingleStepTests matched " & natural'image(vector_number) & " vectors" severity note;
    std.env.finish;
    wait;
  end process;
end architecture;
