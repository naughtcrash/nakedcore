pragma SPARK_Mode (Off);

with NakedCore.Arch.Active_Platform;

package body NakedCore.CPU
  with SPARK_Mode => Off
is
   package Plat renames NakedCore.Arch.Active_Platform;

   Registered : Worker_Step_Access := null;

   procedure Bridge_Worker (Core : Core_ID) is
   begin
      if Registered /= null then
         Registered (Core);
      end if;
   end Bridge_Worker;

   procedure Register_Worker (Worker : Worker_Step_Access) is
   begin
      Registered := Worker;
      Plat.Set_AP_Worker (Bridge_Worker'Access);
   end Register_Worker;

   procedure Initialize_Multicore
     (Max_Cores    : Core_Count;
      Online_Cores : out Core_Count)
   is
   begin
      Plat.Start_Application_Processors
        (Max_Cores_To_Boot => Max_Cores,
         Online_Count      => Online_Cores);
      if Online_Cores = 0 then
         Online_Cores := 1;
      elsif Online_Cores > Max_Cores then
         Online_Cores := Max_Cores;
      end if;
   end Initialize_Multicore;

   function Current_Core return Core_ID is
   begin
      return Plat.Current_Core_ID;
   end Current_Core;

   function Detected_Cores return Core_Count is
   begin
      return Plat.Get_Platform_Info.Detected_Cores;
   end Detected_Cores;

   function Online_Cores return Core_Count is
   begin
      return Plat.Get_Platform_Info.Online_Cores;
   end Online_Cores;

   function Core_Is_Online (Core : Core_ID) return Boolean is
   begin
      return Plat.Core_Is_Online (Core);
   end Core_Is_Online;

   function Core_HW_ID (Core : Core_ID) return Byte is
   begin
      return Plat.Core_HW_ID (Core);
   end Core_HW_ID;

   function Core_NUMA_Node (Core : Core_ID) return Natural is
   begin
      return Plat.Core_NUMA_Domain (Core);
   end Core_NUMA_Node;

   function Core_Iterations (Core : Core_ID) return Word_64 is
   begin
      return Plat.Core_Loop_Iterations (Core);
   end Core_Iterations;

   procedure Full_Memory_Barrier is
   begin
      Plat.Full_Memory_Barrier;
   end Full_Memory_Barrier;

   procedure Pause is
   begin
      Plat.CPU_Pause;
   end Pause;

   procedure Send_IPI (Target_Core : Core_ID) is
   begin
      Plat.Send_Wakeup_IPI (Target_Core);
   end Send_IPI;

   function IPIs_Received return Word_64 is
   begin
      return Plat.Total_IPIs_Received;
   end IPIs_Received;

   function Atomic_Load_64 (Target : System.Address) return Word_64 is
   begin
      return Plat.Atomic_Load_64 (Target);
   end Atomic_Load_64;

   function Atomic_Fetch_Add_64
     (Target  : System.Address;
      Delta_V : Word_64) return Word_64
   is
   begin
      return Plat.Atomic_Fetch_Add_64 (Target, Delta_V);
   end Atomic_Fetch_Add_64;

   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean is
   begin
      return Plat.Spin_Try_Lock (Lock_Byte_Addr);
   end Spin_Try_Lock;

   procedure Spin_Lock (Lock_Byte_Addr : System.Address) is
   begin
      Plat.Spin_Lock (Lock_Byte_Addr);
   end Spin_Lock;

   procedure Spin_Unlock (Lock_Byte_Addr : System.Address) is
   begin
      Plat.Spin_Unlock (Lock_Byte_Addr);
   end Spin_Unlock;

end NakedCore.CPU;
