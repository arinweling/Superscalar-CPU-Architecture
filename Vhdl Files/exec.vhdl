library ieee;
use ieee.std_logic_1164.all;

entity exec_stage is
  generic (
    OPW       : positive := 4;           -- opcode width  (matches your ALU)
    TAG_WIDTH : positive := 6            -- tag width carried on WB bus
  );
  port (
    clk, rst : in  std_logic;

    -------------------------------------------------------------------------
    --  INPUTS FROM ISSUE STAGE  (two ALUs + one MEM lane)
    -------------------------------------------------------------------------
    -- ALU‑lane‑0
    alu0_valid   : in std_logic;
    alu0_op      : in std_logic_vector(OPW-1 downto 0);
    alu0_src1    : in std_logic_vector(15 downto 0);
    alu0_src2    : in std_logic_vector(15 downto 0);
    alu0_dst_tag : in std_logic_vector(TAG_WIDTH-1 downto 0);

    -- ALU‑lane‑1
    alu1_valid   : in std_logic;
    alu1_op      : in std_logic_vector(OPW-1 downto 0);
    alu1_src1    : in std_logic_vector(15 downto 0);
    alu1_src2    : in std_logic_vector(15 downto 0);
    alu1_dst_tag : in std_logic_vector(TAG_WIDTH-1 downto 0);

    -- MEM lane (placeholder)
    mem_valid    : in std_logic;
    mem_dst_tag  : in std_logic_vector(TAG_WIDTH-1 downto 0);
    -- TODO: add mem_op, address, store_data … when the memory pipeline is ready

    -------------------------------------------------------------------------
    --  BROADCAST TO THE RS / PRF  (matches wb_val & wb_bus in RS code)
    -------------------------------------------------------------------------
    wb_val : out std_logic_vector(2 downto 0);          -- lane 2 .. 0
    wb_bus : out std_logic_vector(3*22-1 downto 0)      -- three 20‑bit lanes
  );
end entity exec_stage;

architecture rtl of exec_stage is
  ---------------------------------------------------------------------------
  --  COMPONENT DECLARATION  (verbatim from your project)
  ---------------------------------------------------------------------------
  component alu is
    port ( alu_s3,alu_op   : in  std_logic_vector(3 downto 0);
           alu_a, alu_b : in  std_logic_vector(15 downto 0);
           alu_c   : out std_logic_vector(15 downto 0);
           alu_zero: out std_logic );
  end component;

  ---------------------------------------------------------------------------
  --  INTERNAL SIGNALS
  ---------------------------------------------------------------------------
  signal alu0_res, alu1_res : std_logic_vector(15 downto 0);
  signal alu0_zero, alu1_zero : std_logic;   -- unused here but kept for completeness
begin
  ---------------------------------------------------------------------------
  --  ALU INSTANCES
  ---------------------------------------------------------------------------
  alu0_u : alu
    port map (
		alu_s3   => "0011",
      alu_op   => alu0_op,
      alu_a    => alu0_src1,
      alu_b    => alu0_src2,
      alu_c    => alu0_res,
      alu_zero => alu0_zero
    );

  alu1_u : alu
    port map (
		alu_s3   => "0011",
      alu_op   => alu1_op,
      alu_a    => alu1_src1,
      alu_b    => alu1_src2,
      alu_c    => alu1_res,
      alu_zero => alu1_zero
    );

  ---------------------------------------------------------------------------
  --  WRITE‑BACK BUS REGISTRATION
  --  0 : ALU‑lane‑0   (bits 21 ..  0)
  --  1 : ALU‑lane‑1   (bits 43 .. 22)
  --  2 : MEM‑lane     (bits 65 .. 44)
  ---------------------------------------------------------------------------
  wb_proc : process (clk)
  begin
    if rising_edge(clk) then
      -----------------------------------------------------------------------
      -- default (inactive)
      -----------------------------------------------------------------------
      wb_val <= (others => '0');
      wb_bus <= (others => '0');

      -----------------------------------------------------------------------
      -- lane‑0  (ALU‑0)
      -----------------------------------------------------------------------
      if alu0_valid = '1' then
        wb_val(0) <= '1';
        wb_bus(21 downto 0) <= alu0_dst_tag & alu0_res;     -- tag[19:16] & value
      end if;

      -----------------------------------------------------------------------
      -- lane‑1  (ALU‑1)
      -----------------------------------------------------------------------
      if alu1_valid = '1' then
        wb_val(1) <= '1';
        wb_bus(43 downto 22) <= alu1_dst_tag & alu1_res;
      end if;

      -----------------------------------------------------------------------
      -- lane‑2  (MEM)  – fill in real value once the memory unit is ready
      -----------------------------------------------------------------------
      if mem_valid = '1' then
        wb_val(2) <= '1';
        -- TODO: replace (others=>'0') with the 16‑bit memory result
        wb_bus(65 downto 44) <= mem_dst_tag & "1111111111111111";
      end if;
    end if;
  end process;

end architecture rtl;
