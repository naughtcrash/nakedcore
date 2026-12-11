------------------------------------------------------------------------------
--  NakedCore Portable Foundation & Bootstrapping Interface                 --
--  SPARK_Mode => On Specification wrapping Architecture Boot/Clock/Panic.  --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with NakedCore.Drivers.Serial;

package NakedCore.Boot
  with Abstract_State => (Boot_State with External => Async_Writers),
       Initializes    => Boot_State,
       SPARK_Mode     => On
is

   type Hardware_Summary is record
      Arch             : Architecture_Kind := Arch_X86_64;
      Has_NX           : Boolean           := False;
      Has_SSE2         : Boolean           := False;
      Has_APIC         : Boolean           := False;
      Has_RdRand       : Boolean           := False;
      Has_IOMMU        : Boolean           := False;
      Detected_Cores   : Core_Count        := 1;
      NUMA_Nodes       : Positive          := 1;
      TSC_Hz           : Word_64           := 2_000_000_000;
      Usable_RAM_Bytes : Word_64           := 0;
   end record;

   procedure Initialize (Emit_Banner : Boolean := True)
     with Global => (In_Out => (Boot_State,
                                NakedCore.Drivers.Serial.Serial_State));

   function Is_Initialized return Boolean
     with Volatile_Function,
          Global => Boot_State;

   function Active_Architecture return Architecture_Kind
     with Volatile_Function,
          Global => Boot_State;

   function Get_Hardware_Summary return Hardware_Summary
     with Volatile_Function,
          Global => Boot_State;

   function Clock_Nanoseconds return Word_64
     with Volatile_Function,
          Global => Boot_State;

   function Clock_Microseconds return Word_64
     with Volatile_Function,
          Global => Boot_State;

   procedure Delay_Microseconds (Micros : Word_64)
     with Global => (In_Out => Boot_State);

   procedure Panic (Reason : String)
     with Global    => (In_Out => (Boot_State,
                                   NakedCore.Drivers.Serial.Serial_State)),
          Pre       => Reason'Length <= 512,
          No_Return;

   procedure Shutdown (Success : Boolean := True)
     with Global    => (In_Out => Boot_State),
          No_Return;

end NakedCore.Boot;
