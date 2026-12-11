------------------------------------------------------------------------------
--  NakedCore x86-64 Low-Level Hardware I/O, Atomics, and CPU Primitives    --
--  TRUSTED COMPUTING BASE (TCB): Inline assembly & volatile MMIO/Port I/O. --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with System;
with Interfaces; use Interfaces;

package NakedCore.Arch.X86_64.IO is

   procedure Out_8  (Port : Unsigned_16; Val : Unsigned_8);
   procedure Out_16 (Port : Unsigned_16; Val : Unsigned_16);
   procedure Out_32 (Port : Unsigned_16; Val : Unsigned_32);

   function In_8  (Port : Unsigned_16) return Unsigned_8;
   function In_16 (Port : Unsigned_16) return Unsigned_16;
   function In_32 (Port : Unsigned_16) return Unsigned_32;

   function MMIO_Read_32 (Phys : Unsigned_64) return Unsigned_32;
   procedure MMIO_Write_32 (Phys : Unsigned_64; Val : Unsigned_32);

   function Mem_Read_8  (Phys : Unsigned_64) return Unsigned_8;
   function Mem_Read_16 (Phys : Unsigned_64) return Unsigned_16;
   function Mem_Read_32 (Phys : Unsigned_64) return Unsigned_32;
   function Mem_Read_64 (Phys : Unsigned_64) return Unsigned_64;

   procedure Mem_Write_8  (Phys : Unsigned_64; Val : Unsigned_8);
   procedure Mem_Write_16 (Phys : Unsigned_64; Val : Unsigned_16);
   procedure Mem_Write_32 (Phys : Unsigned_64; Val : Unsigned_32);
   procedure Mem_Write_64 (Phys : Unsigned_64; Val : Unsigned_64);

   function Read_TSC return Unsigned_64;
   procedure CPU_Pause;
   procedure Memory_Fence;
   procedure Store_Fence;
   procedure Load_Fence;
   procedure Invalidate_Page (Addr : Unsigned_64);

   procedure CPUID
     (Leaf     : Unsigned_32;
      Sub_Leaf : Unsigned_32;
      EAX_Out  : out Unsigned_32;
      EBX_Out  : out Unsigned_32;
      ECX_Out  : out Unsigned_32;
      EDX_Out  : out Unsigned_32);

   procedure Try_RdRand (Val : out Unsigned_64; Success : out Boolean);

   function Atomic_Load_64 (Target : System.Address) return Unsigned_64;
   procedure Atomic_Store_64 (Target : System.Address; Val : Unsigned_64);
   function Atomic_Fetch_Add_64
     (Target : System.Address;
      Delta_V : Unsigned_64) return Unsigned_64;
   function Atomic_Compare_Exchange_64
     (Target   : System.Address;
      Expected : Unsigned_64;
      Desired  : Unsigned_64) return Boolean;

   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean;
   procedure Spin_Lock (Lock_Byte_Addr : System.Address);
   procedure Spin_Unlock (Lock_Byte_Addr : System.Address);

   procedure Load_IDTR (IDTR_Addr : System.Address);
   procedure Enable_Interrupts;
   procedure Disable_Interrupts;

   procedure QEMU_Debug_Exit (Code : Unsigned_32);
   procedure Halt_Forever with No_Return;

end NakedCore.Arch.X86_64.IO;
