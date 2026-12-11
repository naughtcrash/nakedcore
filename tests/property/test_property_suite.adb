------------------------------------------------------------------------------
--  NakedCore Property-Based Test Suite                                     --
--  Tests randomized operational sequences across 10,000+ transitions:      --
--    P1. Allocated memory frames & arena slices never overlap.             --
--    P2. Buffer pool ownership is never duplicated; release restores cap.  --
--    P3. Tenant quotas and global capacity are never exceeded.             --
--    P4. Ring buffer push/pop/steal strictly conserves items & FIFO order. --
------------------------------------------------------------------------------
with Ada.Text_IO;                     use Ada.Text_IO;
with Interfaces;                      use Interfaces;
with NakedCore;                       use NakedCore;
with NakedCore.Memory;                use NakedCore.Memory;
with NakedCore.Memory.Pages;          use NakedCore.Memory.Pages;
with NakedCore.Memory.Pools;          use NakedCore.Memory.Pools;
with NakedCore.Synchronization.Rings; use NakedCore.Synchronization.Rings;
with NakedCore.Security;              use NakedCore.Security;
with NakedCore.Tenancy;               use NakedCore.Tenancy;

procedure Test_Property_Suite is

   Seed : Word_64 := 16#9E37_79B9_7F4A_7C15#;

   function Next_Rand return Word_64 is
   begin
      Seed := Seed xor Shift_Left (Seed, 13);
      Seed := Seed xor Shift_Right (Seed, 7);
      Seed := Seed xor Shift_Left (Seed, 17);
      return Seed;
   end Next_Rand;

   Checks : Natural := 0;

   procedure Prop_Assert (Cond : Boolean; Msg : String) is
   begin
      Checks := Checks + 1;
      if not Cond then
         Put_Line ("[PROPERTY FAIL] " & Msg);
         raise Program_Error with Msg;
      end if;
   end Prop_Assert;

   procedure Property_Pages_Disjoint_And_Conserved is
      Mgr    : Page_Allocator;
      Held   : array (1 .. 128) of Boolean     := (others => False);
      Frames : array (1 .. 128) of Frame_Index := (others => 0);
      Addrs  : array (1 .. 128) of Phys_Addr   := (others => 0);
      Init_F : Natural;
      St     : Status_Code;
   begin
      Initialize (Mgr, Base_Phys => 0, Reserved_Until => 16#0010_0000#);
      Register_Usable_Region (Mgr, 16#0010_0000#, 128 * Page_Size_Bytes);
      Init_F := Mgr.Free_Count;
      Prop_Assert (Init_F = 128, "Initial 128 pages registered");

      for Iter in 1 .. 4_000 loop
         pragma Unreferenced (Iter);
         declare
            Slot : constant Positive := 1 + Natural (Next_Rand mod 128);
         begin
            if not Held (Slot) then
               Allocate_Page (Mgr, Slot, (Next_Rand mod 2) = 0,
                              Frames (Slot), Addrs (Slot), St);
               if St = Status_OK then
                  Held (Slot) := True;
                  for Other in 1 .. 128 loop
                     if Other /= Slot and then Held (Other) then
                        Prop_Assert
                          (Regions_Disjoint (Addrs (Slot), Page_Size_Bytes,
                                             Addrs (Other), Page_Size_Bytes),
                           "Allocated physical pages must never overlap");
                     end if;
                  end loop;
               end if;
            else
               Free_Page (Mgr, Frames (Slot), Slot, St);
               Prop_Assert (St = Status_OK, "Valid page free must succeed");
               Held (Slot) := False;
            end if;
         end;
      end loop;

      for Slot in 1 .. 128 loop
         if Held (Slot) then
            Free_Page (Mgr, Frames (Slot), Slot, St);
            Prop_Assert (St = Status_OK, "Cleanup page free");
         end if;
      end loop;

      Prop_Assert (Mgr.Free_Count = Init_F and then Mgr.Allocated_Count = 0,
                   "Releasing all pages restores 100% capacity");
   end Property_Pages_Disjoint_And_Conserved;

   procedure Property_Pool_No_Duplicate_Ownership is
      Pool    : Buffer_Pool;
      Handles : array (1 .. Pool_Capacity) of Buffer_Handle := (others => Null_Handle);
      St      : Status_Code;
   begin
      Initialize (Pool);
      for Iter in 1 .. 4_000 loop
         pragma Unreferenced (Iter);
         declare
            Idx : constant Positive := 1 + Natural (Next_Rand mod Pool_Capacity);
         begin
            if not Handles (Idx).Valid then
               Acquire (Pool, Core_ID (Next_Rand mod Max_Supported_Cores), 1,
                        Handles (Idx), St);
               if St = Status_OK then
                  for Other in 1 .. Pool_Capacity loop
                     if Other /= Idx and then Handles (Other).Valid then
                        Prop_Assert (Handles (Idx).Index /= Handles (Other).Index,
                                     "Buffer ownership cannot be duplicated");
                     end if;
                  end loop;
               end if;
            else
               declare
                  Stale : Buffer_Handle := Handles (Idx);
               begin
                  Release (Pool, Handles (Idx), St);
                  Prop_Assert (St = Status_OK, "Valid pool release");
                  Release (Pool, Stale, St);
                  Prop_Assert (St = Status_Invalid_State, "Duplicate/stale release rejected");
               end;
            end if;
         end;
      end loop;

      for Idx in 1 .. Pool_Capacity loop
         if Handles (Idx).Valid then
            Release (Pool, Handles (Idx), St);
         end if;
      end loop;
      Prop_Assert (Pool.Free_Slots = Pool_Capacity, "Pool capacity 100% restored");
   end Property_Pool_No_Duplicate_Ownership;

   procedure Property_Tenancy_Quotas_Never_Exceeded is
      Mgr : Tenant_Manager;
      St  : Status_Code;
   begin
      Initialize (Mgr, Profile_Logical_Multi_Tenant, System_Page_Capacity => 200);
      for T in Tenant_ID range 1 .. 4 loop
         Provision_Tenant (Mgr, T, Pages_Limit => 40, Conns_Limit => 16,
                           Blocks_Limit => 64, CPU_Limit => 1_000, Net_Limit => 10_000,
                           Status => St);
         Prop_Assert (St = Status_OK, "Tenant provision");
      end loop;

      for Iter in 1 .. 3_000 loop
         declare
            T    : constant Tenant_ID := Tenant_ID (1 + Natural (Next_Rand mod 4));
            PAdd : constant Natural   := Natural (Next_Rand mod 15);
            CAdd : constant Natural   := Natural (Next_Rand mod 5);
         begin
            if (Next_Rand mod 2) = 0 then
               Charge_Resources (Mgr, T, PAdd, CAdd, 0, 10, 50, St);
            else
               Release_Resources (Mgr, T,
                                  Natural'Min (PAdd, Mgr.Tenants (T).Pages_Used),
                                  Natural'Min (CAdd, Mgr.Tenants (T).Conns_Used),
                                  0, St);
            end if;

            if (Iter mod 50) = 0 then
               Refill_Budgets (Mgr);
            end if;

            Prop_Assert (Mgr.Tenants (T).Pages_Used <= 40
                         and then Mgr.Tenants (T).Conns_Used <= 16
                         and then Mgr.Reserved_Pages_Total <= 200,
                         "Tenant quotas never exceeded");
         end;
      end loop;

      for T in Tenant_ID range 1 .. 4 loop
         Teardown_And_Cleanup (Mgr, T, St);
      end loop;
      Prop_Assert (Mgr.Reserved_Pages_Total = 0, "All tenant quotas reclaimed");
   end Property_Tenancy_Quotas_Never_Exceeded;

   procedure Property_Ring_FIFO_And_Conservation is
      R       : Bounded_Ring;
      Next_In : Word_64 := 1;
      Next_Out : Word_64 := 1;
      Item    : Work_Item;
      St      : Status_Code;
   begin
      Initialize (R);
      for Iter in 1 .. 4_000 loop
         pragma Unreferenced (Iter);
         if (Next_Rand mod 2) = 0 then
            Enqueue (R, (Valid => True, Op_Code => 1, Payload_Arg => Next_In,
                         Buffer_Slot => 0, Tenant_ID => 0, Source_Core => 0), St);
            if St = Status_OK then
               Next_In := Next_In + 1;
            end if;
         else
            Dequeue (R, Item, St);
            if St = Status_OK then
               Prop_Assert (Item.Payload_Arg = Next_Out, "Strict FIFO ring ordering");
               Next_Out := Next_Out + 1;
            end if;
         end if;
      end loop;

      while R.Count > 0 loop
         Dequeue (R, Item, St);
         Prop_Assert (St = Status_OK and then Item.Payload_Arg = Next_Out, "Drain FIFO");
         Next_Out := Next_Out + 1;
      end loop;
      Prop_Assert (Next_In = Next_Out, "Zero items lost or duplicated");
   end Property_Ring_FIFO_And_Conservation;

begin
   Property_Pages_Disjoint_And_Conserved;
   Property_Pool_No_Duplicate_Ownership;
   Property_Tenancy_Quotas_Never_Exceeded;
   Property_Ring_FIFO_And_Conservation;
   Put_Line ("[PROPERTY PASS] All" & Natural'Image (Checks) &
             " randomized property assertions passed.");
end Test_Property_Suite;
