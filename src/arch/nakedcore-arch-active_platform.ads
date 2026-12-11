------------------------------------------------------------------------------
--  NakedCore Internal Architecture-Portable Platform Bridge                --
--  Implemented separately by src/arch/x86_64 and src/arch/aarch64 so that  --
--  NakedCore.Boot, NakedCore.Boot.Memory, and NakedCore.CPU remain 100%    --
--  single-source across x86-64 and ARM64.                                  --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with System;

package NakedCore.Arch.Active_Platform is

   Max_Memory_Regions : constant := 32;
   subtype Region_Index is Positive range 1 .. Max_Memory_Regions;

   type Memory_Region is record
      Base      : Phys_Addr := 0;
      Length    : Word_64   := 0;
      Is_Usable : Boolean   := False;
   end record;

   type Memory_Region_Array is array (Region_Index) of Memory_Region;

   type Platform_Info is record
      Arch             : Architecture_Kind   := Arch_X86_64;
      Has_NX           : Boolean             := True;
      Has_SIMD         : Boolean             := True;
      Has_IRQ_Ctrl     : Boolean             := True;
      Has_HW_RNG       : Boolean             := False;
      Has_IOMMU        : Boolean             := False;
      Detected_Cores   : Core_Count          := 1;
      Online_Cores     : Core_Count          := 1;
      NUMA_Nodes       : Positive            := 1;
      Timer_Hz         : Word_64             := 1_000_000;
      Usable_RAM_Bytes : Word_64             := 0;
      DRAM_Base_Phys   : Phys_Addr           := 0;
      Kernel_Phys_Base : Phys_Addr           := 0;
      Kernel_Phys_End  : Phys_Addr           := 0;
      Region_Count     : Natural             := 0;
      Regions          : Memory_Region_Array := (others => <>);
   end record;

   type Worker_Callback_Access is access procedure (Core : Core_ID);

   procedure Initialize_Platform;
   procedure Finalize_Single_Core_WX;

   function Target_Arch return Architecture_Kind;
   function Target_Arch_Name return String;
   function Get_Platform_Info return Platform_Info;

   function Clock_Microseconds return Word_64;
   function Clock_Nanoseconds return Word_64;
   procedure Delay_Microseconds (Micros : Word_64);

   procedure Zeroize_Physical_Page (Phys : Phys_Addr);

   function Current_Core_ID return Core_ID;
   function Core_HW_ID (Core : Core_ID) return Byte;
   function Core_NUMA_Domain (Core : Core_ID) return Natural;
   function Core_Is_Online (Core : Core_ID) return Boolean;
   function Core_Loop_Iterations (Core : Core_ID) return Word_64;

   procedure Set_AP_Worker (Worker : Worker_Callback_Access);
   procedure Start_Application_Processors
     (Max_Cores_To_Boot : Core_Count;
      Online_Count      : out Core_Count);

   procedure Send_Wakeup_IPI (Target_Core : Core_ID);
   function Total_IPIs_Received return Word_64;

   procedure Full_Memory_Barrier;
   procedure CPU_Pause;
   function Atomic_Load_64 (Target : System.Address) return Word_64;
   function Atomic_Fetch_Add_64
     (Target  : System.Address;
      Delta_V : Word_64) return Word_64;
   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean;
   procedure Spin_Lock (Lock_Byte_Addr : System.Address);
   procedure Spin_Unlock (Lock_Byte_Addr : System.Address);

   procedure Panic_And_Halt (Message : String) with No_Return;
   procedure Clean_Shutdown (Exit_Success : Boolean) with No_Return;

end NakedCore.Arch.Active_Platform;
