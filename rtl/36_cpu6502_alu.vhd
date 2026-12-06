library ieee;
use ieee.std_logic_1164.all;

library unisim;
use unisim.vcomponents.all;

use work.cpu6502_pkg.all;

entity cpu6502_alu is
  port (
    aaa_i                    : in  std_logic_vector(2 downto 0); -- opcode(7:5)
    cc_i                     : in  std_logic_vector(1 downto 0); -- opcode(1:0)
    read_i, modify_i         : in  boolean;
    transfer_i, up_i, down_i : in  boolean;
    x_i, y_i, d_i            : in  byte_t;
    carry_i, decimal_i       : in  std_logic;
    pass_d_i                 : in  std_logic;
    result_o, raw_o          : out byte_t;
    c_o, v_o, n_o, z_o       : out std_logic
  );
end entity;

architecture rtl of cpu6502_alu is
  subtype mode_t is std_logic_vector(2 downto 0);
  subtype group_t is std_logic_vector(1 downto 0);
  subtype nibble_t is std_logic_vector(3 downto 0);

  constant SRC_D     : group_t := "00";
  constant SRC_ARITH : group_t := "01";
  constant SRC_LEFT  : group_t := "10";
  constant SRC_RIGHT : group_t := "11";

  function correct_digit(value : nibble_t; plus_six, minus_six : std_logic)
    return nibble_t is
    variable corrected : nibble_t;
  begin
    corrected(0) := value(0);
    corrected(1) := value(1) xor (plus_six or minus_six);
    corrected(2) := value(2) xor ((plus_six and not value(1)) or
                                  (minus_six and value(1)));
    corrected(3) := value(3) xor ((plus_six and (value(1) or value(2))) or
                                  (minus_six and not (value(1) and value(2))));
    return corrected;
  end function;

  signal mode                    : mode_t;
  signal read_logic, read_compare, modifying_count, shift, count_down : boolean;
  signal source                  : group_t;
  signal carry_in, high_carry_in : std_logic;
  signal propagate, generate_bit : byte_t;
  signal raw, carry, arithmetic  : byte_t;
  signal dec_add, dec_sub        : std_logic;
  signal low_ten, high_ten       : std_logic;
  signal fill                    : std_logic;
  signal left_word, right_word   : byte_t;
  signal result_word             : byte_t;
  signal adjust_decimal          : std_logic;
begin
  -- The consumer supplies the cycle. During a read, aaa=000/001 selects
  -- OR/AND (including BIT), 010 is EOR, 011 is ADC, and 11x subtracts.
  -- Loads take D, so the carry chain is free throughout the 10x read group.
  read_logic   <= read_i and aaa_i(2 downto 1) = "00";
  read_compare <= read_i and aaa_i(2) = '1' and (aaa_i(0) = '0' or cc_i(0) = '0');

  -- Only accumulator/memory shifts and register/memory counts can modify.
  -- For the counts, bit 5 identifies INC/INX, and bit 6 with bit 1 clear
  -- identifies INY. DEC, DEX and DEY take the other direction.
  shift           <= modify_i and aaa_i(2) = '0';
  modifying_count <= modify_i and aaa_i(2) = '1';
  count_down      <= down_i or (modifying_count and aaa_i(0) = '0' and
                                (aaa_i(1) = '0' or cc_i(1) = '1'));

  -- Modes 110 and 111 use the same per-bit truth tables as arithmetic.
  -- Zero CI and DI keep all carries low, so O is exactly S for OR/AND.
  -- BIT uses AND for Z, while N and V come from the operand in the core.
  mode(2) <= '1' when transfer_i or read_logic or (read_i and aaa_i = "010") else '0';
  mode(1) <= '1' when read_logic or modifying_count or up_i or down_i else '0';
  mode(0) <= '1' when transfer_i or count_down or (read_i and aaa_i(2) = '1') or
                       (read_logic and aaa_i(0) = '1') else '0';
  carry_in <= '0' when count_down or read_logic else
              '1' when up_i or modifying_count or read_compare else carry_i;

  -- AH/PH write D and use the raw adder for an indexed address in parallel.
  source <= SRC_D when pass_d_i = '1' else
            SRC_RIGHT when shift and aaa_i(1) = '1' else
            SRC_LEFT when shift else SRC_ARITH;

  make_adder : for i in 0 to 7 generate
    -- I0=X, I1=Y, I4..I2=mode, I5=1. Each hex digit is a two-input
    -- truth table. O6 supplies S, O5 supplies DI to the same carry stage.
    -- mode        000  001  010         011  100  101     110  111
    -- operation   ADD  SUB  PASS_X/INC  DEC  XOR  PASS_Y  OR   AND
    -- S           X^Y  X~^Y X           ~X   X^Y  Y       X|Y  X&Y
    -- DI          X    X    0           1    0    0       0    0
    bit_lut : LUT6_2
      generic map (INIT => X"8EC65A960000F0AA")
      port map (I0 => x_i(i), I1 => y_i(i), I2 => mode(0), I3 => mode(1),
                I4 => mode(2), I5 => '1', O5 => generate_bit(i), O6 => propagate(i));
  end generate;

  adder : CARRY8
    generic map (CARRY_TYPE => "DUAL_CY4")
    port map (CI => carry_in, CI_TOP => high_carry_in, S => propagate,
              DI => generate_bit, O => raw, CO => carry);

  -- The CPU enables decimal_i only on operand reads. Bit 0 separates
  -- SBC from CPX, whose aaa is also 111 and which always compares in binary.
  adjust_decimal <= decimal_i and aaa_i(1) and aaa_i(0) and cc_i(0);
  dec_add <= adjust_decimal and not aaa_i(2);
  dec_sub <= adjust_decimal and aaa_i(2);
  -- Five-bit digit sum >= 10, including sums >= 16 from invalid BCD digits.
  low_ten  <= carry(3) or (raw(3) and (raw(2) or raw(1)));
  high_ten <= carry(7) or (raw(7) and (raw(6) or raw(5)));
  high_carry_in <= carry(3) or (dec_add and low_ten);

  arithmetic(3 downto 0) <= correct_digit(raw(3 downto 0), dec_add and low_ten,
                                          dec_sub and not carry(3));
  arithmetic(7 downto 4) <= correct_digit(raw(7 downto 4), dec_add and high_ten,
                                          dec_sub and not carry(7));
  raw_o <= raw;

  fill       <= carry_i and aaa_i(0); -- only observed for shifts, bit 5 selects rotate
  left_word  <= x_i(6 downto 0) & fill;
  right_word <= fill & x_i(7 downto 1);

  -- The two select bits and four data inputs fit in one LUT6 per bit.
  with source select result_word <=
    d_i        when SRC_D,
    arithmetic when SRC_ARITH,
    left_word  when SRC_LEFT,
    right_word when others;
  result_o <= result_word;

  -- Only opcodes that write each status bit commit it in the controller.
  -- Decimal ADC samples N/V before the final high-digit adjustment. Its Z
  -- is the binary byte-zero flag: if decimal changes the carry into bit 4,
  -- the uncorrected low nibble is already nonzero ($A..$F).
  n_o <= raw(7) when adjust_decimal = '1' else result_word(7);
  z_o <= '1' when (adjust_decimal = '1' and raw = X"00") or
                  (adjust_decimal = '0' and result_word = X"00") else '0';
  -- V is committed for ADC/SBC. The other carry consumers are address adds,
  -- comparisons and shifts. INC/DEC and logical operations discard carry.
  v_o <= carry(6) xor carry(7);
  c_o <= high_ten when dec_add = '1' else
         x_i(0) when shift and aaa_i(1) = '1' else
         x_i(7) when shift else carry(7);
end architecture;
