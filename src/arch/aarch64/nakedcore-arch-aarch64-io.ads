------------------------------------------------------------------------------
--  NakedCore AArch64 Low-Level Hardware MMIO, System Registers & Atomics   --
--  TRUSTED COMPUTING BASE (TCB) — ARMv8-A Assembly & Volatile MMIO Layer.  --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with System;
with Interfaces; use Interfaces;

package NakedCore.Arch.AArch64.IO is

   function MMIO_Read_32 (Phys : Unsigned_64) return Unsigned_32;
   procedure MMIO_Write_32 (Phys : Unsigned_64; Val : Unsigned_32);

   function Mem_Read_8  (Phys : Unsigned_64) return Unsigned_8;
   function Mem_Read_16 (Phys : Unsigned_64) return Unsigned_16;
   function Mem_Read_32 (Phys : Unsigned_64) return Unsigned_32;
   function Mem_Read_64 (Phys : Unsigned_64) return Unsigned_64;

   function Mem_Read_BE32 (Phys : Unsigned_64) return Unsigned_32;
   function Mem_Read_BE64 (Phys : Unsigned_64) return Unsigned_64;

   procedure Mem_Write_8  (Phys : Unsigned_64; Val : Unsigned_8);
   procedure Mem_Write_16 (Phys : Unsigned_64; Val : Unsigned_16);
   procedure Mem_Write_32 (Phys : Unsigned_64; Val : Unsigned_32);
   procedure Mem_Write_64 (Phys : Unsigned_64; Val : Unsigned_64);

   function Read_CNTFRQ_EL0 return Unsigned_64;
   function Read_CNTPCT_EL0 return Unsigned_64;
   function Read_MPIDR_EL1 return Unsigned_64;

   procedure DMB_ISH;
   procedure DSB_ISH;
   procedure ISB;
   procedure CPU_Yield;
   procedure Send_Event;

   function Atomic_Load_64 (Target : System.Address) return Unsigned_64;
   procedure Atomic_Store_64 (Target : System.Address; Val : Unsigned_64);
   function Atomic_Fetch_Add_64
     (Target  : System.Address;
      Delta_V : Unsigned_64) return Unsigned_64;

   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean;
   procedure Spin_Lock (Lock_Byte_Addr : System.Address);
   procedure Spin_Unlock (Lock_Byte_Addr : System.Address);

   procedure Enable_IRQs;
   procedure Disable_IRQs;

   function PSCI_Call
     (Use_SMC : Boolean;
      Func_ID : Unsigned_64;
      Arg1    : Unsigned_64 := 0;
      Arg2    : Unsigned_64 := 0;
      Arg3    : Unsigned_64 := 0) return Integer_64;

   procedure Halt_Forever with No_Return;

end NakedCore.Arch.AArch64.IO;
