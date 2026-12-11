pragma SPARK_Mode (Off);

with System.Machine_Code;     use System.Machine_Code;
with System.Storage_Elements; use System.Storage_Elements;

package body NakedCore.Arch.X86_64.IO is

   procedure Out_8 (Port : Unsigned_16; Val : Unsigned_8) is
   begin
      Asm ("outb %0, %1",
           Inputs   => (Unsigned_8'Asm_Input ("a", Val),
                        Unsigned_16'Asm_Input ("d", Port)),
           Volatile => True);
   end Out_8;

   procedure Out_16 (Port : Unsigned_16; Val : Unsigned_16) is
   begin
      Asm ("outw %0, %1",
           Inputs   => (Unsigned_16'Asm_Input ("a", Val),
                        Unsigned_16'Asm_Input ("d", Port)),
           Volatile => True);
   end Out_16;

   procedure Out_32 (Port : Unsigned_16; Val : Unsigned_32) is
   begin
      Asm ("outl %0, %1",
           Inputs   => (Unsigned_32'Asm_Input ("a", Val),
                        Unsigned_16'Asm_Input ("d", Port)),
           Volatile => True);
   end Out_32;

   function In_8 (Port : Unsigned_16) return Unsigned_8 is
      Res : Unsigned_8;
   begin
      Asm ("inb %1, %0",
           Outputs  => Unsigned_8'Asm_Output ("=a", Res),
           Inputs   => Unsigned_16'Asm_Input ("d", Port),
           Volatile => True);
      return Res;
   end In_8;

   function In_16 (Port : Unsigned_16) return Unsigned_16 is
      Res : Unsigned_16;
   begin
      Asm ("inw %1, %0",
           Outputs  => Unsigned_16'Asm_Output ("=a", Res),
           Inputs   => Unsigned_16'Asm_Input ("d", Port),
           Volatile => True);
      return Res;
   end In_16;

   function In_32 (Port : Unsigned_16) return Unsigned_32 is
      Res : Unsigned_32;
   begin
      Asm ("inl %1, %0",
           Outputs  => Unsigned_32'Asm_Output ("=a", Res),
           Inputs   => Unsigned_16'Asm_Input ("d", Port),
           Volatile => True);
      return Res;
   end In_32;

   function MMIO_Read_32 (Phys : Unsigned_64) return Unsigned_32 is
      Res : Unsigned_32;
   begin
      Asm ("movl (%1), %0",
           Outputs  => Unsigned_32'Asm_Output ("=r", Res),
           Inputs   => Unsigned_64'Asm_Input ("r", Phys),
           Clobber  => "memory",
           Volatile => True);
      return Res;
   end MMIO_Read_32;

   procedure MMIO_Write_32 (Phys : Unsigned_64; Val : Unsigned_32) is
   begin
      Asm ("movl %1, (%0)",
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

   function Read_TSC return Unsigned_64 is
      Lo, Hi : Unsigned_32;
   begin
      Asm ("rdtsc",
           Outputs  => (Unsigned_32'Asm_Output ("=a", Lo),
                        Unsigned_32'Asm_Output ("=d", Hi)),
           Volatile => True);
      return Shift_Left (Unsigned_64 (Hi), 32) or Unsigned_64 (Lo);
   end Read_TSC;

   procedure CPU_Pause is
   begin
      Asm ("pause", Volatile => True);
   end CPU_Pause;

   procedure Memory_Fence is
   begin
      Asm ("mfence", Clobber => "memory", Volatile => True);
   end Memory_Fence;

   procedure Store_Fence is
   begin
      Asm ("sfence", Clobber => "memory", Volatile => True);
   end Store_Fence;

   procedure Load_Fence is
   begin
      Asm ("lfence", Clobber => "memory", Volatile => True);
   end Load_Fence;

   procedure Invalidate_Page (Addr : Unsigned_64) is
   begin
      Asm ("invlpg (%0)",
           Inputs   => Unsigned_64'Asm_Input ("r", Addr),
           Clobber  => "memory",
           Volatile => True);
   end Invalidate_Page;

   procedure CPUID
     (Leaf     : Unsigned_32;
      Sub_Leaf : Unsigned_32;
      EAX_Out  : out Unsigned_32;
      EBX_Out  : out Unsigned_32;
      ECX_Out  : out Unsigned_32;
      EDX_Out  : out Unsigned_32)
   is
   begin
      Asm ("cpuid",
           Outputs  => (Unsigned_32'Asm_Output ("=a", EAX_Out),
                        Unsigned_32'Asm_Output ("=b", EBX_Out),
                        Unsigned_32'Asm_Output ("=c", ECX_Out),
                        Unsigned_32'Asm_Output ("=d", EDX_Out)),
           Inputs   => (Unsigned_32'Asm_Input ("a", Leaf),
                        Unsigned_32'Asm_Input ("c", Sub_Leaf)),
           Volatile => True);
   end CPUID;

   procedure Try_RdRand (Val : out Unsigned_64; Success : out Boolean) is
      R  : Unsigned_64 := 0;
      OK : Unsigned_8  := 0;
   begin
      Asm ("rdrand %0; setc %1",
           Outputs  => (Unsigned_64'Asm_Output ("=r", R),
                        Unsigned_8'Asm_Output ("=qm", OK)),
           Volatile => True);
      Val     := R;
      Success := (OK /= 0);
   end Try_RdRand;

   function Atomic_Load_64 (Target : System.Address) return Unsigned_64 is
      Res : Unsigned_64;
   begin
      Asm ("movq (%1), %0",
           Outputs  => Unsigned_64'Asm_Output ("=r", Res),
           Inputs   => System.Address'Asm_Input ("r", Target),
           Clobber  => "memory",
           Volatile => True);
      return Res;
   end Atomic_Load_64;

   procedure Atomic_Store_64 (Target : System.Address; Val : Unsigned_64) is
   begin
      Asm ("movq %1, (%0); mfence",
           Inputs   => (System.Address'Asm_Input ("r", Target),
                        Unsigned_64'Asm_Input ("r", Val)),
           Clobber  => "memory",
           Volatile => True);
   end Atomic_Store_64;

   function Atomic_Fetch_Add_64
     (Target  : System.Address;
      Delta_V : Unsigned_64) return Unsigned_64
   is
      Tmp : Unsigned_64 := Delta_V;
   begin
      Asm ("lock xaddq %0, (%1)",
           Outputs  => Unsigned_64'Asm_Output ("+r", Tmp),
           Inputs   => System.Address'Asm_Input ("r", Target),
           Clobber  => "memory",
           Volatile => True);
      return Tmp;
   end Atomic_Fetch_Add_64;

   function Atomic_Compare_Exchange_64
     (Target   : System.Address;
      Expected : Unsigned_64;
      Desired  : Unsigned_64) return Boolean
   is
      Acc : Unsigned_64 := Expected;
      OK  : Unsigned_8  := 0;
   begin
      Asm ("lock cmpxchgq %3, (%2); sete %1",
           Outputs  => (Unsigned_64'Asm_Output ("+a", Acc),
                        Unsigned_8'Asm_Output ("=qm", OK)),
           Inputs   => (System.Address'Asm_Input ("r", Target),
                        Unsigned_64'Asm_Input ("r", Desired)),
           Clobber  => "memory",
           Volatile => True);
      return OK /= 0;
   end Atomic_Compare_Exchange_64;

   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean is
      Prev : Unsigned_8 := 1;
   begin
      Asm ("xchgb %0, (%1)",
           Outputs  => Unsigned_8'Asm_Output ("+r", Prev),
           Inputs   => System.Address'Asm_Input ("r", Lock_Byte_Addr),
           Clobber  => "memory",
           Volatile => True);
      return Prev = 0;
   end Spin_Try_Lock;

   procedure Spin_Lock (Lock_Byte_Addr : System.Address) is
   begin
      while not Spin_Try_Lock (Lock_Byte_Addr) loop
         CPU_Pause;
      end loop;
   end Spin_Lock;

   procedure Spin_Unlock (Lock_Byte_Addr : System.Address) is
   begin
      Asm ("movb $0, (%0)",
           Inputs   => System.Address'Asm_Input ("r", Lock_Byte_Addr),
           Clobber  => "memory",
           Volatile => True);
   end Spin_Unlock;

   procedure Load_IDTR (IDTR_Addr : System.Address) is
   begin
      Asm ("lidt (%0)",
           Inputs   => System.Address'Asm_Input ("r", IDTR_Addr),
           Clobber  => "memory",
           Volatile => True);
   end Load_IDTR;

   procedure Enable_Interrupts is
   begin
      Asm ("sti", Volatile => True);
   end Enable_Interrupts;

   procedure Disable_Interrupts is
   begin
      Asm ("cli", Volatile => True);
   end Disable_Interrupts;

   procedure QEMU_Debug_Exit (Code : Unsigned_32) is
   begin
      Out_32 (16#00F4#, Code);
   end QEMU_Debug_Exit;

   procedure Halt_Forever is
   begin
      loop
         Asm ("cli; hlt", Volatile => True);
      end loop;
   end Halt_Forever;

end NakedCore.Arch.X86_64.IO;
