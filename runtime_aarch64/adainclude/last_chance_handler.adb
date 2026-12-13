with Interfaces;              use Interfaces;
with System.Machine_Code;     use System.Machine_Code;
with System.Storage_Elements; use System.Storage_Elements;

package body Last_Chance_Handler is

   PL011_DR : constant Integer_Address := 16#0900_0000#;
   PL011_FR : constant Integer_Address := 16#0900_0018#;

   function Read_Reg32 (Addr : Integer_Address) return Unsigned_32 is
      Reg : Unsigned_32 with Address => To_Address (Addr), Import, Volatile;
   begin
      return Reg;
   end Read_Reg32;

   procedure Write_Reg32 (Addr : Integer_Address; Val : Unsigned_32) is
      Reg : Unsigned_32 with Address => To_Address (Addr), Import, Volatile;
   begin
      Reg := Val;
   end Write_Reg32;

   procedure Put_Char (C : Character) is
   begin
      for Spin in 1 .. 100_000 loop
         exit when (Read_Reg32 (PL011_FR) and 16#20#) = 0;
      end loop;
      Write_Reg32 (PL011_DR, Unsigned_32 (Character'Pos (C)));
   end Put_Char;

   procedure Put_Str (S : String) is
   begin
      for I in S'Range loop
         Put_Char (S (I));
      end loop;
   end Put_Str;

   procedure Last_Chance_Handler
     (Msg  : System.Address;
      Line : Integer)
   is
      pragma Unreferenced (Msg);
      Val : Natural := (if Line >= 0 then Line else 0);
      Buf : String (1 .. 12) := (others => '0');
      Idx : Positive := 12;
   begin
      Put_Str (ASCII.CR & ASCII.LF & "[NAKEDCORE-PANIC] Runtime check failed at line ");
      if Val = 0 then
         Put_Char ('0');
      else
         while Val > 0 and then Idx >= 1 loop
            Buf (Idx) := Character'Val (Character'Pos ('0') + (Val mod 10));
            Val := Val / 10;
            exit when Val = 0 or else Idx = 1;
            Idx := Idx - 1;
         end loop;
         Put_Str (Buf (Idx .. 12));
      end if;
      Put_Str (" - HALTING CPU." & ASCII.CR & ASCII.LF);

      --  Invoke PSCI SYSTEM_OFF (0x84000008):
      --    - At EL2 (NakedHyper Type-1 Hypervisor): PSCI conduit is SMC #0
      --    - At EL1 (NakedCore guest/unikernel):    PSCI conduit is HVC #0
      Asm ("movz x0, #0x0008" & ASCII.LF &
           "movk x0, #0x8400, lsl #16" & ASCII.LF &
           "mrs  x1, CurrentEL" & ASCII.LF &
           "lsr  x1, x1, #2" & ASCII.LF &
           "and  x1, x1, #3" & ASCII.LF &
           "cmp  x1, #2" & ASCII.LF &
           "b.ne 1f" & ASCII.LF &
           "smc  #0" & ASCII.LF &
           "b    2f" & ASCII.LF &
           "1: hvc #0" & ASCII.LF &
           "2:",
           Clobber  => "x0,x1",
           Volatile => True);

      loop
         Asm ("msr daifset, #15; wfi", Volatile => True);
      end loop;
   end Last_Chance_Handler;

end Last_Chance_Handler;
