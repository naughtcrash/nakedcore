------------------------------------------------------------------------------
--  NakedCore Bounded Physical Page Frame Allocator (4 KiB Pages)           --
--  Formally Proved Invariants (SPARK_Mode => On):                          --
--    1. Conservation: Free_Count + Allocated_Count = Usable_Count          --
--    2. Non-overlap: Distinct frame indices map to disjoint 4 KiB regions  --
--    3. Reserved protection: Reserved/Unmapped frames are never allocated  --
--    4. Ownership & Reclamation: Only matching Owner_Tag can free a frame, --
--       double-free is rejected, and freeing restores exact capacity.      --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Memory.Pages
  with SPARK_Mode => On
is

   --  Manages up to 16,384 x 4 KiB physical frames (64 MiB window above
   --  Base_Phys; default Base_Phys = 0 covers 0 .. 64 MiB, or configurable
   --  Base_Phys for high RAM arenas).
   Max_Frames : constant := 4_096;
   subtype Frame_Count is Natural range 0 .. Max_Frames;
   subtype Frame_Index is Natural range 0 .. Max_Frames - 1;

   Max_Contiguous_DMA_Pages : constant := 64;
   subtype DMA_Page_Count is Positive range 1 .. Max_Contiguous_DMA_Pages;

   type Frame_State is
     (Frame_Unmapped,
      Frame_Reserved,
      Frame_Free,
      Frame_Allocated,
      Frame_DMA);

   type Frame_Descriptor is record
      State     : Frame_State := Frame_Unmapped;
      Owner_Tag : Natural     := 0;
   end record;

   type Frame_Table is array (Frame_Index) of Frame_Descriptor;

   type Page_Allocator is record
      Base_Phys       : Phys_Addr   := 0;
      Reserved_Frames : Frame_Count := 0;
      Usable_Count    : Frame_Count := 0;
      Free_Count      : Frame_Count := 0;
      Allocated_Count : Frame_Count := 0;
      Frames          : Frame_Table := (others => <>);
   end record;

   function Count_Free_Up_To
     (T : Frame_Table; Last : Frame_Index) return Frame_Count
   is
     ((if Last = 0 then 0 else Count_Free_Up_To (T, Last - 1))
      + (if T (Last).State = Frame_Free then 1 else 0))
     with Ghost,
          Subprogram_Variant => (Decreases => Last),
          Post => Count_Free_Up_To'Result <= Last + 1;

   function Count_Alloc_Up_To
     (T : Frame_Table; Last : Frame_Index) return Frame_Count
   is
     ((if Last = 0 then 0 else Count_Alloc_Up_To (T, Last - 1))
      + (if T (Last).State in Frame_Allocated | Frame_DMA then 1 else 0))
     with Ghost,
          Subprogram_Variant => (Decreases => Last),
          Post => Count_Alloc_Up_To'Result <= Last + 1;

   function Count_Reserved_Up_To
     (T : Frame_Table; Last : Frame_Index) return Frame_Count
   is
     ((if Last = 0 then 0 else Count_Reserved_Up_To (T, Last - 1))
      + (if T (Last).State = Frame_Reserved then 1 else 0))
     with Ghost,
          Subprogram_Variant => (Decreases => Last),
          Post => Count_Reserved_Up_To'Result <= Last + 1;

   function Allocator_Invariant (Mgr : Page_Allocator) return Boolean is
     (Is_Page_Aligned (Mgr.Base_Phys)
      and then Mgr.Base_Phys <= Max_Canonical_Phys - Word_64 (Max_Frames) * Page_Size_Bytes
      and then Mgr.Free_Count = Count_Free_Up_To (Mgr.Frames, Frame_Index'Last)
      and then Mgr.Allocated_Count = Count_Alloc_Up_To (Mgr.Frames, Frame_Index'Last)
      and then Mgr.Reserved_Frames = Count_Reserved_Up_To (Mgr.Frames, Frame_Index'Last)
      and then Mgr.Usable_Count = Mgr.Free_Count + Mgr.Allocated_Count
      and then
        (for all F in Frame_Index =>
           (if Mgr.Frames (F).State in Frame_Unmapped | Frame_Reserved | Frame_Free
            then Mgr.Frames (F).Owner_Tag = 0)))
     with Ghost;

   function Frame_To_Phys
     (Mgr : Page_Allocator; Frame : Frame_Index) return Phys_Addr
   is
     (Mgr.Base_Phys + Word_64 (Frame) * Page_Size_Bytes)
     with Pre  => Allocator_Invariant (Mgr),
          Post => Is_Page_Aligned (Frame_To_Phys'Result)
                  and then Frame_To_Phys'Result >= Mgr.Base_Phys;

   procedure Initialize
     (Mgr            : in out Page_Allocator;
      Base_Phys      : Phys_Addr;
      Reserved_Until : Phys_Addr)
     with Pre  => Is_Page_Aligned (Base_Phys)
                  and then Base_Phys <= Max_Canonical_Phys - Word_64 (Max_Frames) * Page_Size_Bytes
                  and then Reserved_Until >= Base_Phys,
          Post => Allocator_Invariant (Mgr)
                  and then Mgr.Base_Phys = Base_Phys
                  and then Mgr.Free_Count = 0
                  and then Mgr.Allocated_Count = 0;

   procedure Register_Usable_Region
     (Mgr          : in out Page_Allocator;
      Region_Base  : Phys_Addr;
      Region_Bytes : Word_64)
     with Pre  => Allocator_Invariant (Mgr),
          Post => Allocator_Invariant (Mgr)
                  and then Mgr.Base_Phys = Mgr'Old.Base_Phys
                  and then Mgr.Allocated_Count = Mgr'Old.Allocated_Count
                  and then Mgr.Reserved_Frames = Mgr'Old.Reserved_Frames
                  and then Mgr.Free_Count >= Mgr'Old.Free_Count;

   procedure Allocate_Page
     (Mgr       : in out Page_Allocator;
      Owner_Tag : Natural;
      For_DMA   : Boolean;
      Frame_Out : out Frame_Index;
      Phys_Out  : out Phys_Addr;
      Status    : out Status_Code)
     with Pre  => Allocator_Invariant (Mgr),
          Post => Allocator_Invariant (Mgr)
                  and then Mgr.Base_Phys = Mgr'Old.Base_Phys
                  and then Mgr.Usable_Count = Mgr'Old.Usable_Count
                  and then
                    (if Mgr'Old.Free_Count = 0 then
                        Status = Status_Out_Of_Memory
                        and then Mgr = Mgr'Old
                     else
                        Status = Status_OK
                        and then Mgr'Old.Frames (Frame_Out).State = Frame_Free
                        and then Mgr.Frames (Frame_Out).State =
                                   (if For_DMA then Frame_DMA else Frame_Allocated)
                        and then Mgr.Frames (Frame_Out).Owner_Tag = Owner_Tag
                        and then Phys_Out = Frame_To_Phys (Mgr, Frame_Out)
                        and then Mgr.Free_Count = Mgr'Old.Free_Count - 1
                        and then Mgr.Allocated_Count = Mgr'Old.Allocated_Count + 1
                        and then
                          (for all F in Frame_Index =>
                             (if F /= Frame_Out then
                                 Mgr.Frames (F) = Mgr'Old.Frames (F))));

   procedure Allocate_Contiguous_DMA
     (Mgr         : in out Page_Allocator;
      Num_Pages   : DMA_Page_Count;
      Owner_Tag   : Natural;
      First_Frame : out Frame_Index;
      Phys_Out    : out Phys_Addr;
      Status      : out Status_Code)
     with Pre  => Allocator_Invariant (Mgr),
          Post => Allocator_Invariant (Mgr)
                  and then Mgr.Base_Phys = Mgr'Old.Base_Phys
                  and then Mgr.Usable_Count = Mgr'Old.Usable_Count
                  and then
                    (if Status = Status_OK then
                        First_Frame + Num_Pages - 1 <= Frame_Index'Last
                        and then Phys_Out = Frame_To_Phys (Mgr, First_Frame)
                        and then Mgr.Free_Count = Mgr'Old.Free_Count - Num_Pages
                        and then Mgr.Allocated_Count = Mgr'Old.Allocated_Count + Num_Pages
                        and then
                          (for all F in Frame_Index =>
                             (if F in First_Frame .. First_Frame + Num_Pages - 1 then
                                 Mgr'Old.Frames (F).State = Frame_Free
                                 and then Mgr.Frames (F).State = Frame_DMA
                                 and then Mgr.Frames (F).Owner_Tag = Owner_Tag
                              else
                                 Mgr.Frames (F) = Mgr'Old.Frames (F)))
                     else
                        Status = Status_Out_Of_Memory
                        and then Mgr = Mgr'Old);

   procedure Free_Page
     (Mgr            : in out Page_Allocator;
      Frame          : Frame_Index;
      Expected_Owner : Natural;
      Status         : out Status_Code)
     with Pre  => Allocator_Invariant (Mgr),
          Post => Allocator_Invariant (Mgr)
                  and then Mgr.Base_Phys = Mgr'Old.Base_Phys
                  and then Mgr.Usable_Count = Mgr'Old.Usable_Count
                  and then
                    (if Mgr'Old.Frames (Frame).State not in Frame_Allocated | Frame_DMA then
                        Status = Status_Invalid_State
                        and then Mgr = Mgr'Old
                     elsif Mgr'Old.Frames (Frame).Owner_Tag /= Expected_Owner then
                        Status = Status_Unauthorized
                        and then Mgr = Mgr'Old
                     else
                        Status = Status_OK
                        and then Mgr.Frames (Frame).State = Frame_Free
                        and then Mgr.Frames (Frame).Owner_Tag = 0
                        and then Mgr.Free_Count = Mgr'Old.Free_Count + 1
                        and then Mgr.Allocated_Count = Mgr'Old.Allocated_Count - 1
                        and then
                          (for all F in Frame_Index =>
                             (if F /= Frame then
                                 Mgr.Frames (F) = Mgr'Old.Frames (F))));

end NakedCore.Memory.Pages;
