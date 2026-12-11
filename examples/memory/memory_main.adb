------------------------------------------------------------------------------
--  Milestone 2 Bare-Metal Demonstrator: Formally Verified Memory Subsystem --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces;             use Interfaces;
with NakedCore;              use NakedCore;
with NakedCore.Boot;
with NakedCore.Boot.Memory;
with NakedCore.Drivers.Serial;
with NakedCore.Memory.Pages; use NakedCore.Memory.Pages;
with NakedCore.Memory.Arena; use NakedCore.Memory.Arena;
with NakedCore.Memory.Pools; use NakedCore.Memory.Pools;

procedure Memory_Main
  with SPARK_Mode => On
is
   package Ser renames NakedCore.Drivers.Serial;

   Pages     : Page_Allocator;
   Arena     : Bounded_Arena;
   Pool      : Buffer_Pool;

   F1, F2    : Frame_Index;
   DMA_F     : Frame_Index;
   P1, P2, D : Phys_Addr;
   A_First   : Arena_Index;
   A_Last    : Arena_Index;
   H1, H2    : Buffer_Handle;
   St        : Status_Code;
   HW        : NakedCore.Boot.Hardware_Summary;
begin
   NakedCore.Boot.Initialize (Emit_Banner => True);
   HW := NakedCore.Boot.Get_Hardware_Summary;

   Ser.Put_String ("Discovered RAM (MiB): ");
   Ser.Put_U64 (HW.Usable_RAM_Bytes / (1024 * 1024));
   Ser.New_Line;

   NakedCore.Boot.Memory.Initialize_System_Pages (Pages);
   Ser.Put_String ("Managed free 4K frames: ");
   Ser.Put_U64 (Word_64 (Pages.Free_Count));
   Ser.New_Line;

   if Pages.Free_Count < 16 then
      NakedCore.Boot.Panic ("Insufficient free physical frames");
   end if;

   --  1. Physical page allocation, non-overlap check, double-free & reclamation
   Allocate_Page (Pages, Owner_Tag => 1, For_DMA => False,
                  Frame_Out => F1, Phys_Out => P1, Status => St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("Page allocation 1 failed");
   end if;

   Allocate_Page (Pages, Owner_Tag => 1, For_DMA => False,
                  Frame_Out => F2, Phys_Out => P2, Status => St);
   if St /= Status_OK or else F1 = F2 or else P1 = P2 then
      NakedCore.Boot.Panic ("Page allocation 2 failed or overlapped");
   end if;

   Allocate_Contiguous_DMA (Pages, Num_Pages => 4, Owner_Tag => 1,
                            First_Frame => DMA_F, Phys_Out => D, Status => St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("Contiguous DMA allocation failed");
   end if;

   Free_Page (Pages, F1, Expected_Owner => 1, Status => St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("Page free failed");
   end if;

   --  Verify double-free rejection
   Free_Page (Pages, F1, Expected_Owner => 1, Status => St);
   if St /= Status_Invalid_State then
      NakedCore.Boot.Panic ("Double-free was not rejected");
   end if;

   --  2. Arena allocator & exhaustion test
   Initialize (Arena, Capacity => 1024);
   Allocate_Slice (Arena, Size_Bytes => 256, Alignment => 64,
                   First_Idx => A_First, Last_Idx => A_Last, Status => St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("Arena slice failed");
   end if;
   Allocate_Slice (Arena, Size_Bytes => 1024, Alignment => 64,
                   First_Idx => A_First, Last_Idx => A_Last, Status => St);
   if St /= Status_Out_Of_Memory then
      NakedCore.Boot.Panic ("Arena exhaustion check failed");
   end if;
   Reset_And_Zeroize (Arena);

   --  3. Buffer Pool unique ownership, stale-handle protection & reclamation
   Initialize (Pool);
   Acquire (Pool, Owner_Core => 0, Owner_Tenant => 1, Handle => H1, Status => St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("Pool acquire 1 failed");
   end if;
   Acquire (Pool, Owner_Core => 0, Owner_Tenant => 1, Handle => H2, Status => St);
   if St /= Status_OK or else H1.Index = H2.Index then
      NakedCore.Boot.Panic ("Pool acquire 2 failed or duplicated slot");
   end if;

   declare
      Saved_Stale : Buffer_Handle := H1;
   begin
      Release (Pool, H1, St);
      if St /= Status_OK then
         NakedCore.Boot.Panic ("Pool release failed");
      end if;
      Release (Pool, Saved_Stale, St);
      if St /= Status_Invalid_State then
         NakedCore.Boot.Panic ("Stale pool handle release was not rejected");
      end if;
   end;
   Release (Pool, H2, St);

   Ser.Put_Line ("NAKEDCORE_MEMORY_OK");
   Ser.Put_Line ("NAKEDCORE_BOOT_OK");
   NakedCore.Boot.Shutdown (Success => True);
end Memory_Main;
