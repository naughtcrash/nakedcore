pragma SPARK_Mode (On);

package body NakedCore.Memory.Pages
  with SPARK_Mode => On
is

   --  Ghost lemma proving point-update preservation on recursive counters
   procedure Lemma_Single_Frame_Update
     (T_Old : Frame_Table;
      T_New : Frame_Table;
      Idx   : Frame_Index;
      Upto  : Frame_Index)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all F in Frame_Index =>
                     (if F /= Idx then T_New (F) = T_Old (F))),
          Post =>
            (if Upto < Idx then
                Count_Free_Up_To (T_New, Upto) = Count_Free_Up_To (T_Old, Upto)
                and then Count_Alloc_Up_To (T_New, Upto) = Count_Alloc_Up_To (T_Old, Upto)
                and then Count_Reserved_Up_To (T_New, Upto) = Count_Reserved_Up_To (T_Old, Upto)
             else
                Integer (Count_Free_Up_To (T_New, Upto)) - Integer (Count_Free_Up_To (T_Old, Upto)) =
                  (if T_New (Idx).State = Frame_Free then 1 else 0) -
                  (if T_Old (Idx).State = Frame_Free then 1 else 0)
                and then
                Integer (Count_Alloc_Up_To (T_New, Upto)) - Integer (Count_Alloc_Up_To (T_Old, Upto)) =
                  (if T_New (Idx).State in Frame_Allocated | Frame_DMA then 1 else 0) -
                  (if T_Old (Idx).State in Frame_Allocated | Frame_DMA then 1 else 0)
                and then
                Integer (Count_Reserved_Up_To (T_New, Upto)) - Integer (Count_Reserved_Up_To (T_Old, Upto)) =
                  (if T_New (Idx).State = Frame_Reserved then 1 else 0) -
                  (if T_Old (Idx).State = Frame_Reserved then 1 else 0))
   is
   begin
      if Upto > 0 then
         Lemma_Single_Frame_Update (T_Old, T_New, Idx, Upto - 1);
      end if;
   end Lemma_Single_Frame_Update;

   procedure Lemma_Zero_Counts
     (T    : Frame_Table;
      Upto : Frame_Index)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all F in 0 .. Upto => T (F).State = Frame_Unmapped),
          Post => Count_Free_Up_To (T, Upto) = 0
                  and then Count_Alloc_Up_To (T, Upto) = 0
                  and then Count_Reserved_Up_To (T, Upto) = 0
   is
   begin
      if Upto > 0 then
         Lemma_Zero_Counts (T, Upto - 1);
      end if;
   end Lemma_Zero_Counts;

   procedure Lemma_Disjoint_Counts
     (T    : Frame_Table;
      Upto : Frame_Index)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Post => Count_Free_Up_To (T, Upto)
                  + Count_Alloc_Up_To (T, Upto)
                  + Count_Reserved_Up_To (T, Upto) <= Upto + 1
   is
   begin
      if Upto > 0 then
         Lemma_Disjoint_Counts (T, Upto - 1);
      end if;
   end Lemma_Disjoint_Counts;

   procedure Initialize
     (Mgr            : in out Page_Allocator;
      Base_Phys      : Phys_Addr;
      Reserved_Until : Phys_Addr)
   is
      Span_Bytes : constant Word_64 := Reserved_Until - Base_Phys;
      Res_Pages  : constant Word_64 :=
        (if Span_Bytes = 0 then 0
         elsif Span_Bytes >= Word_64 (Max_Frames) * Page_Size_Bytes
         then Word_64 (Max_Frames)
         else (Span_Bytes + Page_Size_Bytes - 1) / Page_Size_Bytes);
      Lim        : constant Frame_Count := Frame_Count (Res_Pages);
   begin
      Mgr.Base_Phys       := Base_Phys;
      Mgr.Reserved_Frames := 0;
      Mgr.Usable_Count    := 0;
      Mgr.Free_Count      := 0;
      Mgr.Allocated_Count := 0;
      for F in Frame_Index loop
         pragma Loop_Invariant
           (for all K in 0 .. F - 1 =>
              Mgr.Frames (K).State = Frame_Unmapped
              and then Mgr.Frames (K).Owner_Tag = 0);
         Mgr.Frames (F) := (State => Frame_Unmapped, Owner_Tag => 0);
      end loop;

      Lemma_Zero_Counts (Mgr.Frames, Frame_Index'Last);

      if Lim > 0 then
         for F in Frame_Index range 0 .. Lim - 1 loop
            pragma Loop_Invariant (Mgr.Base_Phys = Base_Phys);
            pragma Loop_Invariant (Mgr.Free_Count = 0);
            pragma Loop_Invariant (Mgr.Allocated_Count = 0);
            pragma Loop_Invariant (Mgr.Usable_Count = 0);
            pragma Loop_Invariant (Mgr.Reserved_Frames = F);
            pragma Loop_Invariant (Allocator_Invariant (Mgr));
            pragma Loop_Invariant
              (for all K in F .. Frame_Index'Last =>
                 Mgr.Frames (K).State = Frame_Unmapped);

            declare
               Old_Frames : constant Frame_Table := Mgr.Frames with Ghost;
            begin
               Mgr.Frames (F) := (State => Frame_Reserved, Owner_Tag => 0);
               Mgr.Reserved_Frames := Mgr.Reserved_Frames + 1;
               Lemma_Single_Frame_Update
                 (Old_Frames, Mgr.Frames, F, Frame_Index'Last);
            end;
         end loop;
      end if;
   end Initialize;

   procedure Register_Usable_Region
     (Mgr          : in out Page_Allocator;
      Region_Base  : Phys_Addr;
      Region_Bytes : Word_64)
   is
      Win_Start : constant Phys_Addr := Mgr.Base_Phys;
      Win_End   : constant Phys_Addr :=
        Mgr.Base_Phys + Word_64 (Max_Frames) * Page_Size_Bytes;
      Reg_End   : Phys_Addr;
      Eff_Start : Phys_Addr;
      Eff_End   : Phys_Addr;
   begin
      if Region_Bytes < Page_Size_Bytes then
         return;
      end if;

      if Can_Add_U64 (Region_Base, Region_Bytes) then
         Reg_End := Region_Base + Region_Bytes;
      else
         Reg_End := Phys_Addr'Last;
      end if;

      if Reg_End <= Win_Start or else Region_Base >= Win_End then
         return;
      end if;

      Eff_Start := (if Region_Base > Win_Start then Region_Base else Win_Start);
      --  Round start UP to 4 KiB page boundary
      if (Eff_Start and 16#0FFF#) /= 0 then
         if Eff_Start > Win_End - Page_Size_Bytes then
            return;
         end if;
         Eff_Start := ((Eff_Start + Page_Size_Bytes - 1) / Page_Size_Bytes) * Page_Size_Bytes;
      end if;

      Eff_End := (if Reg_End < Win_End then Reg_End else Win_End);
      --  Round end DOWN to 4 KiB page boundary
      Eff_End := (Eff_End / Page_Size_Bytes) * Page_Size_Bytes;

      if Eff_End <= Eff_Start then
         return;
      end if;

      declare
         First_F : constant Frame_Index :=
           Frame_Index ((Eff_Start - Win_Start) / Page_Size_Bytes);
         Count_F : constant Positive :=
           Positive ((Eff_End - Eff_Start) / Page_Size_Bytes);
         Last_F  : constant Frame_Index := First_F + Count_F - 1;
         Orig_Free  : constant Frame_Count := Mgr.Free_Count with Ghost;
         Orig_Alloc : constant Frame_Count := Mgr.Allocated_Count with Ghost;
         Orig_Res   : constant Frame_Count := Mgr.Reserved_Frames with Ghost;
         Orig_Base  : constant Phys_Addr   := Mgr.Base_Phys with Ghost;
      begin
         for F in First_F .. Last_F loop
            pragma Loop_Invariant (Allocator_Invariant (Mgr));
            pragma Loop_Invariant (Mgr.Base_Phys = Orig_Base);
            pragma Loop_Invariant (Mgr.Allocated_Count = Orig_Alloc);
            pragma Loop_Invariant (Mgr.Reserved_Frames = Orig_Res);
            pragma Loop_Invariant (Mgr.Free_Count >= Orig_Free);

            if Mgr.Frames (F).State = Frame_Unmapped then
               declare
                  Old_Frames : constant Frame_Table := Mgr.Frames with Ghost;
               begin
                  Mgr.Frames (F) := (State => Frame_Free, Owner_Tag => 0);
                  Lemma_Single_Frame_Update
                    (Old_Frames, Mgr.Frames, F, Frame_Index'Last);
                  Lemma_Disjoint_Counts (Mgr.Frames, Frame_Index'Last);
                  Mgr.Free_Count   := Mgr.Free_Count + 1;
                  Mgr.Usable_Count := Mgr.Free_Count + Mgr.Allocated_Count;
               end;
            end if;
         end loop;
      end;
   end Register_Usable_Region;

   procedure Allocate_Page
     (Mgr       : in out Page_Allocator;
      Owner_Tag : Natural;
      For_DMA   : Boolean;
      Frame_Out : out Frame_Index;
      Phys_Out  : out Phys_Addr;
      Status    : out Status_Code)
   is
   begin
      Frame_Out := 0;
      Phys_Out  := Mgr.Base_Phys;

      if Mgr.Free_Count = 0 then
         Status := Status_Out_Of_Memory;
         return;
      end if;

      for F in Frame_Index loop
         pragma Loop_Invariant
           (for all K in 0 .. F - 1 => Mgr.Frames (K).State /= Frame_Free);
         pragma Loop_Invariant
           (if F > 0 then Count_Free_Up_To (Mgr.Frames, F - 1) = 0);

         if Mgr.Frames (F).State = Frame_Free then
            declare
               Old_Frames : constant Frame_Table := Mgr.Frames with Ghost;
               New_State  : constant Frame_State :=
                 (if For_DMA then Frame_DMA else Frame_Allocated);
            begin
               Mgr.Frames (F) :=
                 (State => New_State, Owner_Tag => Owner_Tag);
               Lemma_Single_Frame_Update
                 (Old_Frames, Mgr.Frames, F, Frame_Index'Last);
               Mgr.Free_Count      := Mgr.Free_Count - 1;
               Mgr.Allocated_Count := Mgr.Allocated_Count + 1;
               Frame_Out           := F;
               Phys_Out            := Frame_To_Phys (Mgr, F);
               Status              := Status_OK;
               return;
            end;
         end if;
         pragma Assert (Count_Free_Up_To (Mgr.Frames, F) = 0);
      end loop;

      pragma Assert (Count_Free_Up_To (Mgr.Frames, Frame_Index'Last) = 0);
      Status := Status_Out_Of_Memory;
   end Allocate_Page;

   procedure Allocate_Contiguous_DMA
     (Mgr         : in out Page_Allocator;
      Num_Pages   : DMA_Page_Count;
      Owner_Tag   : Natural;
      First_Frame : out Frame_Index;
      Phys_Out    : out Phys_Addr;
      Status      : out Status_Code)
   is
      Max_Start : Frame_Index;
   begin
      First_Frame := 0;
      Phys_Out    := Mgr.Base_Phys;

      if Mgr.Free_Count < Num_Pages then
         Status := Status_Out_Of_Memory;
         return;
      end if;

      Max_Start := Max_Frames - Num_Pages;

      for Start_F in 0 .. Max_Start loop
         declare
            All_Free : Boolean := True;
         begin
            for Off in 0 .. Num_Pages - 1 loop
               pragma Loop_Invariant
                 (All_Free =
                    (for all J in Start_F .. Start_F + Off - 1 =>
                       Mgr.Frames (J).State = Frame_Free));
               if Mgr.Frames (Start_F + Off).State /= Frame_Free then
                  All_Free := False;
                  exit;
               end if;
            end loop;

            if All_Free then
               declare
                  Init_Frames : constant Frame_Table := Mgr.Frames with Ghost;
                  Init_Free   : constant Frame_Count := Mgr.Free_Count with Ghost;
                  Init_Alloc  : constant Frame_Count := Mgr.Allocated_Count with Ghost;
                  Init_Usable : constant Frame_Count := Mgr.Usable_Count with Ghost;
                  Init_Base   : constant Phys_Addr   := Mgr.Base_Phys with Ghost;
               begin
                  for Off in 0 .. Num_Pages - 1 loop
                     pragma Loop_Invariant (Allocator_Invariant (Mgr));
                     pragma Loop_Invariant (Mgr.Base_Phys = Init_Base);
                     pragma Loop_Invariant (Mgr.Usable_Count = Init_Usable);
                     pragma Loop_Invariant (Mgr.Free_Count = Init_Free - Off);
                     pragma Loop_Invariant (Mgr.Allocated_Count = Init_Alloc + Off);
                     pragma Loop_Invariant
                       (for all F in Frame_Index =>
                          (if F in Start_F .. Start_F + Off - 1 then
                              Mgr.Frames (F).State = Frame_DMA
                              and then Mgr.Frames (F).Owner_Tag = Owner_Tag
                           else
                              Mgr.Frames (F) = Init_Frames (F)));

                     declare
                        Step_Frames : constant Frame_Table := Mgr.Frames with Ghost;
                        Cur_F       : constant Frame_Index := Start_F + Off;
                     begin
                        Mgr.Frames (Cur_F) :=
                          (State => Frame_DMA, Owner_Tag => Owner_Tag);
                        Lemma_Single_Frame_Update
                          (Step_Frames, Mgr.Frames, Cur_F, Frame_Index'Last);
                        Mgr.Free_Count      := Mgr.Free_Count - 1;
                        Mgr.Allocated_Count := Mgr.Allocated_Count + 1;
                     end;
                  end loop;

                  First_Frame := Start_F;
                  Phys_Out    := Frame_To_Phys (Mgr, Start_F);
                  Status      := Status_OK;
                  return;
               end;
            end if;
         end;
      end loop;

      Status := Status_Out_Of_Memory;
   end Allocate_Contiguous_DMA;

   procedure Free_Page
     (Mgr            : in out Page_Allocator;
      Frame          : Frame_Index;
      Expected_Owner : Natural;
      Status         : out Status_Code)
   is
   begin
      if Mgr.Frames (Frame).State not in Frame_Allocated | Frame_DMA then
         Status := Status_Invalid_State;
         return;
      end if;

      if Mgr.Frames (Frame).Owner_Tag /= Expected_Owner then
         Status := Status_Unauthorized;
         return;
      end if;

      declare
         Old_Frames : constant Frame_Table := Mgr.Frames with Ghost;
      begin
         Mgr.Frames (Frame) := (State => Frame_Free, Owner_Tag => 0);
         Lemma_Single_Frame_Update
           (Old_Frames, Mgr.Frames, Frame, Frame_Index'Last);
         Mgr.Free_Count      := Mgr.Free_Count + 1;
         Mgr.Allocated_Count := Mgr.Allocated_Count - 1;
         Status              := Status_OK;
      end;
   end Free_Page;

end NakedCore.Memory.Pages;
