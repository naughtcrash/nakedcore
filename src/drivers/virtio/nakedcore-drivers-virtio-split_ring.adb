pragma SPARK_Mode (On);

package body NakedCore.Drivers.Virtio.Split_Ring
  with SPARK_Mode => On
is

   procedure Lemma_All_Free
     (S    : Ownership_Array;
      Upto : Desc_Index)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all D in 0 .. Upto => S (D) = Desc_Driver_Free),
          Post => Count_State_Up_To (S, Desc_Driver_Free, Upto) = Upto + 1
                  and then Count_State_Up_To (S, Desc_Driver_Prepared, Upto) = 0
                  and then Count_State_Up_To (S, Desc_Device_Owned, Upto) = 0
   is
   begin
      if Upto > 0 then
         Lemma_All_Free (S, Upto - 1);
      end if;
   end Lemma_All_Free;

   procedure Lemma_Point_Update
     (S_Old : Ownership_Array;
      S_New : Ownership_Array;
      Idx   : Desc_Index;
      Match : Descriptor_Ownership;
      Upto  : Desc_Index)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all D in Desc_Index =>
                     (if D /= Idx then S_New (D) = S_Old (D))),
          Post =>
            (if Upto < Idx then
                Count_State_Up_To (S_New, Match, Upto) =
                Count_State_Up_To (S_Old, Match, Upto)
             else
                Integer (Count_State_Up_To (S_New, Match, Upto)) -
                Integer (Count_State_Up_To (S_Old, Match, Upto)) =
                  (if S_New (Idx) = Match then 1 else 0) -
                  (if S_Old (Idx) = Match then 1 else 0))
   is
   begin
      if Upto > 0 then
         Lemma_Point_Update (S_Old, S_New, Idx, Match, Upto - 1);
      end if;
   end Lemma_Point_Update;

   procedure Initialize
     (T               : in out Split_Ring_Tracker;
      Active_Size     : Active_Queue_Size;
      Hardware_Q_Size : Positive)
   is
   begin
      T.Active_Size     := Active_Size;
      T.Hardware_Q_Size := Hardware_Q_Size;
      T.Free_Count      := Active_Size;
      T.Prepared_Count  := 0;
      T.Inflight_Count  := 0;
      T.Avail_Idx       := 0;
      T.Last_Used_Idx   := 0;
      T.Fault_Rejects   := 0;

      for D in Desc_Index loop
         pragma Loop_Invariant
           (for all K in 0 .. D - 1 =>
              T.States (K) =
                (if K < Active_Size then Desc_Driver_Free else Desc_Unconfigured));
         if D < Active_Size then
            T.States (D) := Desc_Driver_Free;
         else
            T.States (D) := Desc_Unconfigured;
         end if;
      end loop;

      Lemma_All_Free (T.States, Active_Size - 1);
   end Initialize;

   procedure Acquire_Free_Descriptor
     (T        : in out Split_Ring_Tracker;
      Desc_Out : out Desc_Index;
      Status   : out Status_Code)
   is
      Last_Active : constant Desc_Index := T.Active_Size - 1;
   begin
      Desc_Out := 0;
      if T.Free_Count = 0 then
         Status := Status_Capacity_Reached;
         return;
      end if;

      for D in 0 .. Last_Active loop
         pragma Loop_Invariant
           (for all K in 0 .. D - 1 => T.States (K) /= Desc_Driver_Free);
         pragma Loop_Invariant
           (if D > 0 then Count_State_Up_To (T.States, Desc_Driver_Free, D - 1) = 0);

         if T.States (D) = Desc_Driver_Free then
            declare
               Old_S : constant Ownership_Array := T.States with Ghost;
            begin
               T.States (D) := Desc_Driver_Prepared;
               Lemma_Point_Update (Old_S, T.States, D, Desc_Driver_Free, Last_Active);
               Lemma_Point_Update (Old_S, T.States, D, Desc_Driver_Prepared, Last_Active);
               Lemma_Point_Update (Old_S, T.States, D, Desc_Device_Owned, Last_Active);
               T.Free_Count     := T.Free_Count - 1;
               T.Prepared_Count := T.Prepared_Count + 1;
               Desc_Out         := D;
               Status           := Status_OK;
               return;
            end;
         end if;
         pragma Assert (Count_State_Up_To (T.States, Desc_Driver_Free, D) = 0);
      end loop;

      pragma Assert (Count_State_Up_To (T.States, Desc_Driver_Free, Last_Active) = 0);
      Status := Status_Capacity_Reached;
   end Acquire_Free_Descriptor;

   procedure Submit_To_Device
     (T          : in out Split_Ring_Tracker;
      Desc       : Desc_Index;
      Avail_Slot : out Natural;
      New_Avail  : out Word_16;
      Status     : out Status_Code)
   is
      Last_Active : constant Desc_Index := T.Active_Size - 1;
   begin
      Avail_Slot := 0;
      New_Avail  := T.Avail_Idx;

      if Desc >= T.Active_Size
        or else T.States (Desc) /= Desc_Driver_Prepared
      then
         Status := Status_Invalid_State;
         return;
      end if;

      declare
         Old_S : constant Ownership_Array := T.States with Ghost;
      begin
         T.States (Desc) := Desc_Device_Owned;
         Lemma_Point_Update (Old_S, T.States, Desc, Desc_Driver_Free, Last_Active);
         Lemma_Point_Update (Old_S, T.States, Desc, Desc_Driver_Prepared, Last_Active);
         Lemma_Point_Update (Old_S, T.States, Desc, Desc_Device_Owned, Last_Active);

         Avail_Slot       := Natural (T.Avail_Idx) mod T.Hardware_Q_Size;
         T.Avail_Idx      := T.Avail_Idx + 1;
         New_Avail        := T.Avail_Idx;
         T.Prepared_Count := T.Prepared_Count - 1;
         T.Inflight_Count := T.Inflight_Count + 1;
         Status           := Status_OK;
      end;
   end Submit_To_Device;

   procedure Complete_From_Device
     (T             : in out Split_Ring_Tracker;
      Raw_Used_Desc : Word_32;
      Valid_Desc    : out Desc_Index;
      Status        : out Status_Code)
   is
      Last_Active : constant Desc_Index := T.Active_Size - 1;
   begin
      Valid_Desc := 0;
      T.Last_Used_Idx := T.Last_Used_Idx + 1;

      if Raw_Used_Desc >= Word_32 (T.Active_Size)
        or else T.States (Desc_Index (Raw_Used_Desc)) /= Desc_Device_Owned
      then
         if T.Fault_Rejects < Word_64'Last then
            T.Fault_Rejects := T.Fault_Rejects + 1;
         end if;
         Status := Status_Device_Error;
         return;
      end if;

      declare
         D     : constant Desc_Index      := Desc_Index (Raw_Used_Desc);
         Old_S : constant Ownership_Array := T.States with Ghost;
      begin
         T.States (D) := Desc_Driver_Free;
         Lemma_Point_Update (Old_S, T.States, D, Desc_Driver_Free, Last_Active);
         Lemma_Point_Update (Old_S, T.States, D, Desc_Driver_Prepared, Last_Active);
         Lemma_Point_Update (Old_S, T.States, D, Desc_Device_Owned, Last_Active);

         T.Inflight_Count := T.Inflight_Count - 1;
         T.Free_Count     := T.Free_Count + 1;
         Valid_Desc       := D;
         Status           := Status_OK;
      end;
   end Complete_From_Device;

end NakedCore.Drivers.Virtio.Split_Ring;
