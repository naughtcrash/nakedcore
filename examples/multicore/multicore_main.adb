------------------------------------------------------------------------------
--  Milestone 3 Bare-Metal Multicore Demonstrator                           --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with Interfaces; use Interfaces;
with NakedCore;  use NakedCore;
with NakedCore.Boot;
with NakedCore.CPU;
with NakedCore.Drivers.Serial;
with NakedCore.Scheduling;
with Multicore_Workers;

procedure Multicore_Main is
   package Ser   renames NakedCore.Drivers.Serial;
   package Sched renames NakedCore.Scheduling;

   Online       : Core_Count := 1;
   Jobs_Per_CPU : constant := 16;
   Expected_Sum : Word_64 := 0;
   Actual_Sum   : Word_64 := 0;
   Total_Done   : Word_64 := 0;
   St           : Status_Code;
   Sched_Ctx    : Sched.Scheduler_Context;
   TID          : Sched.Task_ID;
   Picked       : Sched.Optional_Task_ID;
begin
   NakedCore.Boot.Initialize (Emit_Banner => True);
   Multicore_Workers.Initialize_Queues;
   NakedCore.CPU.Register_Worker (Multicore_Workers.AP_Worker_Step'Access);

   NakedCore.CPU.Initialize_Multicore
     (Max_Cores    => Max_Supported_Cores,
      Online_Cores => Online);

   Ser.Put_String ("Detected CPUs: ");
   Ser.Put_U64 (Word_64 (NakedCore.CPU.Detected_Cores));
   Ser.Put_String (" | Online CPUs: ");
   Ser.Put_U64 (Word_64 (Online));
   Ser.New_Line;

   --  Exercise verified cooperative scheduler state machine on active topology
   Sched.Initialize
     (Ctx          => Sched_Ctx,
      Model        => Sched.Model_Per_Core_Event_Loops,
      Active_Cores => Positive (Online));
   Sched.Spawn_Task (Sched_Ctx, Pinned_Core => 0, Tenant_ID => 1,
                     Work_Quantum => 1, New_ID => TID, Status => St);
   Sched.Schedule_Next_On_Core (Sched_Ctx, Core => 0,
                                Selected_ID => Picked, Status => St);
   Sched.Complete_Current_On_Core (Sched_Ctx, Core => 0, Status => St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("Scheduler state transition failed");
   end if;

   --  Fan out parallel jobs across every online core (0 .. Online - 1)
   for C in 0 .. Online - 1 loop
      for J in 1 .. Jobs_Per_CPU loop
         declare
            Val : constant Word_64 := Word_64 (C * 100 + J);
         begin
            Expected_Sum := Expected_Sum + (Val * 3 + 7);
            Multicore_Workers.Submit_Job_To_Core (Core_ID (C), Val, St);
            if St /= Status_OK then
               NakedCore.Boot.Panic ("Ring enqueue failed");
            end if;
         end;
      end loop;

      if C > 0 then
         NakedCore.CPU.Send_IPI (Core_ID (C));
      end if;
   end loop;

   --  Core 0 drains its own local ring concurrently with APs 1 .. Online - 1
   for J in 1 .. Jobs_Per_CPU loop
      pragma Unreferenced (J);
      Multicore_Workers.AP_Worker_Step (0);
   end loop;

   --  Await bounded completion of all parallel AP workers
   declare
      Target_Total : constant Word_64 := Word_64 (Online * Jobs_Per_CPU);
   begin
      for Spin in 1 .. 2_000 loop
         pragma Unreferenced (Spin);
         Total_Done := 0;
         for C in 0 .. Online - 1 loop
            Total_Done := Total_Done + Multicore_Workers.Completed_On_Core (Core_ID (C));
         end loop;
         exit when Total_Done = Target_Total;
         NakedCore.Boot.Delay_Microseconds (500);
      end loop;

      if Total_Done /= Target_Total then
         NakedCore.Boot.Panic ("Timed out waiting for AP workers");
      end if;
   end;

   for C in 0 .. Online - 1 loop
      Actual_Sum := Actual_Sum + Multicore_Workers.Accumulator_On_Core (Core_ID (C));
   end loop;

   if Actual_Sum /= Expected_Sum then
      NakedCore.Boot.Panic ("Parallel accumulator checksum mismatch");
   end if;

   if Online > 1 and then NakedCore.CPU.IPIs_Received < Word_64 (Online - 1) then
      NakedCore.Boot.Panic ("AP wakeup IPIs were not delivered");
   end if;

   Ser.Put_String ("Parallel jobs completed: ");
   Ser.Put_U64 (Total_Done);
   Ser.Put_String (" | IPIs delivered: ");
   Ser.Put_U64 (NakedCore.CPU.IPIs_Received);
   Ser.New_Line;
   Ser.Put_Line ("NAKEDCORE_MULTICORE_OK");
   Ser.Put_Line ("NAKEDCORE_BOOT_OK");
   NakedCore.Boot.Shutdown (Success => True);
end Multicore_Main;
