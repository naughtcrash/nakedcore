------------------------------------------------------------------------------
--  NakedCore Cache-Line-Aware Bounded Ring Queues & Work-Stealing Primitives
--  Formally Proved Invariants (100% SPARK_Mode => On):                     --
--    1. Bounded Capacity & Backpressure (0 <= Count <= Ring_Capacity)      --
--    2. Circular Modular Pointer Consistency:                              --
--       Tail = (Head + Count) mod Ring_Capacity                            --
--    3. Unique Slot Validity: Exactly slots in active FIFO window are      --
--       marked Valid; dequeued slots are immediately zeroized.             --
--    4. Work-Stealing Conservation across Per-Core Rings.                  --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package NakedCore.Synchronization.Rings
  with SPARK_Mode => On
is

   Ring_Capacity : constant := 32;
   subtype Ring_Count is Natural range 0 .. Ring_Capacity;
   subtype Ring_Index is Natural range 0 .. Ring_Capacity - 1;

   type Work_Item is record
      Valid       : Boolean := False;
      Op_Code     : Word_32 := 0;
      Payload_Arg : Word_64 := 0;
      Buffer_Slot : Natural := 0;
      Tenant_ID   : Natural := 0;
      Source_Core : Core_ID := 0;
   end record;

   Empty_Work_Item : constant Work_Item := (others => <>);

   type Work_Slot_Array is array (Ring_Index) of Work_Item;

   type Bounded_Ring is record
      Head         : Ring_Index      := 0;
      Tail         : Ring_Index      := 0;
      Count        : Ring_Count      := 0;
      Total_Pushed : Word_64         := 0;
      Total_Popped : Word_64         := 0;
      Slots        : Work_Slot_Array := (others => <>);
   end record with Alignment => 64;

   function In_Active_Window
     (Head  : Ring_Index;
      Count : Ring_Count;
      Idx   : Ring_Index) return Boolean
   is
     (Count > 0
      and then ((Idx - Head) mod Ring_Capacity) < Count);

   function Ring_Invariant (R : Bounded_Ring) return Boolean is
     (R.Tail = (R.Head + R.Count) mod Ring_Capacity
      and then
        (for all I in Ring_Index =>
           R.Slots (I).Valid = In_Active_Window (R.Head, R.Count, I)));

   function Is_Empty (R : Bounded_Ring) return Boolean is
     (R.Count = 0)
     with Pre => Ring_Invariant (R);

   function Is_Full (R : Bounded_Ring) return Boolean is
     (R.Count = Ring_Capacity)
     with Pre => Ring_Invariant (R);

   procedure Initialize (R : in out Bounded_Ring)
     with Post => Ring_Invariant (R)
                  and then R.Count = 0
                  and then R.Head = 0
                  and then R.Tail = 0;

   procedure Enqueue
     (R      : in out Bounded_Ring;
      Item   : Work_Item;
      Status : out Status_Code)
     with Pre  => Ring_Invariant (R),
          Post => Ring_Invariant (R)
                  and then
                    (if R'Old.Count = Ring_Capacity then
                        Status = Status_Capacity_Reached
                        and then R = R'Old
                     else
                        Status = Status_OK
                        and then R.Count = R'Old.Count + 1
                        and then R.Head = R'Old.Head
                        and then R.Slots (R'Old.Tail).Valid
                        and then R.Slots (R'Old.Tail).Op_Code = Item.Op_Code
                        and then R.Slots (R'Old.Tail).Payload_Arg = Item.Payload_Arg
                        and then R.Slots (R'Old.Tail).Buffer_Slot = Item.Buffer_Slot);

   procedure Dequeue
     (R      : in out Bounded_Ring;
      Item   : out Work_Item;
      Status : out Status_Code)
     with Pre  => Ring_Invariant (R),
          Post => Ring_Invariant (R)
                  and then
                    (if R'Old.Count = 0 then
                        Status = Status_Would_Block
                        and then not Item.Valid
                        and then R = R'Old
                     else
                        Status = Status_OK
                        and then Item.Valid
                        and then Item = R'Old.Slots (R'Old.Head)
                        and then R.Count = R'Old.Count - 1
                        and then R.Tail = R'Old.Tail
                        and then not R.Slots (R'Old.Head).Valid);

   --  Per-Core Shared-Nothing Queue Set with Optional Work Stealing
   type Core_Ring_Set is array (Core_ID) of Bounded_Ring;

   function Ring_Set_Invariant (S : Core_Ring_Set) return Boolean is
     (for all C in Core_ID => Ring_Invariant (S (C)));

   procedure Initialize_Ring_Set (S : in out Core_Ring_Set)
     with Post => Ring_Set_Invariant (S)
                  and then (for all C in Core_ID => S (C).Count = 0);

   procedure Try_Steal_Work
     (S           : in out Core_Ring_Set;
      Thief_Core  : Core_ID;
      Victim_Core : Core_ID;
      Item        : out Work_Item;
      Status      : out Status_Code)
     with Pre  => Ring_Set_Invariant (S),
          Post => Ring_Set_Invariant (S)
                  and then
                    (if Thief_Core = Victim_Core then
                        Status = Status_Invalid_Argument and then S = S'Old
                     elsif S'Old (Victim_Core).Count = 0 then
                        Status = Status_Would_Block and then S = S'Old
                     else
                        Status = Status_OK
                        and then Item.Valid
                        and then S (Victim_Core).Count = S'Old (Victim_Core).Count - 1
                        and then
                          (for all C in Core_ID =>
                             (if C /= Victim_Core then S (C) = S'Old (C))));

end NakedCore.Synchronization.Rings;
