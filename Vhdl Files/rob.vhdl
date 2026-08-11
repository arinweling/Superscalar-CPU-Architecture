library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity rob_core is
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
end entity;

architecture rtl of rob_core is
  ---------------------------------------------------------------------------
  --  ROB entry: only what we need
  ---------------------------------------------------------------------------
  type rob_entry is record
    v    : std_logic;                              -- valid
    s    : std_logic;                              -- speculative
    done : std_logic;                              -- write‑back seen
    tag  : std_logic_vector(TAG_W-1 downto 0);     -- PRN
    dst  : std_logic_vector(LOG_W-1 downto 0);     -- architectural rd
  end record;
  type rob_arr is array (0 to ROB_SZ-1) of rob_entry;
  signal rob : rob_arr;


  signal head, tail : unsigned(4 downto 0) := (others=>'0');
begin
  ---------------------------------------------------------------------------
  --  MAIN SEQUENTIAL PROCESS
  ---------------------------------------------------------------------------
  process(clk)
    variable h, t : unsigned(head'range);
    variable ins_cnt : natural;
  begin
    if rising_edge(clk) then
      -----------------------------------------------------------------------
      -- RESET
      -----------------------------------------------------------------------
      if rst='1' then
        for i in 0 to ROB_SZ-1 loop
          rob(i).v <= '0';
        end loop;
        head <= (others=>'0');
        tail <= (others=>'0');

      -----------------------------------------------------------------------
      -- NORMAL OPERATION
      -----------------------------------------------------------------------
      else
        ---------------------------------------------------------------------
        -- A.  MARK entries done on every broadcast
        ---------------------------------------------------------------------
        for p in 0 to 2 loop
          if wb_val(p)='1' then
            for i in 0 to ROB_SZ-1 loop
              if rob(i).v='1' and rob(i).tag = wb_tag(((p+1)*22)-1 downto p*22 + 16)
              then
                rob(i).done <= '1';
					 rob(i).v<=not(beq_spec);
              end if;
            end loop;
          end if;
        end loop;

        ---------------------------------------------------------------------
        -- B.  BRANCH RESOLUTION
        ---------------------------------------------------------------------
        if br_state="01" then                  -- branch correct
          for i in 0 to ROB_SZ-1 loop
            if rob(i).s='1' then rob(i).s <= '0'; end if;
          end loop;
        elsif br_state="10" then               -- mis‑predict → flush spec
          for i in 0 to ROB_SZ-1 loop
            if rob(i).s='1' then rob(i).v <= '0'; end if;
          end loop;
          tail <= head;                        -- cancel speculative inserts
        end if;

        ---------------------------------------------------------------------
        -- C.  INSERT new entries (up to ISSUE_W)
        ---------------------------------------------------------------------
        t := tail;
        ins_cnt := 0;
        for k in 0 to ISSUE_W-1 loop
          if ins_val(k)='1' and rob_full='0' then
            rob(to_integer(t)).v    <= '1';
            rob(to_integer(t)).s    <= ins_spec(k);
            rob(to_integer(t)).done <= '0';
            rob(to_integer(t)).tag  <= ins_tag((k+1)*TAG_W-1 downto k*TAG_W);
            rob(to_integer(t)).dst  <= ins_dst((k+1)*LOG_W-1 downto k*LOG_W);
            t := t + 1;
          end if;
        end loop;
        tail <= t;

        ---------------------------------------------------------------------
        -- D.  RETIRE up to RETIRE_W entries in order
        ---------------------------------------------------------------------
        h := head;
        for r in 0 to RETIRE_W-1 loop
          retire_val <= '0';
          if rob(to_integer(h)).v='1' and rob(to_integer(h)).s='0'
             and rob(to_integer(h)).done='1' then
            retire_val <= '1';
            retire_tag((r+1)*TAG_W-1 downto r*TAG_W) <= rob(to_integer(h)).tag;
            retire_dst((r+1)*LOG_W-1 downto r*LOG_W) <= rob(to_integer(h)).dst;
            rob(to_integer(h)).v <= '0';        -- free slot
            h := h + 1;
				branch_dec<='1';
          elsif rob(to_integer(h)).v='0' and rob(to_integer(h)).s='1'and rob(to_integer(h)).done='1' then
			 branch_tag<=rob(r).tag;
			 branch_dec<='0';
			for k in 0 to ROB_SZ-1 loop
			rob(k).v<='0';
			end loop;
			exit;
			 else
			 branch_dec<='1';
            exit;                               -- stop if head not ready
          end if;
        end loop;
        head <= h;
      end if; -- rst
    end if;   -- clk
  end process;

  ---------------------------------------------------------------------------
  --  FULL / EMPTY flags
  ---------------------------------------------------------------------------
  rob_empty <= '1' when head = tail else '0';
  rob_full  <= '1' when (tail + 1) mod ROB_SZ = head else '0';
end architecture;
