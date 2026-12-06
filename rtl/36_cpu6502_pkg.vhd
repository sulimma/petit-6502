library ieee;
use ieee.std_logic_1164.all;

package cpu6502_pkg is
  subtype byte_t is std_logic_vector(7 downto 0);
  type op_t is (
    OP_ADC, OP_AND, OP_ASL, OP_BCC, OP_BCS, OP_BEQ, OP_BIT, OP_BMI,
    OP_BNE, OP_BPL, OP_BRK, OP_BVC, OP_BVS, OP_CLC, OP_CLD, OP_CLI,
    OP_CLV, OP_CMP, OP_CPX, OP_CPY, OP_DEC, OP_DEX, OP_DEY, OP_EOR,
    OP_INC, OP_INX, OP_INY, OP_JMP, OP_JSR, OP_LDA, OP_LDX, OP_LDY,
    OP_LSR, OP_NOP, OP_ORA, OP_PHA, OP_PHP, OP_PLA, OP_PLP, OP_ROL,
    OP_ROR, OP_RTI, OP_RTS, OP_SBC, OP_SEC, OP_SED, OP_SEI, OP_STA,
    OP_STX, OP_STY, OP_TAX, OP_TAY, OP_TSX, OP_TXA, OP_TXS, OP_TYA,
    OP_ILL
  );
  type addr_mode_t is (AM_IMP, AM_ACC, AM_IMM, AM_ZP, AM_ZPX, AM_ZPY,
                       AM_ABS, AM_ABX, AM_ABY, AM_INX, AM_INY, AM_IND, AM_REL);
  type alu_fn_t is (ALU_PASS_X, ALU_PASS_Y, ALU_ADD, ALU_SUB, ALU_CMP,
                    ALU_INC, ALU_DEC, ALU_AND, ALU_OR, ALU_XOR,
                    ALU_ASL, ALU_ROL, ALU_LSR, ALU_ROR);

  function decode_op(code : byte_t) return op_t;
  function decode_mode(code : byte_t) return addr_mode_t;
  function is_store(op : op_t) return boolean;
  -- Includes the accumulator forms. The controller handles AM_ACC in O.
  function is_rmw(op : op_t) return boolean;
  function is_branch(op : op_t) return boolean;
end package;
