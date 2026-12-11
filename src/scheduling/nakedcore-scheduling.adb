pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package body NakedCore.Scheduling
  with SPARK_Mode => On
is

   procedure Initialize
     (Ctx          : in out Scheduler_Context;
      Model        : Execution_Model;
      Active_Cores : Positive)
   is
   begin
      Ctx.Model        := Model;
      Ctx.Active_Cores := Active_Cores;
      Ctx.Registered   := 0;
      Ctx.Last_Picked  := 0;
      Ctx.Running_On   := (others => No_Running_Task);
      for T in Task_ID loop
         pragma Loop_Invariant
           (for all K in 1 .. T - 1 => Ctx.Tasks (K).State = Task_Unused);
         Ctx.Tasks (T) := (others => <>);
      end loop;
   end Initialize;

   procedure Spawn_Task
     (Ctx          : in out Scheduler_Context;
      Pinned_Core  : Core_ID;
      Tenant_ID    : Natural;
      Work_Quantum : Positive;
      New_ID       : out Task_ID;
      Status       : out Status_Code)
   is
   begin
      New_ID := 1;
      if Pinned_Core >= Ctx.Active_Cores then
         Status := Status_Invalid_Argument;
         return;
      end if;

      for T in Task_ID loop
         if Ctx.Tasks (T).State = Task_Unused then
            Ctx.Tasks (T) :=
              (State        => Task_Ready,
               Pinned_Core  => Pinned_Core,
               Tenant_ID    => Tenant_ID,
               Work_Quantum => Work_Quantum,
               Steps_Run    => 0);
            if Ctx.Registered < Max_Tasks then
               Ctx.Registered := Ctx.Registered + 1;
            end if;
            New_ID := T;
            Status := Status_OK;
            return;
         end if;
      end loop;

      Status := Status_Capacity_Reached;
   end Spawn_Task;

   procedure Schedule_Next_On_Core
     (Ctx         : in out Scheduler_Context;
      Core        : Core_ID;
      Selected_ID : out Optional_Task_ID;
      Status      : out Status_Code)
   is
      Start_Off : constant Natural := Ctx.Last_Picked;
   begin
      Selected_ID := No_Running_Task;

      if Core >= Ctx.Active_Cores then
         Status := Status_Invalid_Argument;
         return;
      end if;

      if Ctx.Running_On (Core) /= No_Running_Task then
         Selected_ID := Ctx.Running_On (Core);
         Status      := Status_Invalid_State;
         return;
      end if;

      for Step in 0 .. Max_Tasks - 1 loop
         declare
            Candidate : constant Task_ID :=
              1 + ((Start_Off + Step) mod Max_Tasks);
         begin
            if Ctx.Tasks (Candidate).State = Task_Ready
              and then Ctx.Tasks (Candidate).Pinned_Core = Core
            then
               Ctx.Tasks (Candidate).State := Task_Running;
               if Ctx.Tasks (Candidate).Steps_Run < Word_64'Last then
                  Ctx.Tasks (Candidate).Steps_Run :=
                    Ctx.Tasks (Candidate).Steps_Run + 1;
               end if;
               Ctx.Running_On (Core) := Candidate;
               Ctx.Last_Picked       := Candidate;
               Selected_ID           := Candidate;
               Status                := Status_OK;
               return;
            end if;
         end;
      end loop;

      Status := Status_Would_Block;
   end Schedule_Next_On_Core;

   procedure Yield_Current_On_Core
     (Ctx    : in out Scheduler_Context;
      Core   : Core_ID;
      Status : out Status_Code)
   is
      Running_ID : Optional_Task_ID;
   begin
      if Core >= Ctx.Active_Cores then
         Status := Status_Invalid_State;
         return;
      end if;

      Running_ID := Ctx.Running_On (Core);
      if Running_ID = No_Running_Task then
         Status := Status_Invalid_State;
         return;
      end if;

      Ctx.Tasks (Running_ID).State := Task_Ready;
      Ctx.Running_On (Core)        := No_Running_Task;
      Status                       := Status_OK;
   end Yield_Current_On_Core;

   procedure Block_Current_On_Core
     (Ctx    : in out Scheduler_Context;
      Core   : Core_ID;
      Status : out Status_Code)
   is
      Running_ID : Optional_Task_ID;
   begin
      if Core >= Ctx.Active_Cores then
         Status := Status_Invalid_State;
         return;
      end if;

      Running_ID := Ctx.Running_On (Core);
      if Running_ID = No_Running_Task then
         Status := Status_Invalid_State;
         return;
      end if;

      Ctx.Tasks (Running_ID).State := Task_Blocked;
      Ctx.Running_On (Core)        := No_Running_Task;
      Status                       := Status_OK;
   end Block_Current_On_Core;

   procedure Wake_Blocked_Task
     (Ctx    : in out Scheduler_Context;
      ID     : Task_ID;
      Status : out Status_Code)
   is
   begin
      if Ctx.Tasks (ID).State /= Task_Blocked then
         Status := Status_Invalid_State;
         return;
      end if;

      Ctx.Tasks (ID).State := Task_Ready;
      Status               := Status_OK;
   end Wake_Blocked_Task;

   procedure Complete_Current_On_Core
     (Ctx    : in out Scheduler_Context;
      Core   : Core_ID;
      Status : out Status_Code)
   is
      Running_ID : Optional_Task_ID;
   begin
      if Core >= Ctx.Active_Cores then
         Status := Status_Invalid_State;
         return;
      end if;

      Running_ID := Ctx.Running_On (Core);
      if Running_ID = No_Running_Task then
         Status := Status_Invalid_State;
         return;
      end if;

      Ctx.Tasks (Running_ID).State := Task_Completed;
      Ctx.Running_On (Core)        := No_Running_Task;
      Status                       := Status_OK;
   end Complete_Current_On_Core;

end NakedCore.Scheduling;
