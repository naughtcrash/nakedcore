------------------------------------------------------------------------------
--  NakedCore Selectable Execution Models & Verified Task State Machine     --
--  Formally Proved Invariants (100% SPARK_Mode => On):                     --
--    1. Legal Lifecycle Transitions (Unused -> Ready -> Running -> ...)    --
--    2. Mutual Exclusion Per Core: At most one Task_Running per CPU core   --
--    3. CPU Affinity Bounds: Pinned_Core < Active_Cores                    --
--    4. Bounded Task Table (zero dynamic allocation)                       --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Scheduling
  with SPARK_Mode => On
is

   type Execution_Model is
     (Model_Direct_Dedicated,
      Model_Single_Core_Event_Loop,
      Model_Cooperative_Tasks,
      Model_Per_Core_Event_Loops,
      Model_Preemptive_Timer);

   Max_Tasks : constant := 16;
   subtype Task_Count is Natural range 0 .. Max_Tasks;
   subtype Task_ID    is Positive range 1 .. Max_Tasks;

   type Task_State is
     (Task_Unused,
      Task_Ready,
      Task_Running,
      Task_Blocked,
      Task_Completed);

   type Task_Descriptor is record
      State        : Task_State := Task_Unused;
      Pinned_Core  : Core_ID    := 0;
      Tenant_ID    : Natural    := 0;
      Work_Quantum : Positive   := 1;
      Steps_Run    : Word_64    := 0;
   end record;

   type Task_Table is array (Task_ID) of Task_Descriptor;

   subtype Optional_Task_ID is Natural range 0 .. Max_Tasks;
   No_Running_Task : constant Optional_Task_ID := 0;

   type Core_Running_Map is array (Core_ID) of Optional_Task_ID;

   type Scheduler_Context is record
      Model        : Execution_Model  := Model_Direct_Dedicated;
      Active_Cores : Positive         := 1;
      Registered   : Task_Count       := 0;
      Last_Picked  : Optional_Task_ID := 0;
      Running_On   : Core_Running_Map := (others => No_Running_Task);
      Tasks        : Task_Table       := (others => <>);
   end record;

   function Legal_Transition
     (From_S : Task_State;
      To_S   : Task_State) return Boolean
   is
     (case From_S is
         when Task_Unused    => To_S in Task_Unused | Task_Ready,
         when Task_Ready     => To_S in Task_Ready | Task_Running | Task_Completed,
         when Task_Running   => To_S in Task_Ready | Task_Blocked | Task_Completed,
         when Task_Blocked   => To_S in Task_Blocked | Task_Ready | Task_Completed,
         when Task_Completed => To_S in Task_Completed | Task_Unused);

   function Scheduler_Invariant (Ctx : Scheduler_Context) return Boolean is
     (Ctx.Active_Cores <= Max_Supported_Cores
      and then
        (for all T in Task_ID =>
           (if Ctx.Tasks (T).State /= Task_Unused then
               Ctx.Tasks (T).Pinned_Core < Ctx.Active_Cores))
      and then
        (for all C in Core_ID =>
           (if Ctx.Running_On (C) /= No_Running_Task then
               C < Ctx.Active_Cores
               and then Ctx.Tasks (Ctx.Running_On (C)).State = Task_Running
               and then Ctx.Tasks (Ctx.Running_On (C)).Pinned_Core = C))
      and then
        (for all T in Task_ID =>
           (if Ctx.Tasks (T).State = Task_Running then
               Ctx.Running_On (Ctx.Tasks (T).Pinned_Core) = T)));

   procedure Initialize
     (Ctx          : in out Scheduler_Context;
      Model        : Execution_Model;
      Active_Cores : Positive)
     with Pre  => Active_Cores <= Max_Supported_Cores,
          Post => Scheduler_Invariant (Ctx)
                  and then Ctx.Model = Model
                  and then Ctx.Active_Cores = Active_Cores
                  and then (for all C in Core_ID => Ctx.Running_On (C) = No_Running_Task)
                  and then (for all T in Task_ID => Ctx.Tasks (T).State = Task_Unused);

   procedure Spawn_Task
     (Ctx          : in out Scheduler_Context;
      Pinned_Core  : Core_ID;
      Tenant_ID    : Natural;
      Work_Quantum : Positive;
      New_ID       : out Task_ID;
      Status       : out Status_Code)
     with Pre  => Scheduler_Invariant (Ctx),
          Post => Scheduler_Invariant (Ctx)
                  and then Ctx.Active_Cores = Ctx'Old.Active_Cores
                  and then
                    (if Pinned_Core >= Ctx'Old.Active_Cores then
                        Status = Status_Invalid_Argument and then Ctx = Ctx'Old
                     elsif Status = Status_OK then
                        Ctx'Old.Tasks (New_ID).State = Task_Unused
                        and then Ctx.Tasks (New_ID).State = Task_Ready
                        and then Ctx.Tasks (New_ID).Pinned_Core = Pinned_Core
                        and then Legal_Transition (Ctx'Old.Tasks (New_ID).State,
                                                   Ctx.Tasks (New_ID).State)
                     else
                        Status = Status_Capacity_Reached and then Ctx = Ctx'Old);

   procedure Schedule_Next_On_Core
     (Ctx         : in out Scheduler_Context;
      Core        : Core_ID;
      Selected_ID : out Optional_Task_ID;
      Status      : out Status_Code)
     with Pre  => Scheduler_Invariant (Ctx),
          Post => Scheduler_Invariant (Ctx)
                  and then Ctx.Active_Cores = Ctx'Old.Active_Cores
                  and then
                    (if Core >= Ctx'Old.Active_Cores then
                        Status = Status_Invalid_Argument
                        and then Selected_ID = No_Running_Task
                        and then Ctx = Ctx'Old
                     elsif Ctx'Old.Running_On (Core) /= No_Running_Task then
                        Status = Status_Invalid_State
                        and then Selected_ID = Ctx'Old.Running_On (Core)
                        and then Ctx = Ctx'Old
                     elsif Status = Status_OK then
                        Selected_ID in Task_ID
                        and then Ctx'Old.Tasks (Selected_ID).State = Task_Ready
                        and then Ctx.Tasks (Selected_ID).State = Task_Running
                        and then Ctx.Tasks (Selected_ID).Pinned_Core = Core
                        and then Ctx.Running_On (Core) = Selected_ID
                        and then Legal_Transition (Ctx'Old.Tasks (Selected_ID).State,
                                                   Ctx.Tasks (Selected_ID).State)
                     else
                        Status = Status_Would_Block
                        and then Selected_ID = No_Running_Task
                        and then Ctx = Ctx'Old);

   procedure Yield_Current_On_Core
     (Ctx    : in out Scheduler_Context;
      Core   : Core_ID;
      Status : out Status_Code)
     with Pre  => Scheduler_Invariant (Ctx),
          Post => Scheduler_Invariant (Ctx)
                  and then
                    (if Core >= Ctx'Old.Active_Cores
                       or else Ctx'Old.Running_On (Core) = No_Running_Task
                     then
                        Status = Status_Invalid_State and then Ctx = Ctx'Old
                     else
                        Status = Status_OK
                        and then Ctx.Running_On (Core) = No_Running_Task
                        and then Ctx.Tasks (Ctx'Old.Running_On (Core)).State = Task_Ready
                        and then Legal_Transition
                                   (Ctx'Old.Tasks (Ctx'Old.Running_On (Core)).State,
                                    Ctx.Tasks (Ctx'Old.Running_On (Core)).State));

   procedure Block_Current_On_Core
     (Ctx    : in out Scheduler_Context;
      Core   : Core_ID;
      Status : out Status_Code)
     with Pre  => Scheduler_Invariant (Ctx),
          Post => Scheduler_Invariant (Ctx)
                  and then
                    (if Core >= Ctx'Old.Active_Cores
                       or else Ctx'Old.Running_On (Core) = No_Running_Task
                     then
                        Status = Status_Invalid_State and then Ctx = Ctx'Old
                     else
                        Status = Status_OK
                        and then Ctx.Running_On (Core) = No_Running_Task
                        and then Ctx.Tasks (Ctx'Old.Running_On (Core)).State = Task_Blocked);

   procedure Wake_Blocked_Task
     (Ctx    : in out Scheduler_Context;
      ID     : Task_ID;
      Status : out Status_Code)
     with Pre  => Scheduler_Invariant (Ctx),
          Post => Scheduler_Invariant (Ctx)
                  and then
                    (if Ctx'Old.Tasks (ID).State /= Task_Blocked then
                        Status = Status_Invalid_State and then Ctx = Ctx'Old
                     else
                        Status = Status_OK
                        and then Ctx.Tasks (ID).State = Task_Ready);

   procedure Complete_Current_On_Core
     (Ctx    : in out Scheduler_Context;
      Core   : Core_ID;
      Status : out Status_Code)
     with Pre  => Scheduler_Invariant (Ctx),
          Post => Scheduler_Invariant (Ctx)
                  and then
                    (if Core >= Ctx'Old.Active_Cores
                       or else Ctx'Old.Running_On (Core) = No_Running_Task
                     then
                        Status = Status_Invalid_State and then Ctx = Ctx'Old
                     else
                        Status = Status_OK
                        and then Ctx.Running_On (Core) = No_Running_Task
                        and then Ctx.Tasks (Ctx'Old.Running_On (Core)).State = Task_Completed);

end NakedCore.Scheduling;
