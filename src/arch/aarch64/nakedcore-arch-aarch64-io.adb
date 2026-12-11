pragma SPARK_Mode (Off);

with System.Machine_Code;     use System.Machine_Code;
with System.Storage_Elements; use System.Storage_Elements;

package body NakedCore.Arch.AArch64.IO is

   function PSCI_HVC
     (F, A1, A2, A3 : Unsigned_64) return Integer_64
     with Import, Convention => C, External_Name => "nc_psci_hvc";

   function PSCI_SMC
     (F, A1, A2, A3 : Unsigned_64) return Integer_64
     with Import, Convention => C, External_Name => "nc_psci_smc";

   function MMIO_Read_32 (Phys : Unsigned_64) return Unsigned_32 is
      Res : Unsigned_32;
   begin
      Asm ("ldr %w0, [%1]",
           Outputs  => Unsigned_32'Asm_Output ("=r", Res),
           Inputs   => Unsigned_64'Asm_Input ("r", Phys),
           Clobber  => "memory",
           Volatile => True);
      return Res;
   end MMIO_Read_32;

   procedure MMIO_Write_32 (Phys : Unsigned_64; Val : Unsigned_32) is
   begin
      Asm ("str %w1, [%0]",
           Inputs   => (Unsigned_64'Asm_Input ("r", Phys),
                        Unsigned_32'Asm_Input ("r", Val)),
           Clobber  => "memory",
           Volatile => True);
   end MMIO_Write_32;

   function Mem_Read_8 (Phys : Unsigned_64) return Unsigned_8 is
      V : Unsigned_8
        with Address => To_Address (Integer_Address (Phys)), Import, Volatile;
   begin
      return V;
   end Mem_Read_8;

   function Mem_Read_16 (Phys : Unsigned_64) return Unsigned_16 is
      B0 : constant Unsigned_16 := Unsigned_16 (Mem_Read_8 (Phys));
      B1 : constant Unsigned_16 := Unsigned_16 (Mem_Read_8 (Phys + 1));
   begin
      return B0 or Shift_Left (B1, 8);
   end Mem_Read_16;

   function Mem_Read_32 (Phys : Unsigned_64) return Unsigned_32 is
      W0 : constant Unsigned_32 := Unsigned_32 (Mem_Read_16 (Phys));
      W1 : constant Unsigned_32 := Unsigned_32 (Mem_Read_16 (Phys + 2));
   begin
      return W0 or Shift_Left (W1, 16);
   end Mem_Read_32;

   function Mem_Read_64 (Phys : Unsigned_64) return Unsigned_64 is
      L0 : constant Unsigned_64 := Unsigned_64 (Mem_Read_32 (Phys));
      L1 : constant Unsigned_64 := Unsigned_64 (Mem_Read_32 (Phys + 4));
   begin
      return L0 or Shift_Left (L1, 32);
   end Mem_Read_64;

   function Mem_Read_BE32 (Phys : Unsigned_64) return Unsigned_32 is
      B0 : constant Unsigned_32 := Unsigned_32 (Mem_Read_8 (Phys + 0));
      B1 : constant Unsigned_32 := Unsigned_32 (Mem_Read_8 (Phys + 1));
      B2 : constant Unsigned_32 := Unsigned_32 (Mem_Read_8 (Phys + 2));
      B3 : constant Unsigned_32 := Unsigned_32 (Mem_Read_8 (Phys + 3));
   begin
      return Shift_Left (B0, 24)
        or Shift_Left (B1, 16)
        or Shift_Left (B2, 8)
        or B3;
   end Mem_Read_BE32;

   function Mem_Read_BE64 (Phys : Unsigned_64) return Unsigned_64 is
      Hi : constant Unsigned_64 := Unsigned_64 (Mem_Read_BE32 (Phys));
      Lo : constant Unsigned_64 := Unsigned_64 (Mem_Read_BE32 (Phys + 4));
   begin
      return Shift_Left (Hi, 32) or Lo;
   end Mem_Read_BE64;

   procedure Mem_Write_8 (Phys : Unsigned_64; Val : Unsigned_8) is
      V : Unsigned_8
        with Address => To_Address (Integer_Address (Phys)), Import, Volatile;
   begin
      V := Val;
   end Mem_Write_8;

   procedure Mem_Write_16 (Phys : Unsigned_64; Val : Unsigned_16) is
   begin
      Mem_Write_8 (Phys,     Unsigned_8 (Val and 16#FF#));
      Mem_Write_8 (Phys + 1, Unsigned_8 (Shift_Right (Val, 8) and 16#FF#));
   end Mem_Write_16;

   procedure Mem_Write_32 (Phys : Unsigned_64; Val : Unsigned_32) is
   begin
      Mem_Write_16 (Phys,     Unsigned_16 (Val and 16#FFFF#));
      Mem_Write_16 (Phys + 2, Unsigned_16 (Shift_Right (Val, 16) and 16#FFFF#));
   end Mem_Write_32;

   procedure Mem_Write_64 (Phys : Unsigned_64; Val : Unsigned_64) is
   begin
      Mem_Write_32 (Phys,     Unsigned_32 (Val and 16#FFFF_FFFF#));
      Mem_Write_32 (Phys + 4, Unsigned_32 (Shift_Right (Val, 32) and 16#FFFF_FFFF#));
   end Mem_Write_64;

   function Read_CNTFRQ_EL0 return Unsigned_64 is
      Res : Unsigned_64;
   begin
      Asm ("mrs %0, cntfrq_el0",
           Outputs  => Unsigned_64'Asm_Output ("=r", Res),
           Volatile => True);
      return Res;
   end Read_CNTFRQ_EL0;

   function Read_CNTPCT_EL0 return Unsigned_64 is
      Res : Unsigned_64;
   begin
      Asm ("isb; mrs %0, cntpct_el0",
           Outputs  => Unsigned_64'Asm_Output ("=r", Res),
           Volatile => True);
      return Res;
   end Read_CNTPCT_EL0;

   function Read_MPIDR_EL1 return Unsigned_64 is
      Res : Unsigned_64;
   begin
      Asm ("mrs %0, mpidr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", Res),
           Volatile => True);
      return Res;
   end Read_MPIDR_EL1;

   procedure DMB_ISH is
   begin
      Asm ("dmb ish", Clobber => "memory", Volatile => True);
   end DMB_ISH;

   procedure DSB_ISH is
   begin
      Asm ("dsb ish", Clobber => "memory", Volatile => True);
   end DSB_ISH;

   procedure ISB is
   begin
      Asm ("isb", Clobber => "memory", Volatile => True);
   end ISB;

   procedure CPU_Yield is
   begin
      Asm ("yield", Volatile => True);
   end CPU_Yield;

   procedure Send_Event is
   begin
      Asm ("sev", Volatile => True);
   end Send_Event;

   function Atomic_Load_64 (Target : System.Address) return Unsigned_64 is
      Res : Unsigned_64;
   begin
      Asm ("ldar %0, [%1]",
           Outputs  => Unsigned_64'Asm_Output ("=r", Res),
           Inputs   => System.Address'Asm_Input ("r", Target),
           Clobber  => "memory",
           Volatile => True);
      return Res;
   end Atomic_Load_64;

   procedure Atomic_Store_64 (Target : System.Address; Val : Unsigned_64) is
   begin
      Asm ("stlr %1, [%0]",
           Inputs   => (System.Address'Asm_Input ("r", Target),
                        Unsigned_64'Asm_Input ("r", Val)),
           Clobber  => "memory",
           Volatile => True);
   end Atomic_Store_64;

   function Atomic_Fetch_Add_64
     (Target  : System.Address;
      Delta_V : Unsigned_64) return Unsigned_64
   is
      Old_Val : Unsigned_64;
      New_Val : Unsigned_64;
      Stat    : Unsigned_32;
   begin
      Asm ("1: ldaxr %0, [%3]" & ASCII.LF &
           "   add   %1, %0, %4" & ASCII.LF &
           "   stlxr %w2, %1, [%3]" & ASCII.LF &
           "   cbnz  %w2, 1b",
           Outputs  => (Unsigned_64'Asm_Output ("=&r", Old_Val),
                        Unsigned_64'Asm_Output ("=&r", New_Val),
                        Unsigned_32'Asm_Output ("=&r", Stat)),
           Inputs   => (System.Address'Asm_Input ("r", Target),
                        Unsigned_64'Asm_Input ("r", Delta_V)),
           Clobber  => "memory",
           Volatile => True);
      return Old_Val;
   end Atomic_Fetch_Add_64;

   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean is
      Prev : Unsigned_32;
      Stat : Unsigned_32;
      One  : constant Unsigned_32 := 1;
   begin
      Asm ("ldaxrb %w0, [%2]" & ASCII.LF &
           "cbnz   %w0, 1f" & ASCII.LF &
           "stlxrb %w1, %w3, [%2]" & ASCII.LF &
           "cbz    %w1, 2f" & ASCII.LF &
           "1: mov %w0, #1" & ASCII.LF &
           "2:",
           Outputs  => (Unsigned_32'Asm_Output ("=&r", Prev),
                        Unsigned_32'Asm_Output ("=&r", Stat)),
           Inputs   => (System.Address'Asm_Input ("r", Lock_Byte_Addr),
                        Unsigned_32'Asm_Input ("r", One)),
           Clobber  => "memory",
           Volatile => True);
      return Prev = 0;
   end Spin_Try_Lock;

   procedure Spin_Lock (Lock_Byte_Addr : System.Address) is
   begin
      while not Spin_Try_Lock (Lock_Byte_Addr) loop
         CPU_Yield;
      end loop;
   end Spin_Lock;

   procedure Spin_Unlock (Lock_Byte_Addr : System.Address) is
   begin
      Asm ("stlrb wzr, [%0]",
           Inputs   => System.Address'Asm_Input ("r", Lock_Byte_Addr),
           Clobber  => "memory",
           Volatile => True);
   end Spin_Unlock;

   procedure Enable_IRQs is
   begin
      Asm ("msr daifclr, #2; isb", Volatile => True);
   end Enable_IRQs;

   procedure Disable_IRQs is
   begin
      Asm ("msr daifset, #2; isb", Volatile => True);
   end Disable_IRQs;

   function PSCI_Call
     (Use_SMC : Boolean;
      Func_ID : Unsigned_64;
      Arg1    : Unsigned_64 := 0;
      Arg2    : Unsigned_64 := 0;
      Arg3    : Unsigned_64 := 0) return Integer_64
   is
   begin
      if Use_SMC then
         return PSCI_SMC (Func_ID, Arg1, Arg2, Arg3);
      else
         return PSCI_HVC (Func_ID, Arg1, Arg2, Arg3);
      end if;
   end PSCI_Call;

   procedure Halt_Forever is
   begin
      loop
         Asm ("msr daifset, #15; wfi", Volatile => True);
      end loop;
   end Halt_Forever;

end NakedCore.Arch.AArch64.IO;
