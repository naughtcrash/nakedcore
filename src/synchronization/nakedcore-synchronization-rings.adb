pragma SPARK_Mode (On);

package body NakedCore.Synchronization.Rings
  with SPARK_Mode => On
is

   procedure Initialize (R : in out Bounded_Ring) is
   begin
      R.Head         := 0;
      R.Tail         := 0;
      R.Count        := 0;
      R.Total_Pushed := 0;
      R.Total_Popped := 0;
      for I in Ring_Index loop
         pragma Loop_Invariant
           (for all K in 0 .. I - 1 => not R.Slots (K).Valid);
         R.Slots (I) := Empty_Work_Item;
      end loop;
   end Initialize;

   procedure Enqueue
     (R      : in out Bounded_Ring;
      Item   : Work_Item;
      Status : out Status_Code)
   is
      Insert_Idx : constant Ring_Index := R.Tail;
      Stored     : Work_Item := Item;
   begin
      if R.Count = Ring_Capacity then
         Status := Status_Capacity_Reached;
         return;
      end if;

      Stored.Valid         := True;
      R.Slots (Insert_Idx) := Stored;
      R.Count              := R.Count + 1;
      R.Tail               := (R.Head + R.Count) mod Ring_Capacity;
      if R.Total_Pushed < Word_64'Last then
         R.Total_Pushed := R.Total_Pushed + 1;
      end if;
      Status := Status_OK;
   end Enqueue;

   procedure Dequeue
     (R      : in out Bounded_Ring;
      Item   : out Work_Item;
      Status : out Status_Code)
   is
      Pop_Idx : constant Ring_Index := R.Head;
   begin
      Item := Empty_Work_Item;
      if R.Count = 0 then
         Status := Status_Would_Block;
         return;
      end if;

      Item              := R.Slots (Pop_Idx);
      R.Slots (Pop_Idx) := Empty_Work_Item;
      R.Head            := (R.Head + 1) mod Ring_Capacity;
      R.Count           := R.Count - 1;
      if R.Total_Popped < Word_64'Last then
         R.Total_Popped := R.Total_Popped + 1;
      end if;
      Status := Status_OK;
   end Dequeue;

   procedure Initialize_Ring_Set (S : in out Core_Ring_Set) is
   begin
      for C in Core_ID loop
         pragma Loop_Invariant
           (for all K in 0 .. C - 1 =>
              Ring_Invariant (S (K)) and then S (K).Count = 0);
         Initialize (S (C));
      end loop;
   end Initialize_Ring_Set;

   procedure Try_Steal_Work
     (S           : in out Core_Ring_Set;
      Thief_Core  : Core_ID;
      Victim_Core : Core_ID;
      Item        : out Work_Item;
      Status      : out Status_Code)
   is
   begin
      Item := Empty_Work_Item;
      if Thief_Core = Victim_Core then
         Status := Status_Invalid_Argument;
         return;
      end if;

      Dequeue (S (Victim_Core), Item, Status);
   end Try_Steal_Work;

end NakedCore.Synchronization.Rings;
