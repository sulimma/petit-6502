library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library unisim;
use unisim.vcomponents.all;

use work.cpu6502_pkg.all;

entity cpu6502_rf is
  generic (
    G_RF_STYLE : string := "packed"
  );
  port (
    clk_i : in  std_logic;
    we_i  : in  std_logic;
    ra_i  : in  std_logic_vector(2 downto 0);
    wa_i  : in  std_logic_vector(2 downto 0);
    wd_i  : in  byte_t;
    r_o   : out byte_t;
    u_o   : out byte_t
  );
end entity;

architecture rtl of cpu6502_rf is
  -- Live registers: A, S, Y, X, H, T. The FPGA configuration clears
  -- every row. CPU reset does not guarantee an initial value for S.
  type reg_array_t is array (0 to 7) of byte_t;
begin
  assert G_RF_STYLE = "packed" or G_RF_STYLE = "inferred" or G_RF_STYLE = "ff"
    report "cpu6502_rf: G_RF_STYLE must be packed, inferred or ff"
    severity failure;

  g_packed : if G_RF_STYLE = "packed" generate
    signal read_addr, write_addr : std_logic_vector(4 downto 0);
  begin
    read_addr  <= "00" & ra_i;
    write_addr <= "00" & wa_i;

    -- ADDRH writes all eight lanes. A..D read the independent address.
    -- E..H expose the old byte at WA until the enabled rising clock edge.
    -- The documented defaults for INIT_A through INIT_H are all zero.
    bank : RAM32M16
      port map (
        WCLK => clk_i, WE => we_i,
        ADDRA => read_addr, ADDRB => read_addr,
        ADDRC => read_addr, ADDRD => read_addr,
        ADDRE => write_addr, ADDRF => write_addr,
        ADDRG => write_addr, ADDRH => write_addr,
        DIA => wd_i(1 downto 0), DIE => wd_i(1 downto 0),
        DIB => wd_i(3 downto 2), DIF => wd_i(3 downto 2),
        DIC => wd_i(5 downto 4), DIG => wd_i(5 downto 4),
        DID => wd_i(7 downto 6), DIH => wd_i(7 downto 6),
        DOA => r_o(1 downto 0), DOE => u_o(1 downto 0),
        DOB => r_o(3 downto 2), DOF => u_o(3 downto 2),
        DOC => r_o(5 downto 4), DOG => u_o(5 downto 4),
        DOD => r_o(7 downto 6), DOH => u_o(7 downto 6)
      );
  end generate;

  g_inferred : if G_RF_STYLE = "inferred" generate
    signal regs : reg_array_t := (others => (others => '0'));
    attribute ram_style : string;
    attribute ram_style of regs : signal is "distributed";
  begin
    process (clk_i)
    begin
      if rising_edge(clk_i) then
        if we_i = '1' then
          regs(to_integer(unsigned(wa_i))) <= wd_i;
        end if;
      end if;
    end process;

    r_o <= regs(to_integer(unsigned(ra_i)));
    u_o <= regs(to_integer(unsigned(wa_i)));
  end generate;

  g_ff : if G_RF_STYLE = "ff" generate
    signal regs : reg_array_t := (others => (others => '0'));
    attribute ram_style : string;
    attribute ram_style of regs : signal is "registers";
  begin
    g_row : for i in regs'range generate
      process (clk_i)
      begin
        if rising_edge(clk_i) then
          if we_i = '1' and unsigned(wa_i) = to_unsigned(i, wa_i'length) then
            regs(i) <= wd_i;
          end if;
        end if;
      end process;
    end generate;

    r_o <= regs(to_integer(unsigned(ra_i)));
    u_o <= regs(to_integer(unsigned(wa_i)));
  end generate;
end architecture;
