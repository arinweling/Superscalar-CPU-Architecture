library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use ieee.std_logic_textio.all;

-------------------------------------------------------------------------------
-- Dual‑word read / single‑word write memory
--   • Mem_Add      : base address of the *first* word to read
--   • Mem_Out0     : word  at Mem_Add
--   • Mem_Out1     : word  at Mem_Add + 1
--   • Writes are unchanged (one 16‑bit word when Mem_write = ’1’)
-------------------------------------------------------------------------------
entity Memory2Way is
  port (
    Mem_Add       : in  std_logic_vector(15 downto 0);
    Mem_Data_in   : in  std_logic_vector(15 downto 0);
    Mem_write     : in  std_logic;
    clk, rst  : in  std_logic;
    Mem_Out0      : out std_logic_vector(15 downto 0);
    Mem_Out1      : out std_logic_vector(15 downto 0)
  );
end entity Memory2Way;

architecture behv of Memory2Way is
  -- 500 × 16‑bit storage
  type mem_t is array (0 to 499) of std_logic_vector(15 downto 0);
--  signal mem_data : mem_t := (others => (others => '0'));

  ---------------------------------------------------------------------------
  --  optional initialisation from a text file (exactly like your original)
  ---------------------------------------------------------------------------
  type Memory_data_type is Array (0 to 500) of std_logic_vector(15 downto 0);
   signal memm_data,mem_data,init_data : Memory_data_type := (others=>"0000000000000000");
	impure function init_mem return Memory_data_type is
		file text_file : text open read_mode is "C:\Users\Arin Weling\Desktop\Apple M69 Pro Max\Apple M69 Pro Max\txt files\Memory.txt";
		variable text_line : line;
		variable mem_content : Memory_data_type;
		begin
			for i in 0 to 500 loop
				readline(text_file, text_line);
				read(text_line, mem_content(i));
			end loop;	
		return mem_content;
	end function;
--  impure function init_mem return mem_t is
--    file txt : text open read_mode is
--      "C:\Users\Arin Weling\Desktop\Apple M69 Pro Max\Apple M69 Pro Max\txt files\Memory.txt";
--    variable ln  : line;
--    variable tmp : mem_t;
--  begin
--    for i in 0 to 499 loop
--      readline(txt, ln);
--      read(ln, tmp(i));
--    end loop;
--    return tmp;
--  end function;
begin
init_data<=init_mem;
  -- initialise once at reset
--  reset_proc : process(rst,clk)
--  begin
--      if rst = '1' then
--        mem_data <= init_data;
--      end if;
--  end process;

  ---------------------------------------------------------------------------
  -- synchronous single‑word write
  ---------------------------------------------------------------------------
  write_proc : process(clk)
  begin
    if rising_edge(clk) then
      if rst = '0' and Mem_write = '1' then
        mem_data(to_integer(unsigned(Mem_Add))) <= Mem_Data_in;
		 elsif rst='1' then
        mem_data <= init_data;
      end if;
		end if;
  
  end process;

  ---------------------------------------------------------------------------
  -- asynchronous dual‑word read  (combinational)
  ---------------------------------------------------------------------------
  Mem_Out0 <= mem_data(to_integer(unsigned(Mem_Add)));
  Mem_Out1 <= mem_data(to_integer(unsigned(Mem_Add)) + 1);

end architecture behv;
