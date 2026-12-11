------------------------------------------------------------------------------
--  NakedCore Portable CPU, Multicore, Atomics & IPI Subsystem Interface    --
--  SPARK_Mode => On Specification; portable across x86-64 and ARM64.       --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with System;

package NakedCore.CPU
  with Abstract_State => (CPU_State with External => Async_Writers),
       Initializes    => CPU_State,
       SPARK_Mode     => On
is

   type Worker_Step_Access is access procedure (Core : Core_ID);

   procedure Register_Worker (Worker : Worker_Step_Access)
     with SPARK_Mode => Off;

   procedure Initialize_Multicore
     (Max_Cores    : Core_Count;
      Online_Cores : out Core_Count)
     with Global => (In_Out => CPU_State),
          Pre    => Max_Cores >= 1,
          Post   => Online_Cores >= 1 and then Online_Cores <= Max_Cores;

   function Current_Core return Core_ID
     with Volatile_Function,
          Global => CPU_State;

   function Detected_Cores return Core_Count
     with Volatile_Function,
          Global => CPU_State;

   function Online_Cores return Core_Count
     with Volatile_Function,
          Global => CPU_State;

   function Core_Is_Online (Core : Core_ID) return Boolean
     with Volatile_Function,
          Global => CPU_State;

   function Core_HW_ID (Core : Core_ID) return Byte
     with Volatile_Function,
          Global => CPU_State;

   function Core_NUMA_Node (Core : Core_ID) return Natural
     with Volatile_Function,
          Global => CPU_State;

   function Core_Iterations (Core : Core_ID) return Word_64
     with Volatile_Function,
          Global => CPU_State;

   procedure Full_Memory_Barrier
     with Global => (In_Out => CPU_State);

   procedure Pause
     with Global => (In_Out => CPU_State);

   procedure Send_IPI (Target_Core : Core_ID)
     with Global => (In_Out => CPU_State);

   function IPIs_Received return Word_64
     with Volatile_Function,
          Global => CPU_State;

   --  Portable low-level atomic & spinlock primitives for non-SPARK TCB workers
   function Atomic_Load_64 (Target : System.Address) return Word_64
     with SPARK_Mode => Off;
   function Atomic_Fetch_Add_64
     (Target  : System.Address;
      Delta_V : Word_64) return Word_64
     with SPARK_Mode => Off;
   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean
     with SPARK_Mode => Off;
   procedure Spin_Lock (Lock_Byte_Addr : System.Address)
     with SPARK_Mode => Off;
   procedure Spin_Unlock (Lock_Byte_Addr : System.Address)
     with SPARK_Mode => Off;

end NakedCore.CPU;
