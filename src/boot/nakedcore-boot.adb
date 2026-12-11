pragma SPARK_Mode (Off);

with NakedCore.Arch.Active_Platform;
with NakedCore.Config;

package body NakedCore.Boot
  with SPARK_Mode => Off
is
   package Plat renames NakedCore.Arch.Active_Platform;
   package Ser  renames NakedCore.Drivers.Serial;

   Boot_Done : Boolean := False;

   procedure Initialize (Emit_Banner : Boolean := True) is
   begin
      if not Boot_Done then
         Plat.Initialize_Platform;
         if not NakedCore.Config.Enable_Multicore then
            Plat.Finalize_Single_Core_WX;
         end if;
         Boot_Done := True;
      end if;

      if Emit_Banner then
         Ser.Put_Line ("NakedCore booting");
         Ser.Put_String ("Architecture: ");
         Ser.Put_Line (Plat.Target_Arch_Name);
         Ser.Put_Line ("Runtime initialized");
      end if;
   end Initialize;

   function Is_Initialized return Boolean is
   begin
      return Boot_Done;
   end Is_Initialized;

   function Active_Architecture return Architecture_Kind is
   begin
      return Plat.Target_Arch;
   end Active_Architecture;

   function Get_Hardware_Summary return Hardware_Summary is
      C : constant Plat.Platform_Info := Plat.Get_Platform_Info;
   begin
      return
        (Arch             => C.Arch,
         Has_NX           => C.Has_NX,
         Has_SSE2         => C.Has_SIMD,
         Has_APIC         => C.Has_IRQ_Ctrl,
         Has_RdRand       => C.Has_HW_RNG,
         Has_IOMMU        => C.Has_IOMMU,
         Detected_Cores   => C.Detected_Cores,
         NUMA_Nodes       => C.NUMA_Nodes,
         TSC_Hz           => C.Timer_Hz,
         Usable_RAM_Bytes => C.Usable_RAM_Bytes);
   end Get_Hardware_Summary;

   function Clock_Nanoseconds return Word_64 is
   begin
      return Plat.Clock_Nanoseconds;
   end Clock_Nanoseconds;

   function Clock_Microseconds return Word_64 is
   begin
      return Plat.Clock_Microseconds;
   end Clock_Microseconds;

   procedure Delay_Microseconds (Micros : Word_64) is
   begin
      Plat.Delay_Microseconds (Micros);
   end Delay_Microseconds;

   procedure Panic (Reason : String) is
   begin
      Plat.Panic_And_Halt (Reason);
   end Panic;

   procedure Shutdown (Success : Boolean := True) is
   begin
      Plat.Clean_Shutdown (Exit_Success => Success);
   end Shutdown;

end NakedCore.Boot;
