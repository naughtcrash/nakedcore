pragma SPARK_Mode (Off);

with Interfaces;                     use Interfaces;
with NakedCore.Arch.X86_64.IO;       use NakedCore.Arch.X86_64.IO;
with NakedCore.Arch.X86_64.Platform;

package body NakedCore.Arch.Active_Platform is
   package P renames NakedCore.Arch.X86_64.Platform;

   App_Worker : Worker_Callback_Access := null;

   procedure Forward_Worker (Core : Core_ID) is
   begin
      if App_Worker /= null then
         App_Worker (Core);
      end if;
   end Forward_Worker;

   procedure Initialize_Platform is
   begin
      P.Initialize_Platform;
   end Initialize_Platform;

   procedure Finalize_Single_Core_WX is
   begin
      P.Lock_Trampoline_WX;
   end Finalize_Single_Core_WX;

   function Target_Arch return Architecture_Kind is
   begin
      return Arch_X86_64;
   end Target_Arch;

   function Target_Arch_Name return String is
   begin
      return "x86_64";
   end Target_Arch_Name;

   function Get_Platform_Info return Platform_Info is
      C    : constant P.Platform_Capabilities := P.Get_Capabilities;
      Info : Platform_Info;
   begin
      Info.Arch             := Arch_X86_64;
      Info.Has_NX           := C.Has_NX;
      Info.Has_SIMD         := C.Has_SSE2;
      Info.Has_IRQ_Ctrl     := C.Has_APIC;
      Info.Has_HW_RNG       := C.Has_RdRand;
      Info.Has_IOMMU        := C.Has_IOMMU;
      Info.Detected_Cores   := C.Detected_Cores;
      Info.Online_Cores     := C.Online_Cores;
      Info.NUMA_Nodes       := C.NUMA_Nodes;
      Info.Timer_Hz         := C.TSC_Hz;
      Info.Usable_RAM_Bytes := C.Usable_RAM_Bytes;
      Info.DRAM_Base_Phys   := 0;
      Info.Kernel_Phys_Base := C.Kernel_Phys_Base;
      Info.Kernel_Phys_End  := C.Kernel_Phys_End;
      Info.Region_Count     := C.Region_Count;
      for I in 1 .. C.Region_Count loop
         Info.Regions (I) :=
           (Base      => C.Regions (I).Base,
            Length    => C.Regions (I).Length,
            Is_Usable => C.Regions (I).Is_Usable);
      end loop;
      return Info;
   end Get_Platform_Info;

   function Clock_Microseconds return Word_64 is
   begin
      return P.Clock_Microseconds;
   end Clock_Microseconds;

   function Clock_Nanoseconds return Word_64 is
   begin
      return P.Clock_Nanoseconds;
   end Clock_Nanoseconds;

   procedure Delay_Microseconds (Micros : Word_64) is
   begin
      P.Delay_Microseconds (Micros);
   end Delay_Microseconds;

   procedure Zeroize_Physical_Page (Phys : Phys_Addr) is
   begin
      for Off in 0 .. (Page_Size_Bytes / 8) - 1 loop
         Mem_Write_64 (Phys + Word_64 (Off * 8), 0);
      end loop;
   end Zeroize_Physical_Page;

   function Current_Core_ID return Core_ID is
   begin
      return P.Current_Core_ID;
   end Current_Core_ID;

   function Core_HW_ID (Core : Core_ID) return Byte is
   begin
      return P.Core_LAPIC_ID (Core);
   end Core_HW_ID;

   function Core_NUMA_Domain (Core : Core_ID) return Natural is
   begin
      return P.Core_NUMA_Domain (Core);
   end Core_NUMA_Domain;

   function Core_Is_Online (Core : Core_ID) return Boolean is
   begin
      return P.Core_Is_Online (Core);
   end Core_Is_Online;

   function Core_Loop_Iterations (Core : Core_ID) return Word_64 is
   begin
      return P.Core_Loop_Iterations (Core);
   end Core_Loop_Iterations;

   procedure Set_AP_Worker (Worker : Worker_Callback_Access) is
   begin
      App_Worker := Worker;
      P.Set_AP_Worker (Forward_Worker'Access);
   end Set_AP_Worker;

   procedure Start_Application_Processors
     (Max_Cores_To_Boot : Core_Count;
      Online_Count      : out Core_Count)
   is
   begin
      P.Start_Application_Processors (Max_Cores_To_Boot, Online_Count);
   end Start_Application_Processors;

   procedure Send_Wakeup_IPI (Target_Core : Core_ID) is
   begin
      P.Send_Wakeup_IPI (Target_Core);
   end Send_Wakeup_IPI;

   function Total_IPIs_Received return Word_64 is
   begin
      return P.Total_IPIs_Received;
   end Total_IPIs_Received;

   procedure Full_Memory_Barrier is
   begin
      Memory_Fence;
   end Full_Memory_Barrier;

   procedure CPU_Pause is
   begin
      NakedCore.Arch.X86_64.IO.CPU_Pause;
   end CPU_Pause;

   function Atomic_Load_64 (Target : System.Address) return Word_64 is
   begin
      return NakedCore.Arch.X86_64.IO.Atomic_Load_64 (Target);
   end Atomic_Load_64;

   function Atomic_Fetch_Add_64
     (Target  : System.Address;
      Delta_V : Word_64) return Word_64
   is
   begin
      return NakedCore.Arch.X86_64.IO.Atomic_Fetch_Add_64 (Target, Delta_V);
   end Atomic_Fetch_Add_64;

   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean is
   begin
      return NakedCore.Arch.X86_64.IO.Spin_Try_Lock (Lock_Byte_Addr);
   end Spin_Try_Lock;

   procedure Spin_Lock (Lock_Byte_Addr : System.Address) is
   begin
      NakedCore.Arch.X86_64.IO.Spin_Lock (Lock_Byte_Addr);
   end Spin_Lock;

   procedure Spin_Unlock (Lock_Byte_Addr : System.Address) is
   begin
      NakedCore.Arch.X86_64.IO.Spin_Unlock (Lock_Byte_Addr);
   end Spin_Unlock;

   procedure Panic_And_Halt (Message : String) is
   begin
      P.Panic_And_Halt (Message);
   end Panic_And_Halt;

   procedure Clean_Shutdown (Exit_Success : Boolean) is
   begin
      P.Clean_Shutdown (Exit_Success);
   end Clean_Shutdown;

end NakedCore.Arch.Active_Platform;
