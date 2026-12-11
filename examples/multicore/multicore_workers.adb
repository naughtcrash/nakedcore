pragma SPARK_Mode (Off);

with Interfaces;                      use Interfaces;
with NakedCore.CPU;                   use NakedCore.CPU;
with NakedCore.Synchronization.Rings; use NakedCore.Synchronization.Rings;

package body Multicore_Workers is

   type Core_Stats_Slot is record
      Lock      : aliased Unsigned_8  := 0;
      Completed : aliased Unsigned_64 := 0;
      Sum_Acc   : aliased Unsigned_64 := 0;
      Pad       : Byte_Array (1 .. 47) := (others => 0);
   end record with Alignment => 64;

   Queues : Core_Ring_Set;
   Stats  : array (Core_ID) of Core_Stats_Slot;

   procedure Initialize_Queues is
   begin
      Initialize_Ring_Set (Queues);
      for C in Core_ID loop
         Stats (C).Lock      := 0;
         Stats (C).Completed := 0;
         Stats (C).Sum_Acc   := 0;
      end loop;
      Full_Memory_Barrier;
   end Initialize_Queues;

   procedure Submit_Job_To_Core
     (Target : Core_ID;
      Val    : Word_64;
      Status : out Status_Code)
   is
      Item : constant Work_Item :=
        (Valid       => True,
         Op_Code     => 1,
         Payload_Arg => Val,
         Buffer_Slot => 0,
         Tenant_ID   => 1,
         Source_Core => 0);
   begin
      Spin_Lock (Stats (Target).Lock'Address);
      Enqueue (Queues (Target), Item, Status);
      Spin_Unlock (Stats (Target).Lock'Address);
   end Submit_Job_To_Core;

   procedure AP_Worker_Step (Core : Core_ID) is
      Item : Work_Item;
      St   : Status_Code := Status_Would_Block;
   begin
      if Spin_Try_Lock (Stats (Core).Lock'Address) then
         Dequeue (Queues (Core), Item, St);
         Spin_Unlock (Stats (Core).Lock'Address);
      end if;

      if St = Status_OK and then Item.Valid then
         declare
            Computed : constant Unsigned_64 := Item.Payload_Arg * 3 + 7;
            Prev_Sum : constant Unsigned_64 :=
              Atomic_Fetch_Add_64 (Stats (Core).Sum_Acc'Address, Computed);
            Prev_Cnt : constant Unsigned_64 :=
              Atomic_Fetch_Add_64 (Stats (Core).Completed'Address, 1);
            pragma Unreferenced (Prev_Sum, Prev_Cnt);
         begin
            null;
         end;
      end if;
   end AP_Worker_Step;

   function Completed_On_Core (Core : Core_ID) return Word_64 is
   begin
      return Atomic_Load_64 (Stats (Core).Completed'Address);
   end Completed_On_Core;

   function Accumulator_On_Core (Core : Core_ID) return Word_64 is
   begin
      return Atomic_Load_64 (Stats (Core).Sum_Acc'Address);
   end Accumulator_On_Core;

end Multicore_Workers;
