------------------------------------------------------------------------------
--  NakedCore Fixed-Size Packet & Object Buffer Pool                        --
--  Formally Proved Ownership & Capacity Invariants (SPARK_Mode => On):     --
--    1. Unique Ownership: Each acquired handle identifies a distinct slot; --
--       duplicate ownership is structurally impossible.                    --
--    2. Stale-Handle & Double-Free Protection: Monotonic per-slot epoch    --
--       rejects stale handles and double releases.                         --
--    3. Conservation: Free_Slots + Used_Slots = Pool_Capacity.             --
--    4. Per-Core Zero-Copy Transfer: Transfer_Ownership reassigns          --
--       Owner_Core without copying payload or violating conservation.      --
--    5. Mandatory Zeroization on Release.                                  --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Memory.Pools
  with SPARK_Mode => On
is

   Pool_Capacity    : constant := 64;
   Buffer_Byte_Size : constant := 2_048;

   subtype Slot_Count is Natural range 0 .. Pool_Capacity;
   subtype Slot_Index is Positive range 1 .. Pool_Capacity;
   subtype Payload_Length is Natural range 0 .. Buffer_Byte_Size;
   subtype Payload_Index  is Positive range 1 .. Buffer_Byte_Size;
   subtype Payload_Bytes  is Byte_Array (Payload_Index);

   type Slot_Lifecycle is (Slot_Free, Slot_Owned);

   type Buffer_Handle is record
      Valid : Boolean    := False;
      Index : Slot_Index := 1;
      Epoch : Word_32    := 0;
   end record;

   Null_Handle : constant Buffer_Handle :=
     (Valid => False, Index => 1, Epoch => 0);

   type Buffer_Slot is record
      State        : Slot_Lifecycle := Slot_Free;
      Epoch        : Word_32        := 1;
      Owner_Core   : Core_ID        := 0;
      Owner_Tenant : Natural        := 0;
      Data_Len     : Payload_Length := 0;
      Data         : Payload_Bytes  := (others => 0);
   end record with Alignment => 64;

   type Slot_Array is array (Slot_Index) of Buffer_Slot;

   type Buffer_Pool is record
      Free_Slots : Slot_Count := Pool_Capacity;
      Used_Slots : Slot_Count := 0;
      Slots      : Slot_Array := (others => <>);
   end record;

   function Count_Owned_Up_To
     (S : Slot_Array; Last : Slot_Index) return Slot_Count
   is
     ((if Last = 1 then 0 else Count_Owned_Up_To (S, Last - 1))
      + (if S (Last).State = Slot_Owned then 1 else 0))
     with Ghost,
          Subprogram_Variant => (Decreases => Last),
          Post => Count_Owned_Up_To'Result <= Last;

   function Pool_Invariant (P : Buffer_Pool) return Boolean is
     (P.Used_Slots = Count_Owned_Up_To (P.Slots, Slot_Index'Last)
      and then P.Free_Slots + P.Used_Slots = Pool_Capacity
      and then
        (for all I in Slot_Index =>
           (if P.Slots (I).State = Slot_Free then
               P.Slots (I).Data_Len = 0
               and then P.Slots (I).Owner_Tenant = 0)))
     with Ghost;

   function Handle_Matches_Owner
     (P      : Buffer_Pool;
      Handle : Buffer_Handle) return Boolean
   is
     (Handle.Valid
      and then P.Slots (Handle.Index).State = Slot_Owned
      and then P.Slots (Handle.Index).Epoch = Handle.Epoch);

   procedure Initialize (P : in out Buffer_Pool)
     with Post => Pool_Invariant (P)
                  and then P.Free_Slots = Pool_Capacity
                  and then P.Used_Slots = 0;

   procedure Acquire
     (P            : in out Buffer_Pool;
      Owner_Core   : Core_ID;
      Owner_Tenant : Natural;
      Handle       : out Buffer_Handle;
      Status       : out Status_Code)
     with Pre  => Pool_Invariant (P),
          Post => Pool_Invariant (P)
                  and then
                    (if P'Old.Free_Slots = 0 then
                        Status = Status_Out_Of_Memory
                        and then not Handle.Valid
                        and then P = P'Old
                     else
                        Status = Status_OK
                        and then Handle_Matches_Owner (P, Handle)
                        and then P'Old.Slots (Handle.Index).State = Slot_Free
                        and then P.Slots (Handle.Index).Owner_Core = Owner_Core
                        and then P.Slots (Handle.Index).Owner_Tenant = Owner_Tenant
                        and then P.Free_Slots = P'Old.Free_Slots - 1
                        and then P.Used_Slots = P'Old.Used_Slots + 1
                        and then
                          (for all I in Slot_Index =>
                             (if I /= Handle.Index then
                                 P.Slots (I) = P'Old.Slots (I))));

   procedure Write_Payload
     (P      : in out Buffer_Pool;
      Handle : Buffer_Handle;
      Src    : Byte_Array;
      Status : out Status_Code)
     with Pre  => Pool_Invariant (P),
          Post => Pool_Invariant (P)
                  and then P.Free_Slots = P'Old.Free_Slots
                  and then P.Used_Slots = P'Old.Used_Slots
                  and then
                    (if not Handle_Matches_Owner (P'Old, Handle) then
                        Status = Status_Invalid_State and then P = P'Old
                     elsif Src'Length > Buffer_Byte_Size then
                        Status = Status_Invalid_Argument and then P = P'Old
                     else
                        Status = Status_OK
                        and then Handle_Matches_Owner (P, Handle)
                        and then P.Slots (Handle.Index).Data_Len = Src'Length);

   procedure Transfer_Ownership
     (P         : in out Buffer_Pool;
      Handle    : Buffer_Handle;
      From_Core : Core_ID;
      To_Core   : Core_ID;
      Status    : out Status_Code)
     with Pre  => Pool_Invariant (P),
          Post => Pool_Invariant (P)
                  and then P.Free_Slots = P'Old.Free_Slots
                  and then P.Used_Slots = P'Old.Used_Slots
                  and then
                    (if not Handle_Matches_Owner (P'Old, Handle) then
                        Status = Status_Invalid_State and then P = P'Old
                     elsif P'Old.Slots (Handle.Index).Owner_Core /= From_Core then
                        Status = Status_Unauthorized and then P = P'Old
                     else
                        Status = Status_OK
                        and then Handle_Matches_Owner (P, Handle)
                        and then P.Slots (Handle.Index).Owner_Core = To_Core
                        and then
                          (for all I in Slot_Index =>
                             (if I /= Handle.Index then
                                 P.Slots (I) = P'Old.Slots (I))));

   procedure Release
     (P      : in out Buffer_Pool;
      Handle : in out Buffer_Handle;
      Status : out Status_Code)
     with Pre  => Pool_Invariant (P),
          Post => Pool_Invariant (P)
                  and then
                    (if not Handle_Matches_Owner (P'Old, Handle'Old) then
                        Status = Status_Invalid_State
                        and then P = P'Old
                     else
                        Status = Status_OK
                        and then not Handle.Valid
                        and then P.Slots (Handle'Old.Index).State = Slot_Free
                        and then not Handle_Matches_Owner (P, Handle'Old)
                        and then P.Free_Slots = P'Old.Free_Slots + 1
                        and then P.Used_Slots = P'Old.Used_Slots - 1
                        and then
                          (for all B in Payload_Index =>
                             P.Slots (Handle'Old.Index).Data (B) = 0)
                        and then
                          (for all I in Slot_Index =>
                             (if I /= Handle'Old.Index then
                                 P.Slots (I) = P'Old.Slots (I))));

end NakedCore.Memory.Pools;
