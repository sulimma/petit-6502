library ieee;
use ieee.std_logic_1164.all;

-- Physical layout of the registered first-cycle descriptor. The image and
-- CPU use these same field positions in both storage implementations.
package cpu6502_control06_defs is
  type feature_t is (
    IS_BRK, IS_JSR, IS_RTS, IS_RTI, IS_PHA, IS_PLA,
    O_PC_STEP, O_MEMORY, O_STACK, O_BRANCH, O_ZP_INDEX, O_NZ,
    AH_PC_TARGET, PH_PC_TARGET, INDEX_CAN_SHORTEN,
    PAGE_ZERO, ABS_INDEXED, IND_X, IND_Y, IND_JMP, INDEX_Y,
    MEM_STORE, MEM_MODIFY,
    READ_LOAD, READ_WRITEBACK, READ_ARITH, ALU_CARRY, ALU_BIT,
    IMPLIED_MODIFY, TRANSFER,
    FLAG_C, FLAG_I, FLAG_D, FLAG_V, FLAG_VALUE
  );
  constant src_lo    : natural := feature_t'pos(feature_t'high) + 1;
  constant dst_lo    : natural := src_lo + 2;
  constant group_lo  : natural := dst_lo + 2;
  constant branch_lo : natural := group_lo + 2;
  subtype rom_word_t is std_logic_vector(branch_lo + 2 downto 0);
  type feature_array_t is array (feature_t) of std_logic;
end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.cpu6502_pkg.all;
use work.cpu6502_control06_defs.all;

library unisim;
use unisim.vcomponents.all;

entity cpu6502_opcode_control is
  generic (G_OPCODE_STORAGE : string := "distributed");
  port (clk_i, fetch_i, inject_brk_i : in std_logic;
        code_i : in byte_t; word_o : out rom_word_t);
end entity;

architecture rtl of cpu6502_opcode_control is
  subtype slot_t is std_logic_vector(2 downto 0);
  constant A_SLOT : slot_t := "000";
  constant X_SLOT : slot_t := "011";
  constant Y_SLOT : slot_t := "010";
  constant S_SLOT : slot_t := "001";
  type rom_t is array (0 to 255) of rom_word_t;
  signal held : rom_word_t := (others => '0');
  signal opcode_bits : std_logic_vector(4 downto 0) := (others => '0');
  attribute rom_style : string;

  function bit_if(value : boolean) return std_logic is
  begin
    if value then return '1'; else return '0'; end if;
  end function;

  -- Package decoding runs only while building the FPGA configuration image.
  function make_decode_rom return rom_t is
    variable image : rom_t;
    variable code  : byte_t;
    variable inst  : op_t;
    variable am    : addr_mode_t;
    variable word  : rom_word_t;
    variable rd, wr : slot_t;
    variable pc_step, memory_op, stack_op, zp_indexed, zero_page : boolean;
    variable o_result, flag_result : boolean;
    procedure set_bit(constant id : in feature_t; constant value : in boolean) is
    begin
      word(feature_t'pos(id)) := bit_if(value);
    end procedure;
    -- The 151 documented bytes define the truth table. All other addresses
    -- take the values of the simplified masks without a validity decoder.
    procedure check_bit(id : feature_t; used, expected : boolean) is
    begin
      assert inst = OP_ILL or not used or word(feature_t'pos(id)) = bit_if(expected)
        report feature_t'image(id) & " mismatch for opcode " & to_hstring(code)
        severity failure;
    end procedure;
  begin
    for i in image'range loop
      code := std_logic_vector(to_unsigned(i, code'length));
      inst := decode_op(code);
      am := decode_mode(code);
      word := (others => '0');

      -- Only stack, pointer and vector cycles consume these identities.
      -- The clocked consumer checks below enforce the scope of each mask.
      set_bit(IS_BRK, std_match(code, "--0-0--0"));
      set_bit(IS_JSR, std_match(code, "-01-0---"));
      set_bit(IS_RTS, std_match(code, "--1-0---"));
      set_bit(IS_RTI, code(6) = '1');
      set_bit(IS_PHA, code(6) = '1');
      set_bit(IS_PLA, code(6 downto 5) = "11");
      pc_step := am /= AM_IMP and am /= AM_ACC;
      zp_indexed := am = AM_ZPX or am = AM_ZPY or am = AM_INX;
      zero_page := am = AM_ZP or zp_indexed or am = AM_INY;
      memory_op := zero_page or (inst /= OP_JSR and
          (am = AM_ABS or am = AM_ABX or am = AM_ABY or am = AM_IND));
      stack_op := inst = OP_BRK or inst = OP_JSR or inst = OP_RTS or inst = OP_RTI or
                  inst = OP_PHA or inst = OP_PHP or inst = OP_PLA or inst = OP_PLP;

      -- Group 01 and all bit-2 columns have an operand. With bit 3 clear,
      -- branches, the upper half and JSR advance too. The reference mode
      -- is used only by the checks below, never to gate unsupported bytes.
      set_bit(O_PC_STEP, code(0) = '1' or code(2) = '1' or
              (code(3) = '0' and (code(4) = '1' or code(7) = '1' or code(6 downto 5) = "01")));
      check_bit(O_PC_STEP, true, pc_step);
      set_bit(O_MEMORY, code(2) = '1' or
                        (code(0) = '1' and (code(3) = '0' or code(4) = '1')));
      set_bit(O_STACK, std_match(code, "0--0-000"));
      set_bit(O_BRANCH, std_match(code, "---100-0"));
      -- Only a zero-page bus request uses this bit. Both zp,X/Y and (zp,X)
      -- start with an index addition; plain zp and (zp),Y do not.
      set_bit(O_ZP_INDEX, code(4) = code(2));
      check_bit(O_MEMORY, pc_step, memory_op);
      check_bit(O_STACK, true, stack_op);
      check_bit(O_BRANCH, true, is_branch(inst));
      check_bit(O_ZP_INDEX, zero_page, zp_indexed);
      assert inst = OP_ILL or
             ((word(feature_t'pos(O_PC_STEP)) = '1' and word(feature_t'pos(O_MEMORY)) = '0' and
               word(feature_t'pos(O_BRANCH)) = '0' and word(feature_t'pos(O_STACK)) = '0')
              = (am = AM_IMM))
        report "Incorrect immediate operand gate for " & to_hstring(code) severity failure;
      -- Among AH opcodes only JSR clears bit 3; the second cube selects JMP abs.
      set_bit(AH_PC_TARGET, code(3) = '0' or std_match(code, "0-0---00"));
      -- PH completes an interrupt vector, JMP (abs), (zp,X), or (zp),Y.
      set_bit(PH_PC_TARGET, code(0) = '0');
      check_bit(PH_PC_TARGET, inst = OP_BRK or am = AM_IND or
                am = AM_INX or am = AM_INY, inst = OP_BRK or inst = OP_JMP);
      -- The same physical bit selects a zero-page bus request in O and
      -- effective_high on both RMW writes. Among stack pushes it selects BRK.
      set_bit(PAGE_ZERO, code(3) = '0');
      check_bit(PAGE_ZERO, memory_op, zero_page);
      check_bit(PAGE_ZERO, stack_op, inst = OP_BRK or inst = OP_JSR or inst = OP_RTS or inst = OP_RTI);
      check_bit(PAGE_ZERO, is_rmw(inst) and am /= AM_ACC,
                am = AM_ZP or am = AM_ZPX or am = AM_ZPY);
      set_bit(ABS_INDEXED, code(4) = '1');  -- Only consumed in AH.
      -- In ZI bit 4 selects (zp,X). In PH it selects the Y addition; in
      -- O it distinguishes the remaining two zero-page requests, plain zp and (zp),Y.
      set_bit(IND_X, code(4) = '0');
      check_bit(IND_X, zp_indexed, am = AM_INX);
      set_bit(IND_Y, code(4) = '1');
      check_bit(IND_Y, am = AM_ZP or am = AM_INY, am = AM_INY);
      check_bit(IND_Y, inst = OP_BRK or am = AM_IND or am = AM_INX or am = AM_INY,
                am = AM_INY);
      set_bit(IND_JMP, std_match(code, "011---00"));  -- AH and the PL pointer read.
      -- Only AH and ZI use the decoded index. PH selects Y directly.
      set_bit(INDEX_Y, (code(4) = '1' and code(2) = '0') or
                       (code(7 downto 6) = "10" and code(1) = '1'));
      check_bit(INDEX_Y, zp_indexed or am = AM_ABX or am = AM_ABY,
                am = AM_ZPY or am = AM_ABY);
      -- issue_data selects store data; M selects operand read vs. RMW.
      -- The same two masks distinguish both unshortenable classes in IX.
      set_bit(MEM_STORE, code(7 downto 5) = "100");
      set_bit(MEM_MODIFY, code(1) = '1' and (code(7) = '0' or code(6) = '1'));
      set_bit(INDEX_CAN_SHORTEN, word(feature_t'pos(MEM_STORE)) = '0' and
                                 word(feature_t'pos(MEM_MODIFY)) = '0');

      -- The data-read path observes these fields only for immediate operands
      -- or for memory operands after stores, jumps and RMW are dispatched.
      set_bit(READ_LOAD, std_match(code, "10------"));
      set_bit(READ_WRITEBACK, std_match(code, "10------") or
              std_match(code, "--1----1") or
              std_match(code, "0------1"));
      -- In the lower half only accumulator shifts have bits 2:1 = 01.
      -- DEX shares this pattern with LSR. The x8 terms select INX/INY/DEY.
      set_bit(IMPLIED_MODIFY, std_match(code, "0----01-") or std_match(code, "-10--01-") or
              std_match(code, "1-001000") or std_match(code, "11-01000"));
      check_bit(IMPLIED_MODIFY, true, am = AM_ACC or inst = OP_INX or inst = OP_DEX or
                inst = OP_INY or inst = OP_DEY);
      -- Transfers are likewise one-byte instructions. Their descriptor drives
      -- both the ALU mode and the R operand gate without a phase qualifier.
      set_bit(TRANSFER, std_match(code, "10--101-") or
              std_match(code, "101010-0") or std_match(code, "10011--0"));
      check_bit(TRANSFER, true, inst = OP_TAX or inst = OP_TAY or inst = OP_TXA or
                inst = OP_TYA or inst = OP_TSX or inst = OP_TXS);
      -- Cover the immediate and one-byte N/Z writers together. The x9
      -- immediate column can include $89. TXS and NOP must still hold P.
      set_bit(O_NZ, std_match(code, "---010-1") or std_match(code, "0----01-") or
              std_match(code, "100-1000") or std_match(code, "-01--01-") or
              std_match(code, "1--0-000") or std_match(code, "--00-01-"));
      o_result := am = AM_IMM or am = AM_ACC or inst = OP_INX or inst = OP_DEX or
                  inst = OP_INY or inst = OP_DEY or inst = OP_TAX or inst = OP_TAY or
                  inst = OP_TXA or inst = OP_TYA or inst = OP_TSX;
      check_bit(O_NZ, true, o_result);

      -- Only N/Z result cycles consume these flag masks. Within that set
      -- bit 1 selects shifts in the lower half. Compare shares the upper
      -- 11 column with INC/DEC and INX/INY, which must preserve carry.
      set_bit(READ_ARITH, std_match(code, "-11----1"));
      set_bit(ALU_CARRY, std_match(code, "0-----1-") or
              word(feature_t'pos(READ_ARITH)) = '1' or
              (code(7 downto 6) = "11" and code(1) = '0' and
               (code(3) = '0' or code(2) = '1' or code(0) = '1')));
      set_bit(ALU_BIT, code(7) = '0' and code(2 downto 0) = "100");
      flag_result := o_result or inst = OP_PLA or
                     (memory_op and inst /= OP_JMP and not is_store(inst));
      check_bit(READ_ARITH, flag_result, inst = OP_ADC or inst = OP_SBC);
      check_bit(ALU_CARRY, flag_result, inst = OP_ADC or inst = OP_SBC or
                inst = OP_CMP or inst = OP_CPX or inst = OP_CPY or
                inst = OP_ASL or inst = OP_ROL or inst = OP_LSR or inst = OP_ROR);
      check_bit(ALU_BIT, flag_result, inst = OP_BIT);

      -- Bit 2 is free in these three status pairs. CLV still needs all
      -- eight bits to distinguish its legal neighbours, including opcode $BC (LDY).
      set_bit(FLAG_C, std_match(code, "00-11-00"));
      set_bit(FLAG_I, std_match(code, "01-11-00"));
      set_bit(FLAG_D, std_match(code, "11-11-00"));
      set_bit(FLAG_V, code = x"B8");
      set_bit(FLAG_VALUE, code(5) = '1');

      if am = AM_IMM or (memory_op and inst /= OP_JMP and
                         not is_store(inst) and not is_rmw(inst)) then
        check_bit(READ_LOAD, true, inst = OP_LDA or inst = OP_LDX or
               inst = OP_LDY);
        check_bit(READ_WRITEBACK, true, inst = OP_LDA or inst = OP_LDX or
               inst = OP_LDY or inst = OP_ADC or inst = OP_SBC or inst = OP_ORA or inst = OP_AND or
               inst = OP_EOR);
      end if;
      check_bit(FLAG_C, true, inst = OP_CLC or inst = OP_SEC);
      check_bit(FLAG_I, true, inst = OP_CLI or inst = OP_SEI);
      check_bit(FLAG_D, true, inst = OP_CLD or inst = OP_SED);
      check_bit(FLAG_V, true, inst = OP_CLV);
      check_bit(FLAG_VALUE, inst = OP_CLC or inst = OP_SEC or inst = OP_CLI or
                inst = OP_SEI or inst = OP_CLD or inst = OP_SED,
                inst = OP_SEC or inst = OP_SEI or inst = OP_SED);

      -- A=000, S=001, Y=010, X=011. Only stores, PHA and transfers
      -- consume the source. On those opcodes bit 1 identifies X or S
      -- once TAX is excluded. Source bit 1 needs only opcode bits 6,5,0.
      rd(2) := '0';
      rd(1) := bit_if(std_match(code, "-00----0"));
      rd(0) := bit_if(code(1) = '1' and (code(4) = '1' or code(5) = '0'));
      case inst is
        when OP_STX | OP_TXA | OP_TXS => assert rd = X_SLOT report "Expected X on R for " & to_hstring(code) severity failure;
        when OP_STY | OP_TYA          => assert rd = Y_SLOT report "Expected Y on R for " & to_hstring(code) severity failure;
        when OP_TSX                   => assert rd = S_SLOT report "Expected S on R for TSX" severity failure;
        when OP_STA | OP_TAX | OP_TAY | OP_PHA => assert rd = A_SLOT report "Expected A on R for " & to_hstring(code) severity failure;
        when others                   => null;
      end case;
      -- The RF write address also selects the ALU's U operand on reads.
      -- Compare and BIT destinations therefore matter even with writes disabled.
      -- PLA selects A through this same field in PR. Other stack cycles,
      -- effective-address formation and RMW scratch writes override it.
      wr(2) := '0';
      wr(1) := bit_if(std_match(code, "11-----0") or std_match(code, "1-1----0") or
                      std_match(code, "1--0--00"));
      wr(0) := bit_if(std_match(code, "---1--1-") or std_match(code, "11----1-") or
                      std_match(code, "1-1---1-") or std_match(code, "111----0"));

      -- Validate the destinations of every read, accumulator shift, register
      -- modify, and transfer against the operation and addressing mode.
      case inst is
        when OP_LDX | OP_CPX | OP_INX | OP_DEX | OP_TAX | OP_TSX =>
          assert wr = X_SLOT
            report "Incorrect X destination for opcode " & integer'image(i) severity failure;
        when OP_LDY | OP_CPY | OP_INY | OP_DEY | OP_TAY =>
          assert wr = Y_SLOT
            report "Incorrect Y destination for opcode " & integer'image(i) severity failure;
        when OP_TXS =>
          assert wr = S_SLOT
            report "Incorrect stack-pointer destination for opcode " & integer'image(i) severity failure;
        when OP_LDA | OP_ORA | OP_AND | OP_EOR | OP_ADC | OP_SBC | OP_CMP |
             OP_BIT | OP_TXA | OP_TYA | OP_PLA =>
          assert wr = A_SLOT
            report "Incorrect accumulator destination for opcode " & integer'image(i) severity failure;
        when OP_ASL | OP_ROL | OP_LSR | OP_ROR =>
          if am = AM_ACC then
            assert wr = A_SLOT
              report "Incorrect shift destination for opcode " & integer'image(i) severity failure;
          end if;
        when others => null;
      end case;

      word(src_lo+1 downto src_lo) := rd(1 downto 0);
      word(dst_lo+1 downto dst_lo) := wr(1 downto 0);
      image(i) := word;
    end loop;
    return image;
  end function;

  -- An accepted hardware entry synchronously sets or clears each descriptor
  -- flip-flop to the corresponding bit of the software BRK image.
  constant DECODE_IMAGE : rom_t := make_decode_rom;
  constant BRK_WORD : rom_word_t := DECODE_IMAGE(0);
begin
  assert G_OPCODE_STORAGE = "block" or G_OPCODE_STORAGE = "distributed"
    report "G_OPCODE_STORAGE must be block or distributed" severity failure;
  g_block : if G_OPCODE_STORAGE = "block" generate
    signal image : rom_t := DECODE_IMAGE;
    attribute rom_style of image : signal is "block";
  begin
    process(clk_i)
    begin
      if rising_edge(clk_i) then
        if inject_brk_i = '1' then
          held <= BRK_WORD;
        elsif fetch_i = '1' then
          held <= image(to_integer(unsigned(code_i)));
        end if;
      end if;
    end process;
  end generate;

  g_distributed : if G_OPCODE_STORAGE = "distributed" generate
    signal image : rom_t := DECODE_IMAGE;
    attribute rom_style of image : signal is "distributed";
    signal paired : feature_array_t;
  begin
    -- Paired decoder outputs share opcode inputs. O5 uses INIT(31:0),
    -- O6 uses INIT(63:32). Both halves use the same opcode pins with I5 high.
    pair_o_memory_o_branch : LUT6_2
      generic map (INIT => X"01000100EECEEECE")
      port map (I0 => code_i(0), I1 => code_i(2), I2 => code_i(3),
                I3 => code_i(4), I4 => '0', I5 => '1',
                O5 => paired(O_MEMORY), O6 => paired(O_BRANCH));
    pair_o_stack_alu_bit : LUT6_2
      generic map (INIT => X"0000101000000001")
      port map (I0 => code_i(0), I1 => code_i(1), I2 => code_i(2),
                I3 => code_i(4), I4 => code_i(7), I5 => '1',
                O5 => paired(O_STACK), O6 => paired(ALU_BIT));
    pair_read_load_mem_modify : LUT6_2
      generic map (INIT => X"8A8A8A8A30303030")
      port map (I0 => code_i(1), I1 => code_i(6), I2 => code_i(7),
                I3 => '0', I4 => '0', I5 => '1',
                O5 => paired(READ_LOAD), O6 => paired(MEM_MODIFY));
    pair_read_writeback_ind_jmp : LUT6_2
      generic map (INIT => X"00001000A0F0AAAA")
      port map (I0 => code_i(0), I1 => code_i(1), I2 => code_i(5),
                I3 => code_i(6), I4 => code_i(7), I5 => '1',
                O5 => paired(READ_WRITEBACK), O6 => paired(IND_JMP));
    pair_read_arith_is_pla : LUT6_2
      generic map (INIT => X"C0C0C0C080808080")
      port map (I0 => code_i(0), I1 => code_i(5), I2 => code_i(6),
                I3 => '0', I4 => '0', I5 => '1',
                O5 => paired(READ_ARITH), O6 => paired(IS_PLA));
    pair_o_zp_index_index_y : LUT6_2
      generic map (INIT => X"10901010C3C3C3C3")
      port map (I0 => code_i(1), I1 => code_i(2), I2 => code_i(4),
                I3 => code_i(6), I4 => code_i(7), I5 => '1',
                O5 => paired(O_ZP_INDEX), O6 => paired(INDEX_Y));
    pair_mem_store_index_can_shorten : LUT6_2
      generic map (INIT => X"5C555C5503000300")
      port map (I0 => code_i(1), I1 => code_i(5), I2 => code_i(6),
                I3 => code_i(7), I4 => '0', I5 => '1',
                O5 => paired(MEM_STORE), O6 => paired(INDEX_CAN_SHORTEN));
    pair_ah_pc_target_is_brk : LUT6_2
      generic map (INIT => X"0505050500000111")
      port map (I0 => code_i(0), I1 => code_i(1), I2 => code_i(3),
                I3 => code_i(5), I4 => code_i(7), I5 => '1',
                O5 => paired(AH_PC_TARGET), O6 => paired(IS_BRK));
    pair_is_jsr_is_rts : LUT6_2
      generic map (INIT => X"4444444404040404")
      port map (I0 => code_i(3), I1 => code_i(5), I2 => code_i(6),
                I3 => '0', I4 => '0', I5 => '1',
                O5 => paired(IS_JSR), O6 => paired(IS_RTS));

    process(clk_i)
    begin
      if rising_edge(clk_i) then
        if inject_brk_i = '1' then
          held <= BRK_WORD;
        elsif fetch_i = '1' then
          -- Only unpaired fields use the inferred image. Paired bits share
          -- the same fetch enable and synchronous BRK value as their neighbours.
          held <= image(to_integer(unsigned(code_i)));
          held(feature_t'pos(O_MEMORY)) <= paired(O_MEMORY);
          held(feature_t'pos(O_BRANCH)) <= paired(O_BRANCH);
          held(feature_t'pos(O_STACK)) <= paired(O_STACK);
          held(feature_t'pos(ALU_BIT)) <= paired(ALU_BIT);
          held(feature_t'pos(READ_LOAD)) <= paired(READ_LOAD);
          held(feature_t'pos(MEM_MODIFY)) <= paired(MEM_MODIFY);
          held(feature_t'pos(READ_WRITEBACK)) <= paired(READ_WRITEBACK);
          held(feature_t'pos(IND_JMP)) <= paired(IND_JMP);
          held(feature_t'pos(READ_ARITH)) <= paired(READ_ARITH);
          held(feature_t'pos(IS_PLA)) <= paired(IS_PLA);
          held(feature_t'pos(O_ZP_INDEX)) <= paired(O_ZP_INDEX);
          held(feature_t'pos(INDEX_Y)) <= paired(INDEX_Y);
          held(feature_t'pos(MEM_STORE)) <= paired(MEM_STORE);
          held(feature_t'pos(INDEX_CAN_SHORTEN)) <= paired(INDEX_CAN_SHORTEN);
          held(feature_t'pos(AH_PC_TARGET)) <= paired(AH_PC_TARGET);
          held(feature_t'pos(IS_BRK)) <= paired(IS_BRK);
          held(feature_t'pos(IS_JSR)) <= paired(IS_JSR);
          held(feature_t'pos(IS_RTS)) <= paired(IS_RTS);
        end if;
      end if;
    end process;
  end generate;
  -- The ALU consumes aaa/cc from the fetched opcode. Branches share aaa.
  -- Store the five wires in flip-flops; the ROM contains only control fields.
  opcode_register : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if inject_brk_i = '1' then
        opcode_bits <= (others => '0');
      elsif fetch_i = '1' then
        opcode_bits <= code_i(7 downto 5) & code_i(1 downto 0);
      end if;
    end if;
  end process;
  word_o <= opcode_bits & held(group_lo-1 downto 0);

  -- synthesis translate_off
  verify_injection : process(clk_i)
    variable injected : boolean := false;
  begin
    if rising_edge(clk_i) then
      if injected then
        assert word_o = BRK_WORD report "Incomplete BRK descriptor injection" severity failure;
      end if;
      injected := inject_brk_i = '1';
      assert not injected or fetch_i = '1' report "BRK injected outside F" severity failure;
    end if;
  end process;
  -- synthesis translate_on
end architecture;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.cpu6502_pkg.all;
use work.cpu6502_control06_defs.all;

library unisim;
use unisim.vcomponents.all;

-- The memory accepts addr/data/write/sync on the rising edge. Its registered
-- read result is data_i during the following cycle. state_q names that
-- response; the combinational controller already issues its successor.
entity cpu6502_au10p is
  generic (
    G_RF_STYLE     : string  := "packed";
    G_FSM_ENCODING : string  := "one_hot";
    G_OPCODE_STORAGE : string := "distributed"
  );
  port (
    clk_i, reset_i, irq_i, nmi_i : in  std_logic;
    data_i                       : in  byte_t;
    addr_o                       : out std_logic_vector(15 downto 0);
    data_o                       : out byte_t;
    write_o, sync_o              : out std_logic
  );
end entity;

architecture rtl of cpu6502_au10p is
  subtype word_t is std_logic_vector(15 downto 0);
  subtype slot_t is std_logic_vector(2 downto 0);
  constant A_SLOT : slot_t := "000";
  constant X_SLOT : slot_t := "011";
  constant Y_SLOT : slot_t := "010";
  constant S_SLOT : slot_t := "001";
  constant H_SLOT : slot_t := "100";
  constant T_SLOT : slot_t := "101";

  type state_t is (F, O, AH, ZI, PL, PH, IX, M, WO, W, BA, BF,
                   SD, SH, SL, PS, PR, RL, RH, RI);
  type entry_t is (SOFTWARE, HARD_IRQ, HARD_NMI, HARD_RESET);
  type poll_t is (KEEP, SAMPLE, AUGMENT, CLEAR);
  signal state_q : state_t := F;
  signal state_d : state_t;
  attribute fsm_encoding : string;
  attribute fsm_encoding of state_q : signal is G_FSM_ENCODING;
  signal entry_q : entry_t := HARD_RESET;
  signal entry_d : entry_t;
  signal ql_q : byte_t := (others => '0');
  signal pc_q : word_t := (others => '0');
  signal request_addr : word_t;
  signal pc_target, address_advance : boolean;
  signal stack_push, stack_pull, rmw_write : boolean;
  signal pc_request, long_ix, zp_operand, vector_request, pointer_request : boolean;
  signal bus_high_data, bus_high_prev, bus_low_ql, bus_low_alu : boolean;
  signal restore_p, nz_commit, bit_commit, carry_commit, overflow_commit : boolean;
  signal nz_we, v_we, d_we, i_we, c_we : boolean;
  signal x_select : std_logic_vector(1 downto 0);
  signal read_operand, ql_from_memory, ql_load : boolean;
  signal vector_base, vector_addr, stack_status : byte_t;
  signal vector_odd, software_b : std_logic;
  signal pc_source, pc_d : word_t;
  signal pc_high_hold : boolean;
  signal pc_high_sel, write_sel : std_logic_vector(1 downto 0);
  signal pc_low_carry : byte_t;
  signal p_q, p_d : byte_t := x"24";
  signal page_q : std_logic := '0';
  signal reset_pending : std_logic := '1';
  signal nmi_last, nmi_pending, sampled_nmi, sampled_irq : std_logic := '0';
  signal take_nmi, take_irq : std_logic := '0';
  signal poll_ctl : poll_t;
  signal instruction_q : rom_word_t;
  signal feature : feature_array_t;
  -- synthesis translate_off
  type feature_usage_t is array (feature_t) of boolean;
  signal used_control_features : feature_usage_t := (others => false);
  -- synthesis translate_on
  signal fetch_enable, inject_brk : std_logic;
  -- synthesis translate_off
  signal check_opcode : byte_t := x"00";
  signal check_supported : boolean;
  signal check_src_used, check_dst_used, check_index_used, operand_commit : boolean;
  -- synthesis translate_on
  signal ra, wa : slot_t;
  signal short_ix, step_o, memory_o, immediate_o, stack_o, push_o, brk_o : boolean;
  signal prev_adh : byte_t;
  signal r_index, r_indirect_y : boolean;
  signal u_high, u_stack, u_temporary : boolean;
  signal rf_we : std_logic;
  signal r, u : byte_t;
  signal alu_modify, alu_transfer, alu_up, alu_down : boolean;
  signal arithmetic_status_phase : boolean;
  signal alu_x, alu_y, alu_value, alu_raw : byte_t;
  signal alu_cin, alu_decimal, alu_pass_d : std_logic;
  signal alu_c, alu_v, alu_n, alu_z : std_logic;

  function bit_if(value : boolean) return std_logic is
  begin
    if value then return '1'; else return '0'; end if;
  end function;

  function gated(value : byte_t; enabled : boolean) return byte_t is
    variable mask : byte_t;
  begin
    if enabled then mask := (others => '1'); else mask := (others => '0'); end if;
    return value and mask;
  end function;

  function branch_true(code : std_logic_vector(2 downto 0); flags : byte_t) return boolean is
    variable flag : std_logic;
  begin
    case code(2 downto 1) is
      when "00" => flag := flags(7);
      when "01" => flag := flags(6);
      when "10" => flag := flags(0);
      when others => flag := flags(1);
    end case;
    return flag = code(0);
  end function;

  function vector_low(source : entry_t) return byte_t is
  begin
    case source is
      when HARD_RESET => return x"FC";
      when HARD_NMI   => return x"FA";
      when others     => return x"FE";
    end case;
  end function;
begin
  -- Only F installs a descriptor. A held reset remains in F and the first
  -- accepted F after release installs the reset sequence before O uses it.
  fetch_enable <= '1' when state_q = F else '0';
  -- Decode the unmasked bus byte. Only F may override the descriptor FFs.
  inject_brk <= '1' when state_q = F and entry_d /= SOFTWARE else '0';
  u_opcode : entity work.cpu6502_opcode_control
    generic map (G_OPCODE_STORAGE => G_OPCODE_STORAGE)
    port map (clk_i => clk_i, fetch_i => fetch_enable, inject_brk_i => inject_brk,
              code_i => data_i, word_o => instruction_q);
  unpack : for id in feature_t generate
    feature(id) <= instruction_q(feature_t'pos(id));
  end generate;

  -- Select each byte before the carry chain. BA replaces only PCL, BF
  -- only PCH. Jumps, vector fetches and returns replace both bytes.
  -- CI is zero on every replacement, so O drives PC D without a mux.
  pc_source(7 downto 0) <= alu_raw when state_q = BA else
                           ql_q when pc_target else pc_q(7 downto 0);
  -- SH pushes PCL through the upper PC path. The preceding push still
  -- uses the complete incrementer, including the carry for software BRK.
  -- When PCH is held, PCL recirculates unchanged and CI into PC high is zero.
  pc_high_hold <= state_q = SH;
  pc_high_sel(1) <= bit_if(state_q = BF or state_q = SH);
  pc_high_sel(0) <= bit_if(pc_target or state_q = SH);
  with pc_high_sel select pc_source(15 downto 8) <=
    pc_q(15 downto 8) when "00",
    data_i            when "01",
    alu_raw           when "10",
    pc_q(7 downto 0)  when others;
  pc_low : CARRY8
    generic map (CARRY_TYPE => "SINGLE_CY8")
    port map (CI => bit_if(address_advance), CI_TOP => '0', DI => x"00",
              S => pc_source(7 downto 0), CO => pc_low_carry, O => pc_d(7 downto 0));
  pc_high : CARRY8
    generic map (CARRY_TYPE => "SINGLE_CY8")
    port map (CI => pc_low_carry(7), CI_TOP => '0', DI => x"00",
              S => pc_source(15 downto 8), CO => open, O => pc_d(15 downto 8));

  -- Entry identity is sampled only in F. Other cycles need no data feedback.
  entry_d <= HARD_RESET when reset_pending = '1' else
             HARD_NMI when take_nmi = '1' else HARD_IRQ when take_irq = '1' else SOFTWARE;

  -- O, PL and RL latch memory. In PH the old QL is consumed before the
  -- edge; only (zp),Y needs the new sum. (zp,X) cannot start an RMW.
  -- Nonindexed AH must preserve QL for JMP (abs) and absolute RMW.
  ql_from_memory <= state_q = O or state_q = PL or state_q = RL;
  ql_load <= ql_from_memory or state_q = ZI or state_q = PH or
             (state_q = AH and feature(ABS_INDEXED) = '1');

  vector_base <= vector_low(entry_q);
  vector_odd <= '1' when state_q = PL else '0';
  vector_addr <= vector_base(7 downto 1) & vector_odd;
  software_b <= '1' when entry_q = SOFTWARE else '0';
  stack_status <= p_q(7 downto 5) & software_b & p_q(3 downto 0);

  -- An in-flight write may complete on reset assertion. The subsequent
  -- HARD_RESET entry still turns all three stack pushes into reads.
  stack_push <= state_d = SH or state_d = SL or state_d = PS;
  stack_pull <= state_d = PR or state_d = RL or state_d = RH;
  rmw_write <= state_d = WO or state_q = WO;
  write_o <= '1' when state_d = W or state_d = WO or
                      (stack_push and entry_q /= HARD_RESET) else '0';

  -- Only writes consume these two select bits. Both PC pushes share
  -- PC_DH; among the remaining pushes bit 6 distinguishes PHA from status.
  write_sel(1) <= bit_if(state_d = SH or state_q = SH or
                         (state_d = PS and instruction_q(branch_lo+1) = '0'));
  write_sel(0) <= bit_if(state_d = SH or state_q = SH or u_temporary);
  with write_sel select data_o <=
    r                 when "00",
    alu_value         when "01",
    stack_status      when "10",
    pc_d(15 downto 8) when others;

  long_ix <= state_q = IX and not short_ix;
  -- Among supported opcodes, only JSR, branches and immediate reads can
  -- step in O without issuing a memory address. Bit 3 picks the bus source.
  step_o <= state_q = O and feature(O_PC_STEP) = '1';
  stack_o <= state_q = O and feature(O_STACK) = '1';
  memory_o <= step_o and feature(O_MEMORY) = '1';
  immediate_o <= step_o and feature(O_MEMORY) = '0' and
                 feature(O_STACK) = '0' and feature(O_BRANCH) = '0';
  zp_operand <= memory_o and feature(PAGE_ZERO) = '1';
  -- Within the eight stack opcodes, bit 5 excludes JSR/RTS/PLP/PLA.
  -- Bit 6 then separates RTI from BRK on the bit-3-clear column.
  push_o <= stack_o and instruction_q(branch_lo) = '0' and
            (instruction_q(branch_lo+1) = '0' or feature(PAGE_ZERO) = '0');
  brk_o <= push_o and feature(PAGE_ZERO) = '1';
  vector_request <= (state_q = PL and feature(IS_BRK) = '1') or (state_q = PS and state_d = PL);
  pointer_request <= state_q = PL and feature(IS_BRK) = '0';
  -- Both branch cycles and both return types issue PC D, including the
  -- tentative BA address and the unincremented RTS dummy read in RH.
  pc_request <= state_q = F or state_d = AH or state_d = BA or state_d = F or
                state_q = BA or state_q = RH;
  bus_high_data <= (state_q = AH or state_q = PH) and not pc_target;
  bus_high_prev <= (pointer_request and feature(IND_JMP) = '1') or
                (rmw_write and feature(PAGE_ZERO) = '0');
  bus_low_ql <= (bus_high_data and state_d /= IX) or long_ix or rmw_write;
  bus_low_alu <= state_q = ZI or state_d = IX or pointer_request or stack_pull;
  request_addr(15 downto 8) <=
    gated(pc_d(15 downto 8), pc_request) or
    gated(data_i, bus_high_data) or
    gated(alu_raw, long_ix) or
    gated(prev_adh, bus_high_prev) or
    gated(x"01", stack_push or stack_pull or state_d = SD) or
    gated(x"FF", vector_request);
  request_addr(7 downto 0) <=
    gated(pc_d(7 downto 0), pc_request) or
    gated(data_i, zp_operand) or
    gated(ql_q, bus_low_ql) or
    gated(alu_raw, bus_low_alu) or
    gated(u, stack_push or state_d = SD) or
    gated(vector_addr, vector_request);
  addr_o <= request_addr;

  -- Encode X once for all eight bits. The two select signals and the
  -- four data inputs of each bit fit in one LUT6.
  x_select(1) <= bit_if(state_q = BA or state_q = BF);
  x_select(0) <= bit_if(state_q = AH or state_q = PL or state_q = PH or state_q = BF);
  with x_select select alu_x <=
    u                 when "00",  -- operands, stack, ZI and IX
    ql_q              when "01",  -- indexed AH/PH and the PL pointer step
    pc_q(7 downto 0)  when "10",  -- BA
    pc_q(15 downto 8) when others; -- BF
  -- M may select a read even for an RMW: pass-D supplies both the old
  -- write byte and T, and no raw sum or carry survives M. A long IX needs
  -- Y=0, whereas a short IX uses the returned operand immediately.
  read_operand <= state_q = M or immediate_o or
                  (state_q = IX and short_ix);
  alu_y <= gated(data_i, read_operand) or
           gated(ql_q, state_q = BA or state_q = ZI) or
           gated(r, state_q = AH or state_q = PH or alu_transfer);

  alu_modify <= state_q = WO or feature(IMPLIED_MODIFY) = '1';
  alu_transfer <= feature(TRANSFER) = '1';
  -- Down wins inside the ALU for a negative BF or the JSR push in SD.
  -- BRK in PL and PLA/PLP in PR discard the incremented raw byte.
  alu_up <= state_q = PL or state_q = BF or state_q = SD or
            state_q = PR or state_q = RL;
  alu_down <= stack_push or (state_q = BF and ql_q(7) = '1');

  -- Only ADC/SBC consume decimal results. Their zero-carry IX always
  -- shortens, and their long IX must do
  -- binary high-byte correction even with D set in the status register.
  arithmetic_status_phase <= state_q = O or state_q = M or (state_q = IX and page_q = '0');
  alu_decimal <= p_q(3) when arithmetic_status_phase else '0';
  alu_cin <= '1' when state_q = IX and page_q = '1' else
             p_q(0) when alu_modify or (arithmetic_status_phase and feature(READ_ARITH) = '1') else '0';
  -- Pass-D selects only the result. Indexed AH/PH still use the raw
  -- adder and its carry while ADH is registered separately.
  -- In PR bit 5 admits PLA and the idle PLP datapath; RTI increments S.
  alu_pass_d <= '1' when state_q = AH or state_q = PH or
                (state_q = PR and instruction_q(branch_lo) = '1') or
                (state_q = M and feature(MEM_MODIFY) = '1') or
                (read_operand and feature(READ_LOAD) = '1') else '0';

  short_ix <= page_q = '0' and feature(INDEX_CAN_SHORTEN) = '1';

  -- Both indices have bit 1 set. Only bit 0 depends on the index
  -- direction. R defaults to the opcode field even when R is idle.
  r_index <= state_q = AH and feature(ABS_INDEXED) = '1';
  r_indirect_y <= state_q = PH and feature(IND_Y) = '1';
  ra(2) <= '0';
  ra(1) <= '1' when r_index or r_indirect_y else instruction_q(src_lo+1);
  ra(0) <= '0' when r_indirect_y else
           not feature(INDEX_Y) when r_index else instruction_q(src_lo);

  -- S and T share low bits 01. H and T share the upper bit, and both
  -- clear the index bit. PLA uses the decoded A row directly.
  u_stack <= stack_o or state_q = SD or state_q = SH or
             state_q = SL or state_q = RL or (state_q = PR and feature(IS_PLA) = '0');
  u_temporary <= (state_q = M and feature(MEM_MODIFY) = '1') or state_q = WO;
  u_high <= state_q = AH or state_q = PH or long_ix;
  wa(2) <= bit_if(u_high or u_temporary);
  wa(1) <= '0' when wa(2) = '1' or u_stack else
           '1' when state_q = ZI else instruction_q(dst_lo+1);
  wa(0) <= '1' when u_stack or u_temporary else '0' when u_high else
           not feature(INDEX_Y) when state_q = ZI else instruction_q(dst_lo);

  -- AH, PH and long IX can also update private H while issuing a store.
  -- Store data comes from R and the store address uses data_i or the old H
  -- before the edge. Read cycles ignore the data pins. AH initializes H
  -- for indirect JMP, absolute indexing and absolute RMW. PH initializes H
  -- for indirect-Y correction, while indirect-X pointer reads are zero-page.
  -- A zero-page RMW does not read H for its address. A pending RF write
  -- completes on the first reset edge. Held reset keeps the FSM in F.
  rf_we <= '1' when
    push_o or (immediate_o and feature(READ_WRITEBACK) = '1') or
    (state_q = O and (alu_modify or alu_transfer)) or
    (state_q = AH and feature(AH_PC_TARGET) = '0') or
    (state_q = PH and feature(PH_PC_TARGET) = '0') or
    (state_q = IX and (not short_ix or feature(READ_WRITEBACK) = '1')) or
    (state_q = M and (feature(MEM_MODIFY) = '1' or feature(READ_WRITEBACK) = '1')) or
    state_q = SD or state_q = SH or state_q = SL or state_q = RL or
    (state_q = PR and (feature(IS_PLA) = '1' or feature(IS_RTI) = '1'))
    else '0';

  -- synthesis translate_off
  -- Track datapath consumers, independently of the physical row addresses.
  operand_commit <= immediate_o or
                    (state_q = M and feature(MEM_MODIFY) = '0') or (state_q = IX and short_ix);
  check_src_used <= (state_q = O and alu_transfer) or
                    (write_o = '1' and not u_temporary and
                     (not stack_push or instruction_q(branch_lo+1) = '1'));
  check_dst_used <= operand_commit or (state_q = O and (alu_transfer or alu_modify));
  check_index_used <= state_q = ZI or r_index;
  -- synthesis translate_on

  register_file : entity work.cpu6502_rf
    generic map (G_RF_STYLE => G_RF_STYLE)
    port map (clk_i => clk_i, we_i => rf_we, ra_i => ra, wa_i => wa,
              wd_i => alu_value, r_o => r, u_o => u);

  arithmetic : entity work.cpu6502_alu
    port map (aaa_i => instruction_q(branch_lo+2 downto branch_lo),
              cc_i => instruction_q(group_lo+1 downto group_lo),
              read_i => read_operand, modify_i => alu_modify, transfer_i => alu_transfer,
              up_i => alu_up, down_i => alu_down, x_i => alu_x, y_i => alu_y, d_i => data_i,
              carry_i => alu_cin, decimal_i => alu_decimal,
              pass_d_i => alu_pass_d, result_o => alu_value, raw_o => alu_raw,
              c_o => alu_c, v_o => alu_v, n_o => alu_n, z_o => alu_z);

  -- All result flags share one commit pulse. An RMW commits in WO, never
  -- on the old-byte write in M. A long IX defers the operand to M.
  restore_p <= state_q = PR and feature(IS_PLA) = '0';
  nz_commit <= (state_q = O and feature(O_NZ) = '1') or
               (state_q = M and feature(MEM_MODIFY) = '0') or
               (state_q = IX and short_ix) or state_q = WO or
               (state_q = PR and feature(IS_PLA) = '1');
  bit_commit <= nz_commit and feature(ALU_BIT) = '1';
  carry_commit <= nz_commit and feature(ALU_CARRY) = '1';
  overflow_commit <= nz_commit and feature(READ_ARITH) = '1';

  -- The clock enables hold the flags. D inputs only matter on enabled
  -- edges, so their selectors can ignore the inactive instruction classes.
  nz_we <= restore_p or nz_commit;
  v_we <= restore_p or bit_commit or overflow_commit or (state_q = O and feature(FLAG_V) = '1');
  -- HARD_RESET executes an injected BRK in O. Its zero bit 5 supplies
  -- the same data as CLD. Software BRK, IRQ and NMI leave D disabled.
  d_we <= restore_p or (state_q = O and (feature(FLAG_D) = '1' or entry_q = HARD_RESET));
  i_we <= restore_p or (state_q = SL and state_d = PS) or (state_q = O and feature(FLAG_I) = '1');
  c_we <= restore_p or carry_commit or (state_q = O and feature(FLAG_C) = '1');

  -- All pulls take N from the incoming byte. PLA still computes Z in
  -- the ALU. BIT takes N and V from memory and Z from the AND result.
  p_d(7) <= data_i(7) when state_q = PR or feature(ALU_BIT) = '1' else alu_n;
  p_d(6) <= data_i(6) when state_q = PR or bit_commit else alu_v when nz_commit else '0';
  p_d(5 downto 4) <= "10";
  p_d(3) <= data_i(3) when state_q = PR else feature(FLAG_VALUE);
  -- Only SL -> PS sets I on vector entry.
  p_d(2) <= data_i(2) when state_q = PR else '1' when state_q = SL else feature(FLAG_VALUE);
  p_d(1) <= data_i(1) when restore_p else alu_z;
  p_d(0) <= data_i(0) when state_q = PR else alu_c when nz_commit else feature(FLAG_VALUE);

  -- Ordinary AH advances PC while the bus issues a memory request.
  -- RH loads the return address for both RTI and RTS. Only RTS enters RI.
  pc_target <= (state_q = AH and feature(AH_PC_TARGET) = '1') or
               (state_q = PH and feature(PH_PC_TARGET) = '1') or state_q = RH;
  address_advance <=
    (state_q = F and entry_d = SOFTWARE) or state_q = RI or
    step_o or (brk_o and entry_q = SOFTWARE) or
    (state_q = AH and feature(AH_PC_TARGET) = '0');
  sync_o <= '1' when state_d = F else '0';
  poll_ctl <= CLEAR when state_q = F or (state_q = PH and feature(IS_BRK) = '1') else
              AUGMENT when state_q = BF else
              SAMPLE when state_d = BA or (state_d = F and state_q /= BA) else KEEP;

  -- Only next-state decisions belong here. Output equations use the one-hot
  -- response state or the successor identifying the accepted bus transaction.
  control : process(all)
    variable ns : state_t;
    -- synthesis translate_off
    variable used_features : feature_usage_t;
    -- synthesis translate_on
    impure function use_feature(id : feature_t) return std_logic is
    begin
      -- synthesis translate_off
      used_features(id) := true;
      -- synthesis translate_on
      return feature(id);
    end function;
    procedure issue_data is
    begin
      if use_feature(MEM_STORE) = '1' then ns := W; else ns := M; end if;
    end procedure;
  begin
    -- synthesis translate_off
    used_features := (others => false);
    -- synthesis translate_on
    ns := F;
    case state_q is
      when F => ns := O;
      when O =>
        if stack_o then
          if brk_o then ns := SH;
          elsif push_o then ns := PS;
          else ns := SD;
          end if;
        elsif memory_o then
          if not zp_operand then ns := AH;
          elsif use_feature(O_ZP_INDEX) = '1' then ns := ZI;
          elsif use_feature(IND_Y) = '1' then ns := PL;
          else issue_data;
          end if;
        elsif use_feature(O_BRANCH) = '1' then
          if branch_true(instruction_q(branch_lo+2 downto branch_lo), p_q) then ns := BA; end if;
        end if;
      when AH =>
        if use_feature(AH_PC_TARGET) = '0' then
          if use_feature(IND_JMP) = '1' then ns := PL;
          elsif use_feature(ABS_INDEXED) = '1' then ns := IX;
          else issue_data;
          end if;
        end if;
      when ZI =>
        if use_feature(IND_X) = '1' then ns := PL; else issue_data; end if;
      when PL => ns := PH;
      when PH =>
        if use_feature(PH_PC_TARGET) = '0' then
          if use_feature(IND_Y) = '1' then ns := IX; else issue_data; end if;
        end if;
      when IX =>
        if not (page_q = '0' and use_feature(INDEX_CAN_SHORTEN) = '1') then issue_data; end if;
      when M =>
        if use_feature(MEM_MODIFY) = '1' then ns := WO; end if;
      when WO => ns := W;
      when BA =>
        if alu_c /= ql_q(7) then ns := BF; end if;
      when SD =>
        if use_feature(IS_JSR) = '1' then ns := SH;
        elsif use_feature(IS_RTS) = '1' then ns := RL;
        else ns := PR;
        end if;
      when SH => ns := SL;
      when SL =>
        if use_feature(IS_JSR) = '1' then ns := AH; else ns := PS; end if;
      when PS =>
        if use_feature(IS_BRK) = '1' then ns := PL; end if;
      when PR =>
        if use_feature(IS_PLA) = '0' and use_feature(IS_RTI) = '1' then ns := RL; end if;
      when RL => ns := RH;
      when RH =>
        if use_feature(IS_RTS) = '1' then ns := RI; end if;
      when W | BF | RI => null;
    end case;
    state_d <= ns;
    -- synthesis translate_off
    used_control_features <= used_features;
    -- synthesis translate_on
  end process;

  -- synthesis translate_off
  -- Track all fetches so checks resume on the next supported instruction.
  -- A hardware entry consumes the BRK descriptor regardless of the bus byte.
  check_supported <= decode_op(check_opcode) /= OP_ILL;
  track_opcode : process(clk_i)
  begin
    if rising_edge(clk_i) and fetch_enable = '1' then
      if reset_pending = '1' or take_nmi = '1' or take_irq = '1' then
        check_opcode <= x"00";
      else
        check_opcode <= data_i;
      end if;
    end if;
  end process;

  -- Sample the settled bus pins at the clock, after combinational propagation.
  verify_bus_commits : process(clk_i)
    variable expected_pc, incremented : word_t;
    variable check_pc : boolean := false;
    variable op : op_t;
    variable am : addr_mode_t;
  begin
    if rising_edge(clk_i) and check_supported then
      if check_pc then
        assert pc_q = expected_pc report "PC committed the wrong address" severity failure;
      end if;
      check_pc := true;
      expected_pc := pc_q;
      incremented := std_logic_vector(unsigned(pc_q) + 1);
      op := decode_op(check_opcode);
      am := decode_mode(check_opcode);
      -- Check the accepted cycle independently of reset at the same edge.
      if entry_q = HARD_RESET then
        if state_q = O then
          assert d_we and p_d(3) = '0' report "Reset failed to write D through CLD" severity failure;
        end if;
        if state_q = O or state_q = SH or state_q = SL then
          assert write_o = '0' report "Stack write during reset entry" severity failure;
        elsif state_q = PS then
          assert addr_o = x"FFFC" report "Wrong reset vector low address" severity failure;
        elsif state_q = PL then
          assert addr_o = x"FFFD" report "Wrong reset vector high address" severity failure;
        elsif state_q = F and reset_pending = '0' then
          -- The PC check above uses the vector captured in PH. Only I and D
          -- have prescribed status values at this first instruction fetch.
          assert p_q(2) = '1' and p_q(3) = '0'
            report "Reset must set I and clear D" severity failure;
        end if;
      elsif op = OP_BRK and state_q /= F then
        assert not d_we report "IRQ, NMI or BRK enabled a D write" severity failure;
      end if;
      if state_q = PR and (op = OP_RTI or op = OP_PLP) then
        assert nz_we and v_we and d_we and i_we and c_we and
               p_d(7 downto 6) = data_i(7 downto 6) and p_d(3 downto 0) = data_i(3 downto 0)
          report "Status pull lost a flag write" severity failure;
      end if;
      case state_q is
        when F =>
          if reset_pending = '0' and take_nmi = '0' and take_irq = '0' then
            expected_pc := incremented;
          end if;
        when O =>
          if (op = OP_BRK and entry_q = SOFTWARE) or
             (op /= OP_BRK and am /= AM_IMP and am /= AM_ACC) then
            expected_pc := incremented;
          end if;
        when AH =>
          if op = OP_JSR or (op = OP_JMP and am = AM_ABS) then
            expected_pc := data_i & ql_q;
          else
            expected_pc := incremented;
          end if;
        when PH =>
          if op = OP_BRK or am = AM_IND then expected_pc := data_i & ql_q; end if;
        when BA =>
          expected_pc(7 downto 0) := std_logic_vector(unsigned(pc_q(7 downto 0)) + unsigned(ql_q));
        when BF =>
          if ql_q(7) = '1' then
            expected_pc(15 downto 8) := std_logic_vector(unsigned(pc_q(15 downto 8)) - 1);
          else
            expected_pc(15 downto 8) := std_logic_vector(unsigned(pc_q(15 downto 8)) + 1);
          end if;
        when RH => expected_pc := data_i & ql_q;
        when RI => expected_pc := incremented;
        when others => null;
      end case;

      -- The following edge independently checks the actual PC commit.
      -- While held, PC_DH is a bus value, but PCL must still be correct.
      assert pc_d(7 downto 0) = expected_pc(7 downto 0) and
             ((pc_high_hold and pc_q(15 downto 8) = expected_pc(15 downto 8)) or
              (not pc_high_hold and pc_d(15 downto 8) = expected_pc(15 downto 8)))
        report "Incorrect PC input in " & state_t'image(state_q) severity failure;
      if pc_high_hold then
        assert pc_low_carry(7) = '0' report "Carry into reused PC high path" severity failure;
      end if;
      if state_q = BA or state_q = BF or state_q = RH or
         (state_q = AH and (op = OP_JSR or (op = OP_JMP and am = AM_ABS))) or
         (state_q = PH and (op = OP_BRK or am = AM_IND)) then
        assert addr_o = expected_pc
          report "Incorrect PC target on address bus in " & state_t'image(state_q) severity failure;
      end if;

      if stack_push and write_o = '1' then
        assert (instruction_q(branch_lo+1) = '1') = (op = OP_PHA)
          report "Unexpected stack data selection from opcode bit 6" severity failure;
      end if;
      -- Reads, including the three reset stack accesses, do not consume data_o.
      if write_o = '1' then
        if state_q = O and op = OP_BRK then
          if entry_q = SOFTWARE then
            assert data_o = incremented(15 downto 8) report "BRK pushed the wrong PC high byte" severity failure;
          else
            assert data_o = pc_q(15 downto 8) report "Hardware entry selected the wrong PC high byte" severity failure;
          end if;
        elsif state_q = SD and op = OP_JSR then
          assert data_o = pc_q(15 downto 8) report "JSR pushed the wrong PC high byte" severity failure;
        elsif state_q = SH then
          assert data_o = pc_q(7 downto 0) report "Stack selected the wrong PC low byte" severity failure;
        elsif state_q = O and op = OP_PHA then
          assert ra = A_SLOT and data_o = r report "PHA must put A on the write bus" severity failure;
        elsif (state_q = O and op = OP_PHP) or (state_q = SL and op = OP_BRK) then
          assert data_o(7 downto 5) = p_q(7 downto 5) and
                 (data_o(4) = '1') = (entry_q = SOFTWARE) and data_o(3 downto 0) = p_q(3 downto 0)
            report "Stack selected the wrong status byte" severity failure;
        elsif state_q = M and is_rmw(op) then
          assert wa = T_SLOT and data_o = data_i
            report "First RMW write must preserve the old memory byte" severity failure;
        elsif state_q = WO then
          assert wa = T_SLOT and data_o = alu_value
            report "Second RMW write must use T and drive the modified byte" severity failure;
        elsif is_store(op) then
          assert data_o = r report "Store did not drive R onto the write bus" severity failure;
        else
          assert false report "Unexpected write-data consumer" severity failure;
        end if;
      end if;
    elsif rising_edge(clk_i) then
      -- No expected PC can be carried across an unspecified instruction.
      check_pc := false;
    end if;
  end process;

  verify_rf_ports : process(clk_i)
    variable op : op_t;
    variable am : addr_mode_t;
    variable transfer, modify_reg, read_op, store_cycle, dst_cycle : boolean;
    variable indexed_high, indexed_zp, expect_write : boolean;
    variable expected : slot_t;
  begin
    if rising_edge(clk_i) and check_supported then
      op := decode_op(check_opcode);
      am := decode_mode(check_opcode);
      case op is
        when OP_TAX | OP_TAY | OP_TSX | OP_TXA | OP_TXS | OP_TYA => transfer := true;
        when others => transfer := false;
      end case;
      modify_reg := op = OP_INX or op = OP_INY or op = OP_DEX or op = OP_DEY or am = AM_ACC;
      case op is
        when OP_LDA | OP_LDX | OP_LDY | OP_ADC | OP_SBC | OP_CMP |
             OP_CPX | OP_CPY | OP_BIT | OP_AND | OP_ORA | OP_EOR => read_op := true;
        when others => read_op := false;
      end case;
      store_cycle := is_store(op) and (
        (state_q = O  and am = AM_ZP) or
        (state_q = ZI and (am = AM_ZPX or am = AM_ZPY)) or
        (state_q = AH and am = AM_ABS) or (state_q = PH and am = AM_INX) or
        (state_q = IX and (am = AM_ABX or am = AM_ABY or am = AM_INY)));
      assert check_src_used = (store_cycle or (state_q = O and (transfer or op = OP_PHA)))
        report "Unexpected or missing opcode source selection: " & to_hstring(check_opcode)
               & " in " & state_t'image(state_q) severity failure;
      if store_cycle or (state_q = O and (transfer or op = OP_PHA)) then
        case op is
          when OP_STX | OP_TXA | OP_TXS => expected := X_SLOT;
          when OP_STY | OP_TYA          => expected := Y_SLOT;
          when OP_TSX                   => expected := S_SLOT;
          when others                   => expected := A_SLOT;
        end case;
        assert ra = expected report "Wrong R address for " & to_hstring(check_opcode) severity failure;
      end if;
      -- Qualifying the data checks must not hide a missing write strobe.
      assert (write_o = '1') = (store_cycle or (state_q = M and is_rmw(op)) or state_q = WO or
             (entry_q /= HARD_RESET and ((state_q = O and (op = OP_BRK or op = OP_PHA or op = OP_PHP)) or
              (state_q = SD and op = OP_JSR) or state_q = SH or (state_q = SL and op = OP_BRK))))
        report "Incorrect memory write enable in " & state_t'image(state_q) severity failure;

      -- CMP, CPX, CPY and BIT consume U at WA even with RF writes disabled.
      dst_cycle := (state_q = O and (transfer or modify_reg)) or
        (read_op and ((state_q = O and am = AM_IMM) or state_q = M or
                      (state_q = IX and page_q = '0')));
      assert check_dst_used = dst_cycle
        report "Unexpected or missing opcode destination selection: " & to_hstring(check_opcode)
               & " in " & state_t'image(state_q) severity failure;
      if dst_cycle then
        case op is
          when OP_LDX | OP_CPX | OP_INX | OP_DEX | OP_TAX | OP_TSX => expected := X_SLOT;
          when OP_LDY | OP_CPY | OP_INY | OP_DEY | OP_TAY          => expected := Y_SLOT;
          when OP_TXS                                              => expected := S_SLOT;
          when others                                              => expected := A_SLOT;
        end case;
        assert wa = expected report "Wrong U/write address for " & to_hstring(check_opcode) severity failure;
      end if;

      -- Care comes from the decoded instruction and cycle, not from an
      -- idle port happening to select the same physical row.
      expect_write := false;
      case state_q is
        when O => expect_write := dst_cycle or op = OP_BRK or op = OP_PHA or op = OP_PHP;
        when AH => expect_write := op /= OP_JSR and not (op = OP_JMP and am = AM_ABS);
        when PH => expect_write := op /= OP_BRK and not (op = OP_JMP and am = AM_IND);
        when IX => expect_write := true;
        when M => expect_write := is_rmw(op) or dst_cycle;
        when SD | SH | SL | RL => expect_write := true;
        when PR => expect_write := op = OP_PLA or op = OP_RTI;
        when others => null;
      end case;
      if dst_cycle and (op = OP_CMP or op = OP_CPX or op = OP_CPY or op = OP_BIT) then
        expect_write := false;
      end if;
      assert (rf_we = '1') = expect_write
        report "Unexpected RF write enable for " & to_hstring(check_opcode) &
               " in " & state_t'image(state_q) severity failure;

      if (state_q = O and (op = OP_BRK or op = OP_PHA or op = OP_PHP or
                         op = OP_JSR or op = OP_PLA or op = OP_PLP or op = OP_RTS or op = OP_RTI)) or
         state_q = SD or state_q = SH or state_q = SL or state_q = RL or
         (state_q = PR and op = OP_RTI) then
        assert wa = S_SLOT report "Stack cycle requires U or write address S" severity failure;
      elsif state_q = PR and op = OP_PLA then
        assert wa = A_SLOT report "PLA requires write address A" severity failure;
      elsif ((state_q = AH or state_q = PH) and expect_write) or
            (state_q = IX and not dst_cycle) then
        assert wa = H_SLOT report "Address-high cycle requires U or write address H" severity failure;
      end if;
      if (state_q = PL and op = OP_JMP) or
         (((state_q = M and is_rmw(op)) or state_q = WO) and am /= AM_ZP and am /= AM_ZPX) then
        assert addr_o(15 downto 8) = prev_adh report "Wrong repeated high address" severity failure;
      end if;

      indexed_high := state_q = AH and (am = AM_ABX or am = AM_ABY);
      indexed_zp := state_q = ZI and (am = AM_ZPX or am = AM_ZPY or am = AM_INX);
      assert check_index_used = (indexed_high or indexed_zp)
        report "Unexpected or missing decoded index selection: " & to_hstring(check_opcode)
               & " in " & state_t'image(state_q) severity failure;
      expected := X_SLOT;
      if am = AM_ABY or am = AM_ZPY then expected := Y_SLOT; end if;
      if indexed_high then
        assert ra = expected report "Wrong index on R during absolute address formation" severity failure;
      elsif indexed_zp then
        assert wa = expected report "Wrong index on U during zero-page address formation" severity failure;
      elsif state_q = PH and am = AM_INY then
        assert ra = Y_SLOT report "Indirect-indexed addressing requires Y on R" severity failure;
      end if;
    end if;
  end process;
  -- synthesis translate_on

  -- synthesis translate_off
  -- The control process marks each field it actually consumes. Check its
  -- registered value and its permitted scope at the edge accepting the cycle.
  check_features : process(clk_i)
    variable inst : op_t;
    variable mode : addr_mode_t;
    variable expected_state : state_t;
    variable expected_selector : std_logic_vector(2 downto 0);
    variable expected_taken, transfer_op, shift_op, load_op, arithmetic_op : boolean;
    variable read_context, index_context, pointer_context : boolean;
    variable implied_modify_op, result_context, pc_step, stack_op, zero_page, memory_op : boolean;
    variable expected_poll : poll_t;

    procedure check_bit(id : feature_t; used, allowed, expected : boolean) is
    begin
      if used then
        assert allowed
          report feature_t'image(id) & " consumed outside its scope in " &
                 state_t'image(state_q) & " for opcode " & to_hstring(check_opcode)
          severity failure;
        assert (feature(id) = '1' and expected) or (feature(id) = '0' and not expected)
          report feature_t'image(id) & " mismatch in " & state_t'image(state_q) &
                 " for opcode " & to_hstring(check_opcode)
          severity failure;
      end if;
    end procedure;

    procedure check_control(id : feature_t; allowed, expected : boolean) is
      variable consumed : boolean := false;
    begin
      case id is
        when IS_BRK => consumed := state_q = PL or state_q = PH;
        when IS_PHA => consumed := false; -- Stack selection uses opcode bit 6 directly.
        when IS_PLA => consumed := state_q = PR;
        when O_PC_STEP | O_STACK | O_BRANCH | O_NZ => consumed := state_q = O;
        when O_MEMORY => consumed := step_o;
        when PAGE_ZERO => consumed := rmw_write or memory_o or stack_o;
        when IND_JMP => consumed := pointer_request;
        when ALU_CARRY | ALU_BIT | READ_ARITH => consumed := nz_commit;
        when IMPLIED_MODIFY | TRANSFER => consumed := state_q = O;
        when FLAG_C | FLAG_D | FLAG_I | FLAG_V => consumed := state_q = O;
        when FLAG_VALUE =>
          consumed := state_q = O and
                      (feature(FLAG_C) = '1' or feature(FLAG_D) = '1' or feature(FLAG_I) = '1' or
                       entry_q = HARD_RESET);
        when others => null;
      end case;
      check_bit(id, consumed or used_control_features(id), allowed, expected);
    end procedure;
  begin
    if rising_edge(clk_i) and check_supported and reset_i = '0' and state_q = F then
      assert poll_ctl = CLEAR report "Fetch did not clear the interrupt poll" severity failure;
    end if;
    if rising_edge(clk_i) and check_supported and reset_i = '0' and state_q /= F then
      inst := decode_op(check_opcode);
      mode := decode_mode(check_opcode);
      shift_op := inst = OP_ASL or inst = OP_ROL or inst = OP_LSR or inst = OP_ROR;
      transfer_op := inst = OP_TAX or inst = OP_TAY or inst = OP_TXA or
                     inst = OP_TYA or inst = OP_TSX or inst = OP_TXS;
      load_op := inst = OP_LDA or inst = OP_LDX or inst = OP_LDY;
      arithmetic_op := inst = OP_ADC or inst = OP_SBC;
      implied_modify_op := mode = AM_ACC or inst = OP_INX or inst = OP_DEX or
                           inst = OP_INY or inst = OP_DEY;
      pc_step := mode /= AM_IMP and mode /= AM_ACC;
      stack_op := inst = OP_BRK or inst = OP_JSR or inst = OP_RTS or inst = OP_RTI or
                  inst = OP_PHA or inst = OP_PHP or inst = OP_PLA or inst = OP_PLP;
      zero_page := mode = AM_ZP or mode = AM_ZPX or mode = AM_ZPY or mode = AM_INX or mode = AM_INY;
      memory_op := zero_page or (inst /= OP_JSR and
                   (mode = AM_ABS or mode = AM_ABX or mode = AM_ABY or mode = AM_IND));

      if state_q = O then
        expected_state := F;
        if inst = OP_BRK then expected_state := SH;
        elsif inst = OP_PHA or inst = OP_PHP then expected_state := PS;
        elsif stack_op then expected_state := SD;
        elsif mode = AM_ZP then
          if is_store(inst) then expected_state := W; else expected_state := M; end if;
        elsif mode = AM_ZPX or mode = AM_ZPY or mode = AM_INX then expected_state := ZI;
        elsif mode = AM_INY then expected_state := PL;
        elsif memory_op then expected_state := AH;
        end if;
        if is_branch(inst) then
          case inst is
            when OP_BPL => expected_selector := "000"; expected_taken := p_q(7) = '0';
            when OP_BMI => expected_selector := "001"; expected_taken := p_q(7) = '1';
            when OP_BVC => expected_selector := "010"; expected_taken := p_q(6) = '0';
            when OP_BVS => expected_selector := "011"; expected_taken := p_q(6) = '1';
            when OP_BCC => expected_selector := "100"; expected_taken := p_q(0) = '0';
            when OP_BCS => expected_selector := "101"; expected_taken := p_q(0) = '1';
            when OP_BNE => expected_selector := "110"; expected_taken := p_q(1) = '0';
            when OP_BEQ => expected_selector := "111"; expected_taken := p_q(1) = '1';
            when others =>
              expected_selector := (others => 'X');
              expected_taken := false;
          end case;
          if expected_taken then expected_state := BA; end if;
          assert instruction_q(branch_lo+2 downto branch_lo) = expected_selector
            report "Branch selector or decision mismatch for opcode " & to_hstring(check_opcode)
            severity failure;
        end if;
        assert state_d = expected_state and stack_o = stack_op and
               push_o = (inst = OP_BRK or inst = OP_PHA or inst = OP_PHP) and brk_o = (inst = OP_BRK) and
               memory_o = memory_op and zp_operand = zero_page and immediate_o = (mode = AM_IMM)
          report "Incorrect O successor or datapath enable for " & to_hstring(check_opcode)
          severity failure;
      end if;

      read_context := (state_q = O and mode = AM_IMM) or
                      ((state_q = M or state_q = IX) and not is_store(inst) and
                       not is_rmw(inst) and inst /= OP_JMP);
      pointer_context := state_q = PH and (inst = OP_BRK or mode = AM_IND or
                         mode = AM_INX or mode = AM_INY);
      result_context := (read_context and (state_q /= IX or page_q = '0')) or
                        (state_q = O and (implied_modify_op or (transfer_op and inst /= OP_TXS))) or
                        (state_q = WO and is_rmw(inst) and mode /= AM_ACC) or
                        (state_q = PR and inst = OP_PLA);
      assert nz_commit = result_context and
             bit_commit = (result_context and inst = OP_BIT) and
             carry_commit = (result_context and (shift_op or arithmetic_op or
                             inst = OP_CMP or inst = OP_CPX or inst = OP_CPY)) and
             overflow_commit = (result_context and arithmetic_op)
        report "Incorrect flag commit for " & to_hstring(check_opcode) &
               " in " & state_t'image(state_q) severity failure;
      index_context := (state_q = AH and (mode = AM_ABX or mode = AM_ABY)) or
                       (state_q = ZI and (mode = AM_ZPX or mode = AM_ZPY or mode = AM_INX));

      check_control(IS_BRK, inst = OP_BRK or inst = OP_JSR or inst = OP_PHA or
                    inst = OP_PHP or mode = AM_INX or mode = AM_INY or mode = AM_IND, inst = OP_BRK);
      check_control(IS_JSR, state_q = SD or state_q = SL, inst = OP_JSR);
      check_control(IS_RTS, (state_q = SD and inst /= OP_JSR) or state_q = RH, inst = OP_RTS);
      check_control(IS_RTI, state_q = PR and inst /= OP_PLA, inst = OP_RTI);
      check_control(IS_PHA, (state_q = O and (inst = OP_PHA or inst = OP_PHP)) or
                    (state_q = SL and inst = OP_BRK), inst = OP_PHA);
      check_control(IS_PLA, state_q = PR, inst = OP_PLA);
      check_control(O_PC_STEP, state_q = O, pc_step);
      check_control(O_MEMORY, state_q = O and pc_step, memory_op);
      check_control(O_STACK, state_q = O, stack_op);
      check_control(O_BRANCH, state_q = O, is_branch(inst));
      check_control(O_ZP_INDEX, state_q = O and zero_page,
                    mode = AM_ZPX or mode = AM_ZPY or mode = AM_INX);
      check_control(O_NZ, state_q = O, mode = AM_IMM or implied_modify_op or
                    (transfer_op and inst /= OP_TXS));
      check_control(AH_PC_TARGET, state_q = AH, inst = OP_JSR or (inst = OP_JMP and mode = AM_ABS));
      check_control(PH_PC_TARGET, pointer_context,
                    inst = OP_BRK or (inst = OP_JMP and mode = AM_IND));
      check_control(INDEX_CAN_SHORTEN, state_q = IX, not is_store(inst) and not is_rmw(inst));
      check_control(PAGE_ZERO, (state_q = O and (memory_op or stack_op)) or
                    ((state_q = M or state_q = WO) and is_rmw(inst) and mode /= AM_ACC),
                    zero_page or inst = OP_BRK or inst = OP_JSR or inst = OP_RTS or inst = OP_RTI);
      check_control(ABS_INDEXED, state_q = AH, mode = AM_ABX or mode = AM_ABY);
      check_control(IND_X, state_q = ZI, mode = AM_INX);
      check_control(IND_Y, pointer_context or (state_q = O and (mode = AM_ZP or mode = AM_INY)),
                    mode = AM_INY);
      check_control(IND_JMP, state_q = AH or state_q = PL, mode = AM_IND);
      check_bit(INDEX_Y, check_index_used, index_context, mode = AM_ZPY or mode = AM_ABY);
      check_control(MEM_STORE, (state_q = O and mode = AM_ZP) or state_q = ZI or
                    state_q = AH or state_q = PH or state_q = IX, is_store(inst));
      check_control(MEM_MODIFY, state_q = M, is_rmw(inst));
      check_bit(READ_LOAD, operand_commit, read_context, load_op);
      check_bit(READ_WRITEBACK, operand_commit, read_context,
                load_op or arithmetic_op or inst = OP_ORA or inst = OP_AND or inst = OP_EOR);
      check_control(READ_ARITH, result_context, arithmetic_op);
      check_control(ALU_CARRY, result_context, shift_op or arithmetic_op or
                    inst = OP_CMP or inst = OP_CPX or inst = OP_CPY);
      check_control(ALU_BIT, result_context, inst = OP_BIT);
      check_control(IMPLIED_MODIFY, state_q = O, implied_modify_op);
      check_control(TRANSFER, true, transfer_op);
      check_control(FLAG_C, state_q = O, inst = OP_CLC or inst = OP_SEC);
      check_control(FLAG_I, state_q = O, inst = OP_CLI or inst = OP_SEI);
      check_control(FLAG_D, state_q = O, inst = OP_CLD or inst = OP_SED);
      check_control(FLAG_V, state_q = O, inst = OP_CLV);
      check_control(FLAG_VALUE, state_q = O and (inst = OP_CLC or inst = OP_SEC or
                    inst = OP_CLI or inst = OP_SEI or inst = OP_CLD or inst = OP_SED or
                    (inst = OP_BRK and entry_q = HARD_RESET)),
                    inst = OP_SEC or inst = OP_SEI or inst = OP_SED);

      -- AH and PH use these fields for address selection. Only AH also
      -- qualifies the QL write; its eventual value is checked at each use.
      check_bit(AH_PC_TARGET, state_q = AH, true, inst = OP_JSR or (inst = OP_JMP and mode = AM_ABS));
      check_bit(ABS_INDEXED, state_q = AH, true, mode = AM_ABX or mode = AM_ABY);
      check_bit(IND_Y, state_q = PH, pointer_context, mode = AM_INY);
      check_bit(TRANSFER, state_q = O, true, transfer_op);
      assert check_index_used = (state_q = ZI or (state_q = AH and state_d = IX))
        report "Decoded index usage mismatch for opcode " & to_hstring(check_opcode)
        severity failure;
      assert not (address_advance and (pc_target or state_q = BA or state_q = BF))
        report "PC replacement and increment overlap" severity failure;
      expected_poll := KEEP;
      if state_q = PH and inst = OP_BRK then
        expected_poll := CLEAR;
      elsif is_branch(inst) then
        if state_q = O then expected_poll := SAMPLE;
        elsif state_q = BF then expected_poll := AUGMENT;
        end if;
      elsif state_d = F then
        expected_poll := SAMPLE;
      end if;
      assert poll_ctl = expected_poll
        report "Interrupt polling mismatch for opcode " & to_hstring(check_opcode) severity failure;
    end if;
  end process;
  -- synthesis translate_on

  -- synthesis translate_off
  -- Sample the actual consumer edge. The reference uses the fetched operation,
  -- the RF/memory/PC operands and integer arithmetic, independently of the
  -- five opcode wires, ALU mode bits, carries and result selectors.
  verify_alu_consumers : process(clk_i)
    function bit_if(value : boolean) return std_logic is
    begin
      if value then return '1'; else return '0'; end if;
    end function;

    function as_byte(value : integer) return byte_t is
    begin
      return std_logic_vector(to_unsigned(value mod 256, 8));
    end function;

    procedure expect_byte(actual, expected : byte_t; consumer : string) is
    begin
      assert actual = expected
        report consumer & " for opcode " & to_hstring(check_opcode) & " in " &
          state_t'image(state_q) & ": expected " & to_hstring(expected) &
          ", got " & to_hstring(actual) severity failure;
    end procedure;

    procedure expect_nz(n : std_logic; zero : boolean) is
    begin
      assert nz_we and alu_n = n and alu_z = bit_if(zero) and p_d(7) = n and p_d(1) = bit_if(zero)
        report "Incorrect ALU N/Z flags for opcode " & to_hstring(check_opcode) severity failure;
    end procedure;

    procedure expect_carry(value : boolean) is
    begin
      if reset_i = '0' then
        assert c_we and alu_c = bit_if(value) and p_d(0) = bit_if(value)
          report "Incorrect ALU status carry for opcode " & to_hstring(check_opcode) severity failure;
      end if;
    end procedure;

    procedure expect_address(value : integer; high_byte, consumes_carry : boolean) is
    begin
      expect_byte(alu_raw, as_byte(value), "Raw ALU address");
      if high_byte then expect_byte(addr_o(15 downto 8), as_byte(value), "Address high");
      else expect_byte(addr_o(7 downto 0), as_byte(value), "Address low");
      end if;
      if consumes_carry then
        assert alu_c = bit_if(value >= 256)
          report "Incorrect ALU address carry in " & state_t'image(state_q) severity failure;
      end if;
    end procedure;

    variable op : op_t;
    variable am : addr_mode_t;
    variable operand, modify, transfer, pull, push, indexed, high_data : boolean;
    variable decimal, carry_out, zero : boolean;
    variable overflow : std_logic;
    variable a, b, cin, lo, hi, total : integer;
    variable value, flag_byte : byte_t;
    variable expected_ql : byte_t := x"00";
    variable expected_page : std_logic := '0';
  begin
    if rising_edge(clk_i) and check_supported then
      op := decode_op(check_opcode);
      am := decode_mode(check_opcode);
      operand := (state_q = O and am = AM_IMM) or (state_q = M and not is_rmw(op)) or
                 (state_q = IX and page_q = '0' and not is_store(op) and not is_rmw(op));
      modify := state_q = WO or (state_q = O and
                (am = AM_ACC or op = OP_INX or op = OP_DEX or op = OP_INY or op = OP_DEY));
      transfer := state_q = O and (op = OP_TAX or op = OP_TAY or op = OP_TXA or
                                  op = OP_TYA or op = OP_TSX or op = OP_TXS);
      pull := (state_q = SD and op /= OP_JSR) or (state_q = PR and op = OP_RTI) or state_q = RL;
      push := (state_q = O and (op = OP_BRK or op = OP_PHA or op = OP_PHP)) or
              (state_q = SD and op = OP_JSR) or state_q = SH or (state_q = SL and op /= OP_JSR);
      -- Check the shared X selection directly, including idle phases.
      case state_q is
        when AH | PL | PH => expect_byte(alu_x, ql_q, "ALU X from QL");
        when BA => expect_byte(alu_x, pc_q(7 downto 0), "ALU X from PCL");
        when BF => expect_byte(alu_x, pc_q(15 downto 8), "ALU X from PCH");
        when others => expect_byte(alu_x, u, "ALU X from U");
      end case;
      -- Both RMW write bytes remain observable on a reset edge.
      if ((operand or modify) and reset_i = '0') or state_q = WO then
        assert instruction_q(branch_lo+2 downto branch_lo) = check_opcode(7 downto 5) and
               instruction_q(group_lo+1 downto group_lo) = check_opcode(1 downto 0)
          report "ALU consumed opcode bits from a different fetch" severity failure;
      end if;
      if operand and reset_i = '0' then
        if op /= OP_LDA and op /= OP_LDX and op /= OP_LDY then
          expect_byte(alu_y, data_i, "ALU memory operand");
        end if;
        a := to_integer(unsigned(u));
        b := to_integer(unsigned(data_i));
        cin := boolean'pos(p_q(0) = '1');
        decimal := p_q(3) = '1';
        case op is
          when OP_ADC | OP_SBC =>
            if op = OP_ADC then
              lo := (a mod 16) + (b mod 16) + cin;
              hi := a/16 + b/16 + boolean'pos(lo >= 16 or (decimal and lo >= 10));
              carry_out := hi >= 16 or (decimal and hi >= 10);
              zero := (a + b + cin) mod 256 = 0;
            else
              lo := (a mod 16) - (b mod 16) - (1 - cin);
              hi := a/16 - b/16 - boolean'pos(lo < 0);
              carry_out := hi >= 0;
              zero := (a - b - (1 - cin)) mod 256 = 0;
            end if;
            flag_byte := as_byte(16 * (hi mod 16) + (lo mod 16));
            overflow := bit_if(((u(7) = data_i(7)) = (op = OP_ADC)) and flag_byte(7) /= u(7));
            -- NMOS ADC samples N/V before high-digit correction and binary Z.
            -- SBC samples all flags before either decimal correction.
            expect_nz(flag_byte(7), zero);
            expect_carry(carry_out);
            assert v_we and alu_v = overflow and p_d(6) = overflow
              report "Incorrect ADC/SBC overflow for opcode " & to_hstring(check_opcode) severity failure;
            if decimal then
              if op = OP_ADC then
                if lo >= 10 then lo := lo + 6; end if;
                if hi >= 10 then hi := hi + 6; end if;
              else
                if lo < 0 then lo := lo - 6; end if;
                if hi < 0 then hi := hi - 6; end if;
              end if;
            end if;
            expect_byte(alu_value, as_byte(16 * (hi mod 16) + (lo mod 16)), "ADC/SBC writeback");
          when OP_CMP | OP_CPX | OP_CPY =>
            value := as_byte(a-b);
            expect_nz(value(7), value = x"00");
            expect_carry(a >= b);
          when OP_BIT =>
            assert nz_we and v_we and alu_z = bit_if((u and data_i) = x"00") and
                   p_d(1) = alu_z and p_d(7 downto 6) = data_i(7 downto 6)
              report "BIT must read Z from A AND memory and N/V from memory" severity failure;
          when OP_LDA | OP_LDX | OP_LDY | OP_ORA | OP_AND | OP_EOR =>
            case op is
              when OP_ORA => value := u or data_i;
              when OP_AND => value := u and data_i;
              when OP_EOR => value := u xor data_i;
              when others => value := data_i;
            end case;
            expect_byte(alu_value, value, "Operand writeback");
            expect_nz(value(7), value = x"00");
          when others => assert false report "Unexpected operation on the ALU read port" severity failure;
        end case;
      elsif modify and (reset_i = '0' or state_q = WO) then
        case op is
          when OP_ASL => value := u(6 downto 0) & '0';    expect_carry(u(7) = '1');
          when OP_ROL => value := u(6 downto 0) & p_q(0); expect_carry(u(7) = '1');
          when OP_LSR => value := '0' & u(7 downto 1);    expect_carry(u(0) = '1');
          when OP_ROR => value := p_q(0) & u(7 downto 1); expect_carry(u(0) = '1');
          when OP_INC | OP_INX | OP_INY => value := std_logic_vector(unsigned(u) + 1);
          when OP_DEC | OP_DEX | OP_DEY => value := std_logic_vector(unsigned(u) - 1);
          when others => assert false report "Unexpected operation on the ALU modify port" severity failure;
        end case;
        expect_byte(alu_value, value, "Modified byte");
        if state_q = WO and write_o = '1' then expect_byte(data_o, value, "Second RMW write"); end if;
        if reset_i = '0' then expect_nz(value(7), value = x"00"); end if;
      elsif transfer and reset_i = '0' then
        expect_byte(alu_y, r, "ALU transfer operand");
        expect_byte(alu_value, r, "Transfer writeback");
        if op /= OP_TXS then expect_nz(r(7), r = x"00"); end if;
      end if;

      if state_q = M and is_rmw(op) then
        if write_o = '1' then expect_byte(data_o, data_i, "First RMW write"); end if;
        if reset_i = '0' then expect_byte(alu_value, data_i, "RMW scratch write"); end if;
      end if;

      if reset_i = '0' then
        -- Reconstruct only live QL/page writes. A later address consumer
        -- detects an incorrect source, an omitted write, or a damaging
        -- overwrite. Writes after the last use may take arbitrary values.
        if state_q = AH or state_q = ZI or (state_q = PL and op /= OP_BRK) or
           state_q = PH or (state_q = IX and not operand) or
           ((state_q = M or state_q = WO) and is_rmw(op)) or
           state_q = BA or state_q = BF or state_q = RH then
          expect_byte(ql_q, expected_ql, "QL at address consumer");
        end if;
        if state_q = IX then
          assert page_q = expected_page
            report "IX consumed an incorrect page carry for opcode " & to_hstring(check_opcode)
            severity failure;
        end if;

        -- The indexed cycles simultaneously consume the raw low address,
        -- its page carry, and the independent pass-D high byte at H.
        indexed := (state_q = AH and (am = AM_ABX or am = AM_ABY)) or
                   (state_q = PH and am = AM_INY);
        high_data := indexed or (state_q = AH and op /= OP_JSR and (op /= OP_JMP or am = AM_IND)) or
                     (state_q = PH and am = AM_INX);
        if high_data or (state_q = PR and op = OP_PLA) then
          expect_byte(alu_value, data_i, "Pass-D writeback");
          if state_q = PR then expect_nz(data_i(7), data_i = x"00"); end if;
        end if;

        if indexed then
          total := to_integer(unsigned(expected_ql)) + to_integer(unsigned(r));
          expect_address(total, false, true);
          expected_ql := as_byte(total);
          expected_page := bit_if(total >= 256);
        elsif state_q = ZI then
          total := to_integer(unsigned(u)) + to_integer(unsigned(expected_ql));
          expect_address(total, false, false);
          expected_ql := as_byte(total);
        elsif state_q = IX and not operand then
          total := to_integer(unsigned(u)) + boolean'pos(expected_page = '1');
          expect_address(total, true, false);
          expect_byte(alu_value, as_byte(total), "Page correction");
        elsif state_q = PL and op /= OP_BRK then
          expect_address(to_integer(unsigned(expected_ql)) + 1, false, false);
        elsif state_q = BA then
          expect_address(to_integer(unsigned(pc_q(7 downto 0))) + to_integer(unsigned(expected_ql)), false, true);
        elsif state_q = BF then
          total := to_integer(unsigned(pc_q(15 downto 8))) + 1;
          if expected_ql(7) = '1' then total := total - 2; end if;
          expect_address(total, true, false);
        elsif pull then
          total := to_integer(unsigned(u)) + 1;
          expect_address(total, false, false);
          expect_byte(alu_value, as_byte(total), "Stack pull increment");
        elsif push then
          expect_byte(alu_value, std_logic_vector(unsigned(u) - 1), "Stack push decrement");
        elsif state_q = SL and op = OP_JSR and rf_we = '1' then
          expect_byte(alu_value, u, "JSR stack pointer hold");
        end if;
        if state_q = O or state_q = PL or state_q = RL then expected_ql := data_i; end if;
      end if;
    end if;
  end process;
  -- synthesis translate_on

  registers : process(clk_i)
    variable new_nmi : std_logic;
  begin
    if rising_edge(clk_i) then
      new_nmi := nmi_i and not nmi_last;
      nmi_last <= nmi_i;

      -- IX has precisely two predecessors, the low-byte additions in AH/PH.
      -- Other phases may overwrite this scratch bit after its last use.
      page_q <= alu_c;
      if ql_load then
        if ql_from_memory then ql_q <= data_i; else ql_q <= alu_raw; end if;
      end if;
      -- Reset restarts instruction sequencing. It does not cancel writes
      -- already presented by the current micro-operation.
      -- JMP indirect and RMW repeat the previous page, including IX correction.
      prev_adh <= request_addr(15 downto 8);
      pc_q(7 downto 0) <= pc_d(7 downto 0);
      if not pc_high_hold then pc_q(15 downto 8) <= pc_d(15 downto 8); end if;
      if nz_we then
        p_q(7) <= p_d(7);
        p_q(1) <= p_d(1);
      end if;
      if v_we then p_q(6) <= p_d(6); end if;
      p_q(5 downto 4) <= p_d(5 downto 4);
      if d_we then p_q(3) <= p_d(3); end if;
      if i_we then p_q(2) <= p_d(2); end if;
      if c_we then p_q(0) <= p_d(0); end if;

      reset_pending <= reset_i;
      if reset_i = '1' then state_q <= F; else state_q <= state_d; end if;

      -- The first released fetch installs HARD_RESET before O, refreshes
      -- both samples and clears the previous poll. The pending edge latch
      -- must not carry an old NMI across reset. Keep tracking the input.
      if state_q = F then entry_q <= entry_d; end if;
      sampled_irq <= irq_i and not p_q(2);
      sampled_nmi <= nmi_pending or new_nmi;
      if reset_i = '1' then nmi_pending <= '0';
      elsif state_q = F and take_nmi = '1' then nmi_pending <= new_nmi;
      elsif new_nmi = '1' then nmi_pending <= '1';
      end if;
      case poll_ctl is
        when CLEAR   => take_irq <= '0'; take_nmi <= '0';
        when SAMPLE  => take_irq <= sampled_irq; take_nmi <= sampled_nmi;
        when AUGMENT => take_irq <= take_irq or sampled_irq;
                        take_nmi <= take_nmi or sampled_nmi;
        when KEEP    => null;
      end case;
    end if;
  end process;
end architecture;
