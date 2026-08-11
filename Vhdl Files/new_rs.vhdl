library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;      -- only for to_unsigned()

entity RS_PRF_TOP is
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
	  pc_now: in std_logic_vector(15 downto 0);
	  branch_tag:in std_logic_vector(5 downto 0);
	  branch_dec:in std_logic;
	  branch_addr:out std_logic_vector(15 downto 0)
  );
end entity RS_PRF_TOP;

architecture rtl of RS_PRF_TOP is
  ---------------------------------------------------------------------------
  --  DERIVED CONSTANTS / SUBTYPES
  ---------------------------------------------------------------------------
  constant PRN_W : positive := 6;

  subtype prn_t  is std_logic_vector(PRN_W-1 downto 0);  -- physical reg #
  subtype op_t   is std_logic_vector(OPW-1 downto 0);

  ---------------------------------------------------------------------------
  --  PHYSICAL REGISTER FILE + READY BITS
  ---------------------------------------------------------------------------
  type prf_arr_t  is array (0 to PHYS_COUNT-1) of std_logic_vector(15 downto 0);
  type arch_arr_t  is array (0 to ARCH_COUNT-1) of std_logic_vector(15 downto 0);
  signal ARF		: arch_arr_t:=(others=>"0000000000000001");
  signal PRF      : prf_arr_t:=(others=>"0000000000000001");
  signal PRF_rdy  : std_logic_vector(PHYS_COUNT-1 downto 0);  -- '1' = value valid
  signal switch_table:std_logic:='0';

  ---------------------------------------------------------------------------
  --  RENAME MAP  (logical‑reg → current physical‑reg)
  ---------------------------------------------------------------------------
  type map_arr_t  is array (0 to ARCH_COUNT-1) of prn_t;
  signal map_L2P  : map_arr_t;

  ---------------------------------------------------------------------------
  --  FREE‑LIST  (circular queue)
  ---------------------------------------------------------------------------
  type fl_arr_t   is array (0 to PHYS_COUNT-1) of prn_t;
  signal freelist : fl_arr_t;
  signal fl_head, fl_tail : integer range 0 to PHYS_COUNT-1;
  signal actual_dest_s_o : std_logic_vector(5 downto 0):= "000000";
  signal actual_tag_s_o  : std_logic_vector(ISSUE_WIDTH*TAG_WIDTH-1 downto 0):=(others=>'0');
  signal slot_s : integer;
  signal actual_valid : std_logic_vector(1 downto 0):="00";


  ---------------------------------------------------------------------------
  --  RESERVATION STATION ENTRY
  ---------------------------------------------------------------------------
  type rs_entry_t is record
    valid       : std_logic;
    op          : op_t;
    dst_prn     : prn_t;                 -- where the result will be written
    src1_prn    : prn_t;
    src1_ready  : std_logic;
    src2_prn    : prn_t;
    src2_ready  : std_logic;
    issued      : std_logic;
  end record;
  type rs_tab_t  is array (0 to RS_SIZE-1) of rs_entry_t;
  signal RS: rs_tab_t :=
  (others => (                        -- every array element…
     valid       => '0',
     op          => (others => '0'),
     dst_prn     => (others => '0'),
     src1_prn    => (others => '0'),
     src1_ready  => '0',
     src2_prn    => (others => '0'),
     src2_ready  => '0',
     issued      => '0'
  ));
  signal new_tab: rs_tab_t :=
  (others => (                        -- every array element…
     valid       => '0',
     op          => (others => '0'),
     dst_prn     => (others => '0'),
     src1_prn    => (others => '0'),
     src1_ready  => '0',
     src2_prn    => (others => '0'),
     src2_ready  => '0',
     issued      => '0'
  ));
  ---------------------------------------------------------------------------
  --  HELPERS
  ---------------------------------------------------------------------------
  impure function free_slot return integer is
  begin
    for i in 0 to RS_SIZE-1 loop
	 if switch_table = '0' then
      if RS(i).valid = '0' then return i; end if;
	 else
	 if new_tab(i).valid = '0' then return i; end if;
	 end if;
    end loop;
    return -1;
  end;

begin
actual_dest <= actual_dest_s_o;
actual_tag <= actual_tag_s_o;
actual_valid_o<=actual_valid;
branch_addr<= PRF(to_integer(unsigned(branch_tag)));
  -------------------------------------------------------------------------
  --  RESET   –‑ initialise rename map to 1‑to‑1 and build the free‑list
  -------------------------------------------------------------------------
--  reset_proc : process(clk)
--  begin
--    if rising_edge(clk) then
--      if rst = '1' then
--        -- map logical 0..31 → physical 0..31
--        for i in 0 to ARCH_COUNT-1 loop
--          map_L2P(i) <= std_logic_vector(to_unsigned(i, PRN_W));
--          PRF_rdy(i) <= '1';                     -- architectural regs are live
--        end loop;
--        -- free‑list starts with phys 32..(N‑1)
--        for i in ARCH_COUNT to PHYS_COUNT-1 loop
--          freelist(i) <= std_logic_vector(to_unsigned(i, PRN_W));
--        end loop;
--        fl_head <= ARCH_COUNT;
--        fl_tail <= 0;
--        -- clear RS
--        for i in 0 to RS_SIZE-1 loop
--          RS(i).valid <= '0';
--        end loop;
--      end if;
--    end if;
--  end process;

  -------------------------------------------------------------------------
  --  DISPATCH  (rename + allocate RS entry)
  -------------------------------------------------------------------------
  dispatch_proc_wb_proc : process(clk)
    variable slot : integer;
	 variable tl_next : integer;
    variable old_prn,new_prn,imm_val : prn_t;
    variable head_next : integer;
	 variable lane  : std_logic_vector(21 downto 0);
    variable tag_v : prn_t;
    variable val_v : std_logic_vector(15 downto 0);
    variable idxP  : integer;
    variable wr_ptr  : integer;
    variable alu_cnt : integer;
    variable mem_done: boolean;
	 variable op_new:std_logic_vector(3 downto 0);
	 variable val16 : std_logic_vector(15 downto 0);
    variable src_i, dst_i : integer;
  begin
  
    if rising_edge(clk) then
	 if rst = '1' then
        -- map logical 0..31 → physical 0..31
        for i in 0 to ARCH_COUNT-1 loop
          map_L2P(i) <= std_logic_vector(to_unsigned(i, PRN_W));
          PRF_rdy(i) <= '1';                     -- architectural regs are live
        end loop;
        -- free‑list starts with phys 32..(N‑1)
        for i in ARCH_COUNT to PHYS_COUNT-1 loop
          freelist(i) <= std_logic_vector(to_unsigned(i, PRN_W));
			 PRF_rdy(i) <= '1';
        end loop;
        fl_head <= ARCH_COUNT;
        fl_tail <= 0;
		  actual_valid<="00";
        -- clear RS
--        for i in 0 to RS_SIZE-1 loop
--          RS(i).valid <= '0';
--        end loop;
     else
--	  switch_table<=not(switch_table);
	  
	  
--	  RS<=new_tab;
	if switch_table = '0' then
	  
	  if commit_val = '1' then
          src_i := to_integer(unsigned(commit_tag(TAG_WIDTH-1 downto 0)));
          dst_i := to_integer(unsigned(commit_dst(2 downto 0)));

          -- copy the committed value into the architected “home slot”
          ARF(dst_i)   <= PRF(src_i);              -- architectural regs always ready

          -- optional: update condition‑code register if you keep it in PRF(0)
        end if;

	  if commit_val = '1' then
        tl_next := (fl_tail + 1) mod PHYS_COUNT;
        freelist(fl_tail) <= commit_tag(TAG_WIDTH-1 downto 0);  -- recycle
        fl_tail            <= tl_next;
     end if;
	   wr_ptr   := 0;
      alu_cnt  := 0;
      mem_done := false;

      for i in 0 to RS_SIZE-1 loop
        if RS(i).valid = '1' then
          if RS(i).src1_ready='1' and RS(i).src2_ready='1' then
            -- classify op  (same rule as before)
            if (RS(i).op="1000" or RS(i).op="1001") then
              if not mem_done then
                -- **fire MEM lane**
                -- operand fetch example:
                -- mem_op  <= RS(i).op;
                -- mem_src1<= PRF(to_integer(unsigned(RS(i).src1_prn)));
                -- mem_src2<= PRF(to_integer(unsigned(RS(i).src2_prn)));
                mem_done := true;
                RS(i).valid <= '0';  -- remove from RS
                next;
              end if;
            elsif alu_cnt < 2 then
                -- **fire ALU lane**
					 if alu_cnt = 0 then
					 alu0_valid <= '1';
					 alu0_op      <= RS(i).op;
					 alu0_src1    <=PRF(to_integer(unsigned(RS(i).src1_prn)));
					 alu0_src2    <=PRF(to_integer(unsigned(RS(i).src2_prn)));
					 alu0_dst_tag <=RS(i).dst_prn;
					 else
					 alu1_valid  <= '1';
					 alu1_op     <= RS(i).op;
					 alu1_src1   <=PRF(to_integer(unsigned(RS(i).src1_prn)));
					 alu1_src2   <=PRF(to_integer(unsigned(RS(i).src2_prn)));
					 alu1_dst_tag <=RS(i).dst_prn;
					 end if;
                alu_cnt := alu_cnt + 1;
                -- aluX_op   <= RS(i).op; ...
                RS(i).valid <= '0';
					 for k in i to RS_SIZE-2 loop
					 RS(k)<=RS(k+1);
					 end loop;
					 
                next;
            end if;
          end if;

			 
          -- keep the entry (was not issued)
          new_tab(wr_ptr) <= RS(i);
			 new_tab(wr_ptr).valid<='1';
          wr_ptr := wr_ptr + 1;
			 end if;
			 end loop;
      disp_stall <= '0';
      head_next  := fl_head;
		
		slot := free_slot;
		if slot = 0 then
		slot:=slot;
		else
		slot:=slot-1;
		end if;
		slot_s<=slot;
      for w in 0 to ISSUE_WIDTH-1 loop
        if disp_valid(w) = '1' then
          -- 1. find RS hole
          
			 
          if slot = -1 then
            disp_stall <= '1';
          else
            -- 2. allocate new PRN for the destination
				
            new_prn  := freelist(head_next);
				if(w = 0) then
				old_prn:=new_prn;
				end if;
            head_next := (head_next + 1) mod PHYS_COUNT;

            -- 3. form the entry
            RS(slot+w).valid      <= '1';
            RS(slot+w).issued     <= '0';
            RS(slot+w).op         <= disp_inst((w*16)+15 downto (w*16)+12); -- [15:12]
				op_new:= disp_inst((w*16)+15 downto (w*16)+12);
				RS(slot+w).dst_prn    <= new_prn;
				actual_tag_s_o((w+1)*TAG_WIDTH-1 downto w*TAG_WIDTH)<= new_prn;
				actual_valid<="11";
				case op_new is
					when "0000"|"0010"|"0011"|"0100"|"0101"|"0110" =>--ADD SUB and similar operations
						

						RS(slot+w).src1_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9))));
						RS(slot+w).src1_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9)))))));

						RS(slot+w).src2_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6))));
						RS(slot+w).src2_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6)))))));
					map_L2P(to_integer(unsigned(
                     disp_inst((w*16)+5 downto (w*16)+3)))) <= new_prn;
            PRF_rdy(to_integer(unsigned(new_prn)))  <= '0';
				actual_dest_s_o((w+1)*3 -1 downto w*3) <= disp_inst((w*16)+5 downto (w*16)+3);
				if w = 1 then
				  
				  if(map_L2P(to_integer(unsigned(disp_inst((w*16)+11 downto (w*16)+9)))) = map_L2P(to_integer(unsigned(
                     disp_inst((0*16)+5 downto (0*16)+3))))) then
							RS(slot+w).src1_ready<='0';
							RS(slot+w).src1_prn <= old_prn;
							end if;
							
					if(map_L2P(to_integer(unsigned(disp_inst((w*16)+8 downto (w*16)+6)))) = map_L2P(to_integer(unsigned(
                     disp_inst((0*16)+5 downto (0*16)+3))))) then
							RS(slot+w).src2_ready<='0';
							RS(slot+w).src2_prn <= old_prn;
							end if;
				  
				  end if;
				  when "1100" =>
				  	imm_val  := freelist(head_next);
					head_next := (head_next + 1) mod PHYS_COUNT;
					PRF_rdy(to_integer(unsigned(imm_val)))  <= '0';
					PRF(to_integer(unsigned(imm_val)))<= pc_now;
				  						RS(slot+w).src1_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9))));
						RS(slot+w).src1_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9)))))));

						RS(slot+w).src2_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6))));
						RS(slot+w).src2_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6)))))));

            PRF_rdy(to_integer(unsigned(new_prn)))  <= '0';
--				actual_dest_s_o((w+1)*3 -1 downto w*3) <= disp_inst((w*16)+5 downto (w*16)+3);
					when "0001" =>--ADI
					imm_val  := freelist(head_next);
					head_next := (head_next + 1) mod PHYS_COUNT;
					PRF_rdy(to_integer(unsigned(imm_val)))  <= '0';
					PRF(to_integer(unsigned(imm_val)))<= "0000000000" & disp_inst((w*16)+5 downto (w*16));
					
					RS(slot+w).src1_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9))));
						RS(slot+w).src1_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9)))))));

						RS(slot+w).src2_prn   <= imm_val;
						RS(slot+w).src2_ready <= PRF_rdy(to_integer(unsigned(imm_val)));
					map_L2P(to_integer(unsigned(
                     disp_inst((w*16)+8 downto (w*16)+6)))) <= new_prn;
            PRF_rdy(to_integer(unsigned(new_prn)))  <= '0';
				actual_dest_s_o((w+1)*3 -1 downto w*3) <= disp_inst((w*16)+8 downto (w*16)+6);
				
					when "1000"|"1001" => --LLI LHI
					imm_val  := freelist(head_next);
					head_next := (head_next + 1) mod PHYS_COUNT;
					PRF_rdy(to_integer(unsigned(imm_val)))  <= '0';
					PRF(to_integer(unsigned(imm_val)))<= "00000000" & disp_inst((w*16)+7 downto (w*16));
					
					RS(slot+w).src1_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9))));
						RS(slot+w).src1_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9)))))));

						RS(slot+w).src2_prn   <= imm_val;
						RS(slot+w).src2_ready <= PRF_rdy(to_integer(unsigned(imm_val)));
					map_L2P(to_integer(unsigned(
                     disp_inst((w*16)+11 downto (w*16)+9)))) <= new_prn;
            PRF_rdy(to_integer(unsigned(new_prn)))  <= '0';
				actual_dest_s_o((w+1)*3 -1 downto w*3) <= disp_inst((w*16)+11 downto (w*16)+9);
					when others =>
						RS(slot+w).src1_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9))));
						RS(slot+w).src1_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9)))))));

						RS(slot+w).src2_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6))));
						RS(slot+w).src2_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6)))))));
					map_L2P(to_integer(unsigned(
                     disp_inst((w*16)+5 downto (w*16)+3)))) <= new_prn;
            PRF_rdy(to_integer(unsigned(new_prn)))  <= '0';
				actual_dest_s_o((w+1)*3 -1 downto w*3) <= disp_inst((w*16)+5 downto (w*16)+3);
				  end case;
				  

            -- 4. rename table update
            
          end if;
        end if;

      end loop;

      fl_head <= head_next;  -- commit freelist pointer
      -------------------------------------------------------------------------
  --  WRITE‑BACK  (3 lanes)
--  -------------------------------------------------------------------------
	 for p in 0 to 2 loop
        if wb_val(p) = '1' then
          lane  := wb_bus(p*22+21 downto p*22);
          tag_v := lane(21 downto 16);
          val_v := lane(15 downto 0);
          idxP  := to_integer(unsigned(tag_v));

          -- 1) write the PRF + mark ready
          PRF(idxP)   <= val_v;
          PRF_rdy(idxP) <= '1';

          -- 2) wake‑up RS operands
          for i in 0 to RS_SIZE-1 loop
            if RS(i).valid = '1' then
              if RS(i).src1_ready = '0' and RS(i).src1_prn = tag_v then
                RS(i).src1_ready <= '1';
              end if;
              if RS(i).src2_ready = '0' and RS(i).src2_prn = tag_v then
                RS(i).src2_ready <= '1';
              end if;
            end if;
          end loop;
        end if;
      end loop;
--  -------------------------------------------------------------------------
--  --  ISSUE  (exact same queue‑with‑compaction idea as before)
--  --  When an entry is chosen we pull its operands directly out of the PRF.
--  -------------------------------------------------------------------------

--			  for i in 0 to RS_SIZE-1 loop
--        new_tab(i).valid <= '0';
--      end loop;
			 else
			 
			 
		if commit_val = '1' then
          src_i := to_integer(unsigned(commit_tag(TAG_WIDTH-1 downto 0)));
          dst_i := to_integer(unsigned(commit_dst(2 downto 0)));

          -- copy the committed value into the architected “home slot”
          ARF(dst_i)   <= PRF(src_i);              -- architectural regs always ready

          -- optional: update condition‑code register if you keep it in PRF(0)
        end if;

	  if commit_val = '1' then
        tl_next := (fl_tail + 1) mod PHYS_COUNT;
        freelist(fl_tail) <= commit_tag(TAG_WIDTH-1 downto 0);  -- recycle
        fl_tail            <= tl_next;
     end if;
      disp_stall <= '0';
      head_next  := fl_head;
		slot := free_slot;
		slot_s<=slot;
      for w in 0 to ISSUE_WIDTH-1 loop
        if disp_valid(w) = '1' then
          -- 1. find RS hole
          
			 
          if slot = -1 then
            disp_stall <= '1';
          else
            -- 2. allocate new PRN for the destination
				
            new_prn  := freelist(head_next);
				if(w = 0) then
				old_prn:=new_prn;
				end if;
            head_next := (head_next + 1) mod PHYS_COUNT;

            -- 3. form the entry
            new_tab(slot+w).valid      <= '1';
            new_tab(slot+w).issued     <= '0';
            new_tab(slot+w).op         <= disp_inst((w*16)+15 downto (w*16)+12); -- [15:12]
				op_new:= disp_inst((w*16)+15 downto (w*16)+12);
				new_tab(slot+w).dst_prn    <= new_prn;
				actual_tag_s_o((w+1)*TAG_WIDTH-1 downto w*TAG_WIDTH)<= new_prn;
				actual_valid<="11";
				case op_new is
					when "0000"|"0010"|"0011"|"0100"|"0101"|"0110" =>
						

						new_tab(slot+w).src1_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9))));
						new_tab(slot+w).src1_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9)))))));

						new_tab(slot+w).src2_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6))));
						new_tab(slot+w).src2_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6)))))));
					map_L2P(to_integer(unsigned(
                     disp_inst((w*16)+5 downto (w*16)+3)))) <= new_prn;
            PRF_rdy(to_integer(unsigned(new_prn)))  <= '0';
				actual_dest_s_o((w+1)*3 -1 downto w*3) <= disp_inst((w*16)+5 downto (w*16)+3);
				if w = 1 then
				  
				  if(map_L2P(to_integer(unsigned(disp_inst((w*16)+11 downto (w*16)+9)))) = map_L2P(to_integer(unsigned(
                     disp_inst((0*16)+5 downto (0*16)+3))))) then
							new_tab(slot+w).src1_ready<='0';
							new_tab(slot+w).src1_prn <= old_prn;
							end if;
							
					if(map_L2P(to_integer(unsigned(disp_inst((w*16)+8 downto (w*16)+6)))) = map_L2P(to_integer(unsigned(
                     disp_inst((0*16)+5 downto (0*16)+3))))) then
							new_tab(slot+w).src2_ready<='0';
							new_tab(slot+w).src2_prn <= old_prn;
							end if;
				  
				  end if;
					when "0001" =>
					imm_val  := freelist(head_next);
					head_next := (head_next + 1) mod PHYS_COUNT;
					PRF_rdy(to_integer(unsigned(imm_val)))  <= '0';
					PRF(to_integer(unsigned(imm_val)))<= "0000000000" & disp_inst((w*16)+5 downto (w*16));
					
					new_tab(slot+w).src1_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9))));
						new_tab(slot+w).src1_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9)))))));

						new_tab(slot+w).src2_prn   <= imm_val;
						new_tab(slot+w).src2_ready <= PRF_rdy(to_integer(unsigned(imm_val)));
					map_L2P(to_integer(unsigned(
                     disp_inst((w*16)+8 downto (w*16)+6)))) <= new_prn;
            PRF_rdy(to_integer(unsigned(new_prn)))  <= '0';
				actual_dest_s_o((w+1)*3 -1 downto w*3) <= disp_inst((w*16)+8 downto (w*16)+6);
					when others =>
						new_tab(slot+w).src1_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9))));
						new_tab(slot+w).src1_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+11 downto (w*16)+9)))))));

						new_tab(slot+w).src2_prn   <= map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6))));
						new_tab(slot+w).src2_ready <= PRF_rdy(to_integer(unsigned(
															map_L2P(to_integer(unsigned(
															disp_inst((w*16)+8 downto (w*16)+6)))))));
					map_L2P(to_integer(unsigned(
                     disp_inst((w*16)+5 downto (w*16)+3)))) <= new_prn;
            PRF_rdy(to_integer(unsigned(new_prn)))  <= '0';
				actual_dest_s_o((w+1)*3 -1 downto w*3) <= disp_inst((w*16)+5 downto (w*16)+3);
				  end case;
				  

            -- 4. rename table update
            
          end if;
        end if;

      end loop;

      fl_head <= head_next;  -- commit freelist pointer
      -------------------------------------------------------------------------
  --  WRITE‑BACK  (3 lanes)
--  -------------------------------------------------------------------------
	 for p in 0 to 2 loop
        if wb_val(p) = '1' then
          lane  := wb_bus(p*22+21 downto p*22);
          tag_v := lane(21 downto 16);
          val_v := lane(15 downto 0);
          idxP  := to_integer(unsigned(tag_v));

          -- 1) write the PRF + mark ready
          PRF(idxP)   <= val_v;
          PRF_rdy(idxP) <= '1';

          -- 2) wake‑up RS operands
          for i in 0 to RS_SIZE-1 loop
            if new_tab(i).valid = '1' then
              if new_tab(i).src1_ready = '0' and new_tab(i).src1_prn = tag_v then
                new_tab(i).src1_ready <= '1';
              end if;
              if new_tab(i).src2_ready = '0' and new_tab(i).src2_prn = tag_v then
                new_tab(i).src2_ready <= '1';
              end if;
            end if;
          end loop;
        end if;
      end loop;
--  -------------------------------------------------------------------------
--  --  ISSUE  (exact same queue‑with‑compaction idea as before)
--  --  When an entry is chosen we pull its operands directly out of the PRF.
--  -------------------------------------------------------------------------
		wr_ptr   := 0;
      alu_cnt  := 0;
      mem_done := false;

      for i in 0 to RS_SIZE-1 loop
        if new_tab(i).valid = '1' then
          if new_tab(i).src1_ready='1' and new_tab(i).src2_ready='1' then
            -- classify op  (same rule as before)
            if (new_tab(i).op="1000" or new_tab(i).op="1001") then
              if not mem_done then
                -- **fire MEM lane**
                -- operand fetch example:
                -- mem_op  <= RS(i).op;
                -- mem_src1<= PRF(to_integer(unsigned(RS(i).src1_prn)));
                -- mem_src2<= PRF(to_integer(unsigned(RS(i).src2_prn)));
                mem_done := true;
                new_tab(i).valid <= '0';  -- remove from RS
                next;
              end if;
            elsif alu_cnt < 2 then
                -- **fire ALU lane**
					 if alu_cnt = 0 then
					 alu0_valid <= '1';
					 alu0_op      <= new_tab(i).op;
					 alu0_src1    <=PRF(to_integer(unsigned(new_tab(i).src1_prn)));
					 alu0_src2    <=PRF(to_integer(unsigned(new_tab(i).src2_prn)));
					 alu0_dst_tag <=new_tab(i).dst_prn;
					 else
					 alu1_valid  <= '1';
					 alu1_op     <= new_tab(i).op;
					 alu1_src1   <=PRF(to_integer(unsigned(new_tab(i).src1_prn)));
					 alu1_src2   <=PRF(to_integer(unsigned(new_tab(i).src2_prn)));
					 alu1_dst_tag <=new_tab(i).dst_prn;
					 end if;
                alu_cnt := alu_cnt + 1;
                -- aluX_op   <= new_tab(i).op; ...
                new_tab(i).valid <= '0';
                next;
            end if;
          end if;
          -- keep the entry (was not issued)
          RS(wr_ptr) <= new_tab(i);
			 RS(wr_ptr).valid<='1';
          wr_ptr := wr_ptr + 1;
        end if;
      end loop;
--
--      -- invalidate the rest
--      for i in wr_ptr to RS_SIZE-1 loop
--        RS(i).valid <= '0';
--      end loop;

      -- copy back
--      RS <= new_tab;
		end if;
--		elsif falling_edge(clk) then
--		RS<=new_tab;
----		slot := free_slot;
		end if;
		end if;
  end process;
  
--commit_proc : process(clk)
--    variable val16 : std_logic_vector(15 downto 0);
--    variable src_i, dst_i : integer;
--  begin
--    if rising_edge(clk) then
--
--        if commit_val = '1' then
--          src_i := to_integer(unsigned(commit_tag((TAG_WIDTH-1 downto 0)));
--          dst_i := to_integer(unsigned(commit_dst((2 downto 0)));
--
--          -- copy the committed value into the architected “home slot”
--          ARF(dst_i)   <= PRF(src_i);              -- architectural regs always ready
--
--          -- optional: update condition‑code register if you keep it in PRF(0)
--        end if;
--
--    end if;
--  end process;
  -------------------------------------------------------------------------
  --  WRITE‑BACK  (3 lanes)
  -------------------------------------------------------------------------
--  wb_proc : process(clk)
--    variable lane  : std_logic_vector(21 downto 0);
--    variable tag_v : prn_t;
--    variable val_v : std_logic_vector(15 downto 0);
--    variable idxP  : integer;
--  begin
--    if rising_edge(clk) then
--      for p in 0 to 2 loop
--        if wb_val(p) = '1' then
--          lane  := wb_bus(p*22+21 downto p*22);
--          tag_v := lane(21 downto 16);
--          val_v := lane(15 downto 0);
--          idxP  := to_integer(unsigned(tag_v));
--
--          -- 1) write the PRF + mark ready
--          PRF(idxP)   <= val_v;
--          PRF_rdy(idxP) <= '1';
--
--          -- 2) wake‑up RS operands
--          for i in 0 to RS_SIZE-1 loop
--            if RS(i).valid = '1' then
--              if RS(i).src1_ready = '0' and RS(i).src1_prn = tag_v then
--                RS(i).src1_ready <= '1';
--              end if;
--              if RS(i).src2_ready = '0' and RS(i).src2_prn = tag_v then
--                RS(i).src2_ready <= '1';
--              end if;
--            end if;
--          end loop;
--        end if;
--      end loop;
--    end if;
--  end process;

  -------------------------------------------------------------------------
  --  ISSUE  (exact same queue‑with‑compaction idea as before)
  --  When an entry is chosen we pull its operands directly out of the PRF.
  -------------------------------------------------------------------------
--  issue_proc : process(clk)
--    variable new_tab : rs_tab_t;
--    variable wr_ptr  : integer;
--    variable alu_cnt : integer;
--    variable mem_done: boolean;
--  begin
--    if rising_edge(clk) then
--      wr_ptr   := 0;
--      alu_cnt  := 0;
--      mem_done := false;
--
--      for i in 0 to RS_SIZE-1 loop
--        if RS(i).valid = '1' then
--          if RS(i).src1_ready='1' and RS(i).src2_ready='1' then
--            -- classify op  (same rule as before)
--            if (RS(i).op="1000" or RS(i).op="1001") then
--              if not mem_done then
--                -- **fire MEM lane**
--                -- operand fetch example:
--                -- mem_op  <= RS(i).op;
--                -- mem_src1<= PRF(to_integer(unsigned(RS(i).src1_prn)));
--                -- mem_src2<= PRF(to_integer(unsigned(RS(i).src2_prn)));
--                mem_done := true;
--                RS(i).valid <= '0';  -- remove from RS
--                next;
--              end if;
--            elsif alu_cnt < 2 then
--                -- **fire ALU lane**
--                alu_cnt := alu_cnt + 1;
--                -- aluX_op   <= RS(i).op; ...
--                RS(i).valid <= '0';
--                next;
--            end if;
--          end if;
--          -- keep the entry (was not issued)
--          new_tab(wr_ptr) := RS(i);
--			 new_tab(wr_ptr).valid:='1';
--          wr_ptr := wr_ptr + 1;
--        end if;
--      end loop;
--
--      -- invalidate the rest
----      for i in wr_ptr to RS_SIZE-1 loop
----        new_tab(i).valid := '0';
----      end loop;
--
--      -- copy back
--      RS <= new_tab;
--    end if;
--  end process;

  -------------------------------------------------------------------------
  --  RETIRE  (returns a physical reg to the free‑list)
  -------------------------------------------------------------------------
--  retire_proc : process(clk)
--    variable tl_next : integer;
--  begin
--    if rising_edge(clk) then
--      if retire_valid = '1' then
--        tl_next := (fl_tail + 1) mod PHYS_COUNT;
--        freelist(fl_tail) <= retire_prn;  -- recycle
--        fl_tail            <= tl_next;
--      end if;
--    end if;
--  end process;

end architecture;
