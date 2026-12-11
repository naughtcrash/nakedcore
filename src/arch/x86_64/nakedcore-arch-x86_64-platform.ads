------------------------------------------------------------------------------
--  NakedCore x86-64 Platform Discovery, IDT, Monotonic TSC, Page Mapping,  --
--  ACPI/NUMA/VT-d Discovery, Local APIC, IPIs, and SMP AP Bringup.         --
--  TRUSTED COMPUTING BASE (TCB) — Architecture Hardware Layer.             --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with Interfaces; use Interfaces;

package NakedCore.Arch.X86_64.Platform is

   Max_Memory_Regions : constant := 32;
   subtype Region_Index is Positive range 1 .. Max_Memory_Regions;

   type Memory_Region is record
      Base      : Phys_Addr := 0;
      Length    : Word_64   := 0;
      Is_Usable : Boolean   := False;
   end record;

   type Memory_Region_Array is array (Region_Index) of Memory_Region;

   type Boot_Protocol_Kind is (Boot_Unknown, Boot_Multiboot2, Boot_PVH);

   type Platform_Capabilities is record
      Boot_Protocol    : Boot_Protocol_Kind := Boot_Unknown;
      CPU_Vendor       : String (1 .. 12)   := "UnknownCPU  ";
      Has_NX           : Boolean            := False;
      Has_SSE2         : Boolean            := False;
      Has_APIC         : Boolean            := False;
      Has_X2APIC       : Boolean            := False;
      Has_TSC          : Boolean            := False;
      Has_Invariant_TSC : Boolean           := False;
      Has_RdRand       : Boolean            := False;
      Has_IOMMU        : Boolean            := False;
      Detected_Cores   : Core_Count         := 1;
      Online_Cores     : Core_Count         := 1;
      NUMA_Nodes       : Positive           := 1;
      TSC_Hz           : Word_64            := 2_000_000_000;
      Usable_RAM_Bytes : Word_64            := 0;
      Kernel_Phys_Base : Phys_Addr          := 0;
      Kernel_Phys_End  : Phys_Addr          := 0;
      LAPIC_Phys_Base  : Phys_Addr          := 16#FEE0_0000#;
      IOMMU_Phys_Base  : Phys_Addr          := 0;
      Region_Count     : Natural            := 0;
      Regions          : Memory_Region_Array := (others => <>);
   end record;

   type AP_Worker_Procedure is access procedure (Core : Core_ID);

   procedure Initialize_Platform;

   function Get_Capabilities return Platform_Capabilities;

   function Clock_Ticks return Word_64;
   function TSC_Frequency_Hz return Word_64;
   function Clock_Microseconds return Word_64;
   function Clock_Nanoseconds return Word_64;
   procedure Delay_Microseconds (Micros : Word_64);

   procedure Ensure_Physical_Mapped
     (Phys_Base  : Phys_Addr;
      Size_Bytes : Word_64;
      Is_MMIO    : Boolean;
      Success    : out Boolean);

   procedure Lock_Trampoline_WX;

   function Current_Core_ID return Core_ID;
   function Core_LAPIC_ID (Core : Core_ID) return Byte;
   function Core_NUMA_Domain (Core : Core_ID) return Natural;
   function Core_Is_Online (Core : Core_ID) return Boolean;
   function Core_Loop_Iterations (Core : Core_ID) return Word_64;

   procedure Set_AP_Worker (Worker : AP_Worker_Procedure);
   procedure Start_Application_Processors
     (Max_Cores_To_Boot : Core_Count;
      Online_Count      : out Core_Count);

   procedure Send_Wakeup_IPI (Target_Core : Core_ID);
   function Total_IPIs_Received return Word_64;

   procedure Start_LAPIC_Periodic_Timer (Initial_Count : Word_32);
   function LAPIC_Timer_Ticks return Word_64;

   procedure Exception_Report
     (Vector     : Unsigned_64;
      Error_Code : Unsigned_64;
      RIP        : Unsigned_64;
      RSP        : Unsigned_64;
      CR2        : Unsigned_64)
     with Export,
          Convention    => C,
          External_Name => "nakedcore_x86_exception_report";

   procedure Panic_And_Halt (Message : String) with No_Return;
   procedure Clean_Shutdown (Exit_Success : Boolean) with No_Return;

end NakedCore.Arch.X86_64.Platform;
