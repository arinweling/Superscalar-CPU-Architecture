-------------------------------------------------------------------------------
--  2‑Way Instruction‑Fetch / Decode / Dispatch Top‑Level  (single memory)
--  ------------------------------------------------------------------------
--  * Uses ONE instance of the new dual‑word‑read memory (Memory2Way).
--  * Fetches two consecutive 16‑bit instructions (instA = PC, instB = PC+1)
--    each cycle and hands them to the Reservation‑Station.
--  * PC advances by 2 when the RS is not stalling.
-------------------------------------------------------------------------------
library ieee;
use work.all;
use ieee.std_logic_1164.all;
entity Full_Adder_new is
   port (A, B,Cin: in std_logic; S, Cout: out std_logic);
end entity Full_Adder_new;

architecture Equations of Full_Adder_new is
begin
   S <= (A xor B xor Cin);
   Cout <= (A and B)or(B and Cin)or(A and Cin);
end Equations;
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity FetchDecodeRS_Top is
  generic (
    ISSUE_WIDTH : positive := 2;      -- must stay 2 for this module
    RS_SIZE     : positive := 16;
    REG_COUNT   : positive := 8;
    TAG_WIDTH   : positive := 6;
    OPW         : positive := 4
  );
  port (
    clk    : in  std_logic;
    rst    : in  std_logic;
	 rs_stall: in std_logic;
	 disp_valid : out std_logic_vector(ISSUE_WIDTH-1 downto 0);
	 disp_instr : out std_logic_vector((16*ISSUE_WIDTH)-1 downto 0);
	 spec_ins : out std_logic_vector(1 downto 0);
	 pc_out : out std_logic_vector(15 downto 0);
	 	  branch_tag:in std_logic_vector(5 downto 0);
	  branch_dec:in std_logic;
	  branch_addr:in std_logic_vector(15 downto 0)
  );
end entity;

architecture rtl of FetchDecodeRS_Top is

  ---------------------------------------------------------------------------
  --  COMPONENT DECLARATIONS
  ---------------------------------------------------------------------------
  component Memory2Way is
    port (
      Mem_Add      : in  std_logic_vector(15 downto 0);
      Mem_Data_in  : in  std_logic_vector(15 downto 0);
      Mem_write    : in  std_logic;
      clk, rst : in  std_logic;
      Mem_Out0     : out std_logic_vector(15 downto 0);
      Mem_Out1     : out std_logic_vector(15 downto 0)
    );
  end component;

  component Full_Adder_new is
   port (A, B,Cin: in std_logic; S, Cout: out std_logic);
end component Full_Adder_new;
component left_shifter is 
	port (in_ls:in std_logic_vector(15 downto 0);
			out_ls:out std_logic_vector(15 downto 0));
end component left_shifter;


  ---------------------------------------------------------------------------
  --  INTERNAL SIGNALS
  ---------------------------------------------------------------------------
  signal pc              : std_logic_vector(15 downto 0) := (others=>'0');
  signal next_pc         : std_logic_vector(15 downto 0):=(others=>'0');
  signal branch_adr: std_logic_vector(15 downto 0);

  signal mem_addr        : std_logic_vector(15 downto 0);
  signal instA, instB    : std_logic_vector(15 downto 0);

  signal disp_valid_s    : std_logic_vector(1 downto 0);
  signal ls_in,ls_out,alu_a,alu_b,alu_c_add: std_logic_vector(15 downto 0):="0000000000000000";
  signal carry_a :std_logic_vector(16 downto 0):="00000000000000000";
  signal spec_i : std_logic_vector(1 downto 0);


  -- zero constants for placeholder busses
  constant Z32 : std_logic_vector(31 downto 0) := (others => '0');
  constant Z16 : std_logic_vector(15 downto 0) := (others => '0');
  constant Z8  : std_logic_vector(7  downto 0) := (others => '0');
  constant Z3  : std_logic_vector(2  downto 0) := (others => '0');

begin
add_total:for i in 0 to 15 generate
	s_1:Full_Adder_new port map(alu_a(i),alu_b(i),carry_a(i),alu_c_add(i),carry_a(i+1));
end generate;
ls: left_shifter port map(ls_in,ls_out);
alu_a<=pc;
pc_out<=pc;
next_pc<=alu_c_add;
spec_ins<= spec_i;
  -------------------------------------------------------------------------
  --  PROGRAM COUNTER
  -------------------------------------------------------------------------
  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        pc <= (others => '0');
		else
		if branch_dec = '0' then
		pc<=branch_addr;
		else
		if instA(15 downto 12) = "1100" then
			ls_in<="0000000000" & instA(5 downto 0);
			alu_b<=ls_out;
			if instB(15 downto 12) = "1100" then
				spec_i<="11";
			else
				spec_i<="01";
			end if;
		elsif instB(15 downto 12) = "1100" then
		   ls_in<="0000000000" & instB(5 downto 0);
			alu_b<=ls_out;
			spec_i<="10";
		else
		spec_i<="00";
		alu_b<="0000000000000010";
		end if;
		pc <= next_pc;
		end if;
		
--      elsif rs_stall = '0' then
        
      end if;
    end if;
  end process;
--  next_pc <= pc + 2;

  -------------------------------------------------------------------------
  --  SINGLE MEMORY2WAY INSTANCE
  -------------------------------------------------------------------------
  mem_addr <= pc;

  U_IMEM : Memory2Way
    port map (
      Mem_Add     => mem_addr,
      Mem_Data_in => (others => '0'),
      Mem_write   => '0',
      clk       => clk,
      rst       => rst,
      Mem_Out0    => instA,
      Mem_Out1    => instB
    );

  -------------------------------------------------------------------------
  --  DECODE + DISPATCH
  -------------------------------------------------------------------------
--  disp_valid_s <= rs_stall & rs_stall;
--  disp_valid <= not("11" and disp_valid_s);
	disp_valid<="11";
  disp_instr<= instB & instA;

  
 

end architecture rtl;
