library ieee;
use ieee.std_logic_1164.all;

-- Alternative body for the cpu6502_pkg declaration. The instruction format
-- is aaa_bbb_cc. In group 01, aaa picks the operation and bbb the mode.
-- Groups 00 and 10 also contain the stack, flag and transfer instructions.
package body cpu6502_pkg is
  subtype field_t is std_logic_vector(2 downto 0);

  function group01_op(aaa : field_t) return op_t is
  begin
    case aaa is
      when "000" => return OP_ORA;
      when "001" => return OP_AND;
      when "010" => return OP_EOR;
      when "011" => return OP_ADC;
      when "100" => return OP_STA;
      when "101" => return OP_LDA;
      when "110" => return OP_CMP;
      when "111" => return OP_SBC;
      when others => return OP_ILL;
    end case;
  end function;

  function group10_op(aaa : field_t) return op_t is
  begin
    case aaa is
      when "000" => return OP_ASL;
      when "001" => return OP_ROL;
      when "010" => return OP_LSR;
      when "011" => return OP_ROR;
      when "100" => return OP_STX;
      when "101" => return OP_LDX;
      when "110" => return OP_DEC;
      when "111" => return OP_INC;
      when others => return OP_ILL;
    end case;
  end function;

  function decode_op(code : byte_t) return op_t is
    constant aaa : field_t := code(7 downto 5);
    constant bbb : field_t := code(4 downto 2);
  begin
    case code(1 downto 0) is
      when "01" =>
        if aaa = "100" and bbb = "010" then return OP_ILL; end if;
        return group01_op(aaa);

      when "10" =>
        case bbb is
          when "001" | "011" | "101" => return group10_op(aaa);
          when "111" =>
            if aaa /= "100" then return group10_op(aaa); end if;
          when "000" =>
            if aaa = "101" then return OP_LDX; end if;
          when "010" =>
            if aaa(2) = '0' then return group10_op(aaa); end if;
            case aaa is
              when "100" => return OP_TXA;
              when "101" => return OP_TAX;
              when "110" => return OP_DEX;
              when "111" => return OP_NOP;
              when others => null;
            end case;
          when "110" =>
            case aaa is
              when "100" => return OP_TXS;
              when "101" => return OP_TSX;
              when others => null;
            end case;
          when others => null;
        end case;

      when "00" =>
        case bbb is
          when "000" =>
            case aaa is
              when "000" => return OP_BRK;
              when "001" => return OP_JSR;
              when "010" => return OP_RTI;
              when "011" => return OP_RTS;
              when "101" => return OP_LDY;
              when "110" => return OP_CPY;
              when "111" => return OP_CPX;
              when others => null;
            end case;
          when "001" | "011" =>
            case aaa is
              when "001" => return OP_BIT;
              when "010" | "011" =>
                if bbb = "011" then return OP_JMP; end if;
              when "100" => return OP_STY;
              when "101" => return OP_LDY;
              when "110" => return OP_CPY;
              when "111" => return OP_CPX;
              when others => null;
            end case;
          when "010" =>
            case aaa is
              when "000" => return OP_PHP;
              when "001" => return OP_PLP;
              when "010" => return OP_PHA;
              when "011" => return OP_PLA;
              when "100" => return OP_DEY;
              when "101" => return OP_TAY;
              when "110" => return OP_INY;
              when "111" => return OP_INX;
              when others => null;
            end case;
          when "100" =>
            case aaa is
              when "000" => return OP_BPL;
              when "001" => return OP_BMI;
              when "010" => return OP_BVC;
              when "011" => return OP_BVS;
              when "100" => return OP_BCC;
              when "101" => return OP_BCS;
              when "110" => return OP_BNE;
              when "111" => return OP_BEQ;
              when others => null;
            end case;
          when "101" | "111" =>
            if aaa = "101" then return OP_LDY; end if;
            if aaa = "100" and bbb = "101" then return OP_STY; end if;
          when "110" =>
            case aaa is
              when "000" => return OP_CLC;
              when "001" => return OP_SEC;
              when "010" => return OP_CLI;
              when "011" => return OP_SEI;
              when "100" => return OP_TYA;
              when "101" => return OP_CLV;
              when "110" => return OP_CLD;
              when "111" => return OP_SED;
              when others => null;
            end case;
          when others => null;
        end case;
      when others => null;
    end case;
    return OP_ILL;
  end function;

  function decode_mode(code : byte_t) return addr_mode_t is
    constant aaa : field_t := code(7 downto 5);
    constant bbb : field_t := code(4 downto 2);
  begin
    case code(1 downto 0) is
      when "01" =>
        case bbb is
          when "000" => return AM_INX;
          when "001" => return AM_ZP;
          when "010" =>
            if aaa /= "100" then return AM_IMM; end if;
          when "011" => return AM_ABS;
          when "100" => return AM_INY;
          when "101" => return AM_ZPX;
          when "110" => return AM_ABY;
          when "111" => return AM_ABX;
          when others => null;
        end case;

      when "10" =>
        case bbb is
          when "000" =>
            if aaa = "101" then return AM_IMM; end if;
          when "001" => return AM_ZP;
          when "010" =>
            if aaa(2) = '0' then return AM_ACC; end if;
          when "011" => return AM_ABS;
          when "101" =>
            if aaa(2 downto 1) = "10" then return AM_ZPY; end if;
            return AM_ZPX;
          when "111" =>
            if aaa = "101" then return AM_ABY; end if;
            if aaa /= "100" then return AM_ABX; end if;
          when others => null;
        end case;

      when "00" =>
        case bbb is
          when "000" =>
            if aaa = "001" then return AM_ABS; end if;
            if aaa(2) = '1' and aaa /= "100" then return AM_IMM; end if;
          when "001" =>
            if aaa = "001" or aaa(2) = '1' then return AM_ZP; end if;
          when "011" =>
            if aaa = "011" then return AM_IND; end if;
            if aaa /= "000" then return AM_ABS; end if;
          when "100" => return AM_REL;
          when "101" =>
            if aaa(2 downto 1) = "10" then return AM_ZPX; end if;
          when "111" =>
            if aaa = "101" then return AM_ABX; end if;
          when others => null;
        end case;
      when others => null;
    end case;
    return AM_IMP;
  end function;

  function is_store(op : op_t) return boolean is
  begin
    return op = OP_STA or op = OP_STX or op = OP_STY;
  end function;

  function is_rmw(op : op_t) return boolean is
  begin
    return op = OP_ASL or op = OP_ROL or op = OP_LSR or op = OP_ROR or
           op = OP_DEC or op = OP_INC;
  end function;

  function is_branch(op : op_t) return boolean is
  begin
    return op = OP_BPL or op = OP_BMI or op = OP_BVC or op = OP_BVS or
           op = OP_BCC or op = OP_BCS or op = OP_BNE or op = OP_BEQ;
  end function;
end package body;
