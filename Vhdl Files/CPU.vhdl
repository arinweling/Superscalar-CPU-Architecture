library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity CPU is
	port(clock,reset:in std_logic);
end entity CPU;

architecture bhv of CPU is
component rob_core is
  generic (
    ISSUE_W  : positive := 2;        -- max inserts / cycle
    RETIRE_W : positive := 1;        -- max retires / cycle
    ROB_SZ   : positive := 32;       -- power‑of‑two preferred
    TAG_W    : positive := 6;        -- PRN width  (64 phys regs)
    LOG_W    : positive := 3         -- logical reg width (ARCH_COUNT ≤ 32)
  );
  port (
    clk, rst : in std_logic;

    -------------------------------------------------------------------------
    --  INSERT  (one entry per dispatched instruction)
    -------------------------------------------------------------------------
    ins_val  : in  std_logic_vector(ISSUE_W-1 downto 0);
    ins_tag  : in  std_logic_vector(ISSUE_W*TAG_W-1 downto 0);
    ins_dst  : in  std_logic_vector(ISSUE_W*LOG_W-1 downto 0);
    ins_spec : in  std_logic_vector(ISSUE_W-1 downto 0);
    rob_full : buffer std_logic;

    -------------------------------------------------------------------------
    --  WRITE‑BACK broadcast (3 execution lanes)
    -------------------------------------------------------------------------
    wb_val : in std_logic_vector(2 downto 0);
    wb_tag : in std_logic_vector(3*22-1 downto 0);

    -------------------------------------------------------------------------
    --  BRANCH RESOLUTION
    -------------------------------------------------------------------------
    br_state : in std_logic_vector(1 downto 0);  -- "01" OK, "10" mis‑pred

    -------------------------------------------------------------------------
    --  RETIRE to PRF / free‑list
    -------------------------------------------------------------------------
    retire_val  : out std_logic;
    retire_tag  : out std_logic_vector(RETIRE_W*TAG_W-1 downto 0);
    retire_dst  : out std_logic_vector(RETIRE_W*LOG_W-1 downto 0);

    rob_empty : out std_logic;
	 beq_spec:in std_logic;
	 branch_tag: out std_logic_vector(5 downto 0);
	 branch_dec: out std_logic
  );
end component rob_core;

component FetchDecodeRS_Top is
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
	 pc_out: out std_logic_vector(15 downto 0);
	 	  branch_tag:in std_logic_vector(5 downto 0);
	  branch_dec:in std_logic;
	  branch_addr: in std_logic_vector(15 downto 0)
  );
end component FetchDecodeRS_Top ;
component RS_PRF_TOP is
  generic (
	 TAG_WIDTH     : positive := 6;
    ISSUE_WIDTH   : positive := 2;    -- max dispatch / write‑back per cycle
    RS_SIZE       : positive := 16;   -- reservation‑station entries
    ARCH_COUNT    : positive := 8;   -- architectural (logical) registers
    PHYS_COUNT    : positive := 64;   -- physical registers (≥ RS+ARCH)
    OPW           : positive := 4     -- opcode width
  );
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;

    -------------------------------------------------------------------------
    --   FRONT‑END / DISPATCH INTERFACE
    -------------------------------------------------------------------------
    disp_valid    : in  std_logic_vector(ISSUE_WIDTH-1 downto 0);
    disp_inst     : in  std_logic_vector(ISSUE_WIDTH*16-1 downto 0);
    disp_stall    : out std_logic;

    -------------------------------------------------------------------------
    --   EXECUTION PIPELINES  (2×ALU + 1×MEM)
    -------------------------------------------------------------------------
    wb_val        : in  std_logic_vector(2 downto 0);           -- lane valid
    wb_bus        : in  std_logic_vector(3*22-1 downto 0);      -- tag[19:16],val

    -------------------------------------------------------------------------
    --   RETIRE (COMMIT) — frees the old physical register
    --   (hooked to your ROB; not implemented here)
    -------------------------------------------------------------------------           -- old PRN
	 
	 alu0_valid   : out std_logic;
    alu0_op      : out std_logic_vector(OPW-1 downto 0);
    alu0_src1    : out std_logic_vector(15 downto 0);
    alu0_src2    : out std_logic_vector(15 downto 0);
    alu0_dst_tag : out std_logic_vector(TAG_WIDTH-1 downto 0);

    -- ALU‑lane‑1
    alu1_valid   : out std_logic;
    alu1_op      : out std_logic_vector(OPW-1 downto 0);
    alu1_src1    : out std_logic_vector(15 downto 0);
    alu1_src2    : out std_logic_vector(15 downto 0);
    alu1_dst_tag : out std_logic_vector(TAG_WIDTH-1 downto 0);

    -- MEM lane (placeholder)
    mem_valid    : out std_logic;
    mem_dst_tag  : out std_logic_vector(TAG_WIDTH-1 downto 0);
	 commit_val  : in std_logic;           -- 1 per cycle
	  commit_tag  : in std_logic_vector(TAG_WIDTH-1 downto 0);
	  commit_dst  : in std_logic_vector(2 downto 0);        -- LOG_W=5 here
	  actual_dest : out std_logic_vector(5 downto 0);
	  actual_tag  : out std_logic_vector(ISSUE_WIDTH*TAG_WIDTH-1 downto 0);
	  actual_valid_o:out std_logic_vector(1 downto 0);
	  pc_now : in std_logic_vector(15 downto 0);
	  	  branch_tag:in std_logic_vector(5 downto 0);
	  branch_dec:in std_logic;
	  branch_addr: out std_logic_vector(15 downto 0)
  );
end component RS_PRF_TOP;


component exec_stage is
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
end component exec_stage;
  ---------------------------------------------------------------------------
  --  CONSTANTS THAT THE TWO BLOCKS SHARE
  ---------------------------------------------------------------------------
  constant ISSUE_WIDTH : positive := 2;
  constant RS_SIZE     : positive := 16;
  constant ARCH_COUNT  : positive := 8;
  constant PHYS_COUNT  : positive := 64;
  constant OPW         : positive := 4;
  constant TAG_WIDTH   : positive := 6;          -- matches exec_stage generic
  constant ROB_WIDTH   : positive := 32;
  ---------------------------------------------------------------------------
  --  DISPATCH INTERFACE  (stubbed‑out for now)
  ---------------------------------------------------------------------------
  signal disp_valid_s : std_logic_vector(ISSUE_WIDTH-1 downto 0) := (others=>'0');
  signal disp_inst_s  : std_logic_vector(ISSUE_WIDTH*16-1 downto 0) := (others=>'0');
  signal disp_rd_s    : std_logic_vector(ISSUE_WIDTH*5-1 downto 0)  := (others=>'0');
  signal disp_rs1_s   : std_logic_vector(ISSUE_WIDTH*5-1 downto 0)  := (others=>'0');
  signal disp_rs2_s   : std_logic_vector(ISSUE_WIDTH*5-1 downto 0)  := (others=>'0');
  signal disp_stall_s : std_logic;
  signal branch_tag_s: std_logic_vector(5 downto 0);
  signal branch_dec_s:std_logic;
  signal branch_addr_s: std_logic_vector(15 downto 0);

  ---------------------------------------------------------------------------
  --  RETIRE (stub – hook to ROB later)
  ---------------------------------------------------------------------------
  signal retire_valid_s : std_logic := '0';
  signal retire_prn_s   : std_logic_vector(TAG_WIDTH-1 downto 0) := (others=>'0');

  ---------------------------------------------------------------------------
  --  RS → EXEC  (two ALUs + one MEM lane)
  ---------------------------------------------------------------------------
  signal alu0_valid_s   : std_logic;
  signal alu0_op_s      : std_logic_vector(OPW-1 downto 0);
  signal alu0_src1_s,
         alu0_src2_s    : std_logic_vector(15 downto 0);
  signal alu0_dst_tag_s : std_logic_vector(TAG_WIDTH-1 downto 0);
  signal ins_spec_s :std_logic_vector(1 downto 0);

  signal alu1_valid_s   : std_logic;
  signal alu1_op_s      : std_logic_vector(OPW-1 downto 0);
  signal alu1_src1_s,
         alu1_src2_s    : std_logic_vector(15 downto 0);
  signal alu1_dst_tag_s : std_logic_vector(TAG_WIDTH-1 downto 0);

  signal mem_valid_s    : std_logic;
  signal mem_dst_tag_s  : std_logic_vector(TAG_WIDTH-1 downto 0);

  ---------------------------------------------------------------------------
  --  EXEC → RS  (broadcast buses)
  ---------------------------------------------------------------------------
  signal wb_val_s : std_logic_vector(2 downto 0);
  signal wb_bus_s : std_logic_vector(3*22-1 downto 0);
  signal br_state_s : std_logic_vector(1 downto 0):= "01";
  signal retire_dst_s: std_logic_vector(2 downto 0);
  signal rob_out_s: std_logic;
  signal rob_full_s: std_logic;
  signal actual_dest_s : std_logic_vector(5 downto 0);
  signal actual_tag_s : std_logic_vector(ISSUE_WIDTH*TAG_WIDTH-1 downto 0);
  signal actual_valid_s: std_logic_vector(1 downto 0):="00";
  signal pc_out_s:std_logic_vector(15 downto 0);
  signal spec_s:std_logic;
begin
  ---------------------------------------------------------------------------
  --  RENAME / RESERVATION‑STATION / PRF  (BACK‑END CONTROL)
  ---------------------------------------------------------------------------
  rob_new : rob_core
  generic map(
    ISSUE_W  => ISSUE_WIDTH,        -- max inserts / cycle
    RETIRE_W => ISSUE_WIDTH-1,        -- max retires / cycle
    ROB_SZ   => ROB_WIDTH,       -- power‑of‑two preferred
    TAG_W    => TAG_WIDTH,        -- PRN width  (64 phys regs)
    LOG_W    => ISSUE_WIDTH+1         -- logical reg width (ARCH_COUNT ≤ 32)
  )
  port map(
  clk => clock,
  rst => reset,

    -------------------------------------------------------------------------
    --  INSERT  (one entry per dispatched instruction)
    -------------------------------------------------------------------------
    ins_val => actual_valid_s,
    ins_tag  => actual_tag_s,
    ins_dst  => actual_dest_s,
    ins_spec => ins_spec_s,
    rob_full => rob_full_s,

    -------------------------------------------------------------------------
    --  WRITE‑BACK broadcast (3 execution lanes)
    -------------------------------------------------------------------------
    wb_val => wb_val_s,
    wb_tag => wb_bus_s,

    -------------------------------------------------------------------------
    --  BRANCH RESOLUTION
    -------------------------------------------------------------------------
    br_state => br_state_s,  -- "01" OK, "10" mis‑pred

    -------------------------------------------------------------------------
    --  RETIRE to PRF / free‑list
    -------------------------------------------------------------------------
    retire_val  => retire_valid_s,
    retire_tag  => retire_prn_s,
    retire_dst  => retire_dst_s,

    rob_empty => rob_out_s,
	 beq_spec => '0',
	 branch_tag=>branch_tag_s,
	 branch_dec=>branch_dec_s);
  
  
  
  
  if_id  : FetchDecodeRS_Top
  generic map (
		ISSUE_WIDTH => ISSUE_WIDTH,      -- must stay 2 for this module
    RS_SIZE => RS_SIZE,
    REG_COUNT => ARCH_COUNT,
    TAG_WIDTH => TAG_WIDTH,
    OPW => OPW
      -- (TAG_WIDTH is internal to the block; leave as default 4)
    )
	 port map(
	 clk => clock,
    rst => reset,
	 rs_stall => disp_stall_s,
	 disp_valid => disp_valid_s,
	 disp_instr => disp_inst_s,
	 spec_ins => ins_spec_s,
	 pc_out => pc_out_s,
	 branch_tag=>branch_tag_s,
	 branch_dec=>branch_dec_s,
	 branch_addr=>branch_addr_s);
	 
	 
	 
  u_rs : RS_PRF_TOP
    generic map (
		TAG_WIDTH   => TAG_WIDTH,
      ISSUE_WIDTH => ISSUE_WIDTH,
      RS_SIZE     => RS_SIZE,
      ARCH_COUNT  => ARCH_COUNT,
      PHYS_COUNT  => PHYS_COUNT,
      OPW         => OPW
      -- (TAG_WIDTH is internal to the block; leave as default 4)
    )
    port map (
      clk            => clock,
      rst            => reset,

      -- ---- front‑end / dispatch ----
      disp_valid     => disp_valid_s,
      disp_inst      => disp_inst_s,
      disp_stall     => disp_stall_s,

      -- ---- write‑back from execute stage ----
      wb_val         => wb_val_s,
      wb_bus         => wb_bus_s,

      -- ---- retire (stubbed out) ----


      -- ---- outputs to execute stage ----
      alu0_valid     => alu0_valid_s,
      alu0_op        => alu0_op_s,
      alu0_src1      => alu0_src1_s,
      alu0_src2      => alu0_src2_s,
      alu0_dst_tag   => alu0_dst_tag_s,

      alu1_valid     => alu1_valid_s,
      alu1_op        => alu1_op_s,
      alu1_src1      => alu1_src1_s,
      alu1_src2      => alu1_src2_s,
      alu1_dst_tag   => alu1_dst_tag_s,

      mem_valid      => mem_valid_s,
      mem_dst_tag    => mem_dst_tag_s,
		commit_val   => retire_valid_s,
      commit_tag     => retire_prn_s,
		commit_dst  => retire_dst_s,
		actual_dest  => actual_dest_s,
		actual_tag => actual_tag_s,
		actual_valid_o => actual_valid_s,
		pc_now => pc_out_s,
		branch_tag=>branch_tag_s,
		branch_dec=>branch_dec_s,
		branch_addr=>branch_addr_s
    );

  ---------------------------------------------------------------------------
  --  EXECUTE STAGE  (2×ALU + MEM placeholder)
  ---------------------------------------------------------------------------
  u_exec : exec_stage
    generic map (
      OPW       => OPW,
      TAG_WIDTH => TAG_WIDTH
    )
    port map (
      clk          => clock,
      rst          => reset,

      -- ---- inputs from RS ----
      alu0_valid   => alu0_valid_s,
      alu0_op      => alu0_op_s,
      alu0_src1    => alu0_src1_s,
      alu0_src2    => alu0_src2_s,
      alu0_dst_tag => alu0_dst_tag_s,

      alu1_valid   => alu1_valid_s,
      alu1_op      => alu1_op_s,
      alu1_src1    => alu1_src1_s,
      alu1_src2    => alu1_src2_s,
      alu1_dst_tag => alu1_dst_tag_s,

      mem_valid    => mem_valid_s,
      mem_dst_tag  => mem_dst_tag_s,

      -- ---- outputs to RS (broadcast) ----
      wb_val       => wb_val_s,
      wb_bus       => wb_bus_s
    );

  ---------------------------------------------------------------------------
  --  [OPTIONAL] FRONT‑END STIMULUS / TEST LOGIC GOES HERE
  --  For now, the dispatch signals remain all‑zero, so the design
  --  powers up and idles without asserting any invalid ports.
  ---------------------------------------------------------------------------

end architecture bhv;
