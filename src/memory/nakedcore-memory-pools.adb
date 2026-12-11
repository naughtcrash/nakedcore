pragma SPARK_Mode (On);

package body NakedCore.Memory.Pools
  with SPARK_Mode => On
is

   procedure Lemma_Slot_Update
     (S_Old : Slot_Array;
      S_New : Slot_Array;
      Idx   : Slot_Index;
      Upto  : Slot_Index)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all I in Slot_Index =>
                     (if I /= Idx then S_New (I) = S_Old (I))),
          Post =>
            (if Upto < Idx then
                Count_Owned_Up_To (S_New, Upto) = Count_Owned_Up_To (S_Old, Upto)
             else
                Integer (Count_Owned_Up_To (S_New, Upto)) -
                Integer (Count_Owned_Up_To (S_Old, Upto)) =
                  (if S_New (Idx).State = Slot_Owned then 1 else 0) -
                  (if S_Old (Idx).State = Slot_Owned then 1 else 0))
   is
   begin
      if Upto > 1 then
         Lemma_Slot_Update (S_Old, S_New, Idx, Upto - 1);
      end if;
   end Lemma_Slot_Update;

   procedure Lemma_All_Free
     (S    : Slot_Array;
      Upto : Slot_Index)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all I in 1 .. Upto => S (I).State = Slot_Free),
          Post => Count_Owned_Up_To (S, Upto) = 0
   is
   begin
      if Upto > 1 then
         Lemma_All_Free (S, Upto - 1);
      end if;
   end Lemma_All_Free;

   procedure Initialize (P : in out Buffer_Pool) is
   begin
      P.Free_Slots := Pool_Capacity;
      P.Used_Slots := 0;
      for I in Slot_Index loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              P.Slots (K).State = Slot_Free
              and then P.Slots (K).Data_Len = 0
              and then P.Slots (K).Owner_Tenant = 0);
         P.Slots (I).State        := Slot_Free;
         P.Slots (I).Epoch        := 1;
         P.Slots (I).Owner_Core   := 0;
         P.Slots (I).Owner_Tenant := 0;
         P.Slots (I).Data_Len     := 0;
         P.Slots (I).Data         := (others => 0);
      end loop;
      Lemma_All_Free (P.Slots, Slot_Index'Last);
   end Initialize;

   procedure Acquire
     (P            : in out Buffer_Pool;
      Owner_Core   : Core_ID;
      Owner_Tenant : Natural;
      Handle       : out Buffer_Handle;
      Status       : out Status_Code)
   is
   begin
      Handle := Null_Handle;
      if P.Free_Slots = 0 then
         Status := Status_Out_Of_Memory;
         return;
      end if;

      for I in Slot_Index loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 => P.Slots (K).State = Slot_Owned);
         pragma Loop_Invariant
           (if I > 1 then Count_Owned_Up_To (P.Slots, I - 1) = I - 1);

         if P.Slots (I).State = Slot_Free then
            declare
               Old_Slots : constant Slot_Array := P.Slots with Ghost;
               Cur_Epoch : constant Word_32    := P.Slots (I).Epoch;
            begin
               P.Slots (I).State        := Slot_Owned;
               P.Slots (I).Owner_Core   := Owner_Core;
               P.Slots (I).Owner_Tenant := Owner_Tenant;
               P.Slots (I).Data_Len     := 0;
               Lemma_Slot_Update (Old_Slots, P.Slots, I, Slot_Index'Last);

               P.Free_Slots := P.Free_Slots - 1;
               P.Used_Slots := P.Used_Slots + 1;
               Handle       := (Valid => True, Index => I, Epoch => Cur_Epoch);
               Status       := Status_OK;
               return;
            end;
         end if;
         pragma Assert (Count_Owned_Up_To (P.Slots, I) = I);
      end loop;

      pragma Assert (Count_Owned_Up_To (P.Slots, Slot_Index'Last) = Pool_Capacity);
      Status := Status_Out_Of_Memory;
   end Acquire;

   procedure Write_Payload
     (P      : in out Buffer_Pool;
      Handle : Buffer_Handle;
      Src    : Byte_Array;
      Status : out Status_Code)
   is
   begin
      if not Handle_Matches_Owner (P, Handle) then
         Status := Status_Invalid_State;
         return;
      end if;

      if Src'Length > Buffer_Byte_Size then
         Status := Status_Invalid_Argument;
         return;
      end if;

      declare
         Old_Slots : constant Slot_Array := P.Slots with Ghost;
         Idx       : constant Slot_Index := Handle.Index;
         Len       : constant Natural    := Src'Length;
      begin
         if Len > 0 then
            for Off in 0 .. Len - 1 loop
               pragma Loop_Invariant (P.Slots (Idx).State = Slot_Owned);
               pragma Loop_Invariant (P.Slots (Idx).Epoch = Handle.Epoch);
               pragma Loop_Invariant
                 (for all K in Slot_Index =>
                    (if K /= Idx then P.Slots (K) = Old_Slots (K)));
               P.Slots (Idx).Data (1 + Off) := Src (Src'First + Off);
            end loop;
         end if;
         P.Slots (Idx).Data_Len := Len;
         Lemma_Slot_Update (Old_Slots, P.Slots, Idx, Slot_Index'Last);
         Status := Status_OK;
      end;
   end Write_Payload;

   procedure Transfer_Ownership
     (P         : in out Buffer_Pool;
      Handle    : Buffer_Handle;
      From_Core : Core_ID;
      To_Core   : Core_ID;
      Status    : out Status_Code)
   is
   begin
      if not Handle_Matches_Owner (P, Handle) then
         Status := Status_Invalid_State;
         return;
      end if;

      if P.Slots (Handle.Index).Owner_Core /= From_Core then
         Status := Status_Unauthorized;
         return;
      end if;

      declare
         Old_Slots : constant Slot_Array := P.Slots with Ghost;
         Idx       : constant Slot_Index := Handle.Index;
      begin
         P.Slots (Idx).Owner_Core := To_Core;
         Lemma_Slot_Update (Old_Slots, P.Slots, Idx, Slot_Index'Last);
         Status := Status_OK;
      end;
   end Transfer_Ownership;

   procedure Release
     (P      : in out Buffer_Pool;
      Handle : in out Buffer_Handle;
      Status : out Status_Code)
   is
   begin
      if not Handle_Matches_Owner (P, Handle) then
         Status := Status_Invalid_State;
         return;
      end if;

      declare
         Old_Slots : constant Slot_Array := P.Slots with Ghost;
         Idx       : constant Slot_Index := Handle.Index;
         Next_Ep   : constant Word_32    := P.Slots (Idx).Epoch + 1;
      begin
         P.Slots (Idx).State        := Slot_Free;
         P.Slots (Idx).Epoch        := Next_Ep;
         P.Slots (Idx).Owner_Core   := 0;
         P.Slots (Idx).Owner_Tenant := 0;
         P.Slots (Idx).Data_Len     := 0;
         P.Slots (Idx).Data         := (others => 0);
         Lemma_Slot_Update (Old_Slots, P.Slots, Idx, Slot_Index'Last);

         P.Free_Slots := P.Free_Slots + 1;
         P.Used_Slots := P.Used_Slots - 1;
         Handle       := Null_Handle;
         Status       := Status_OK;
      end;
   end Release;

end NakedCore.Memory.Pools;
