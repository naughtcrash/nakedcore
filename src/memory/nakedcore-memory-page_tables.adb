pragma SPARK_Mode (On);

package body NakedCore.Memory.Page_Tables
  with SPARK_Mode => On
is

   procedure Build_4K_PTE
     (Phys_Frame : Phys_Addr;
      Perm       : Page_Permissions;
      Raw_Entry  : out Word_64;
      Status     : out Status_Code)
   is
      Flags : Word_64 := PTE_Present;
   begin
      Raw_Entry := 0;
      if not Is_Page_Aligned (Phys_Frame)
        or else Phys_Frame > Max_Canonical_Phys
        or else not Is_WX_Safe (Perm)
      then
         Status := Status_Invalid_Argument;
         return;
      end if;

      Status := Status_OK;
      if not Perm.Readable then
         return;
      end if;

      if Perm.Writable then
         Flags := Flags or PTE_Writable;
      end if;
      if not Perm.Executable then
         Flags := Flags or PTE_No_Execute;
      end if;
      if Perm.Uncached then
         Flags := Flags or PTE_Cache_Disable or PTE_Write_Through;
      end if;

      Raw_Entry := (Phys_Frame and PTE_Addr_Mask_4K) or Flags;
   end Build_4K_PTE;

   procedure Build_2M_PDE
     (Phys_Frame : Phys_Addr;
      Perm       : Page_Permissions;
      Raw_Entry  : out Word_64;
      Status     : out Status_Code)
   is
      Flags : Word_64 := PTE_Present or PTE_Huge_Page;
   begin
      Raw_Entry := 0;
      if not Is_2MiB_Aligned (Phys_Frame)
        or else Phys_Frame > Max_Canonical_Phys
        or else not Is_WX_Safe (Perm)
      then
         Status := Status_Invalid_Argument;
         return;
      end if;

      Status := Status_OK;
      if not Perm.Readable then
         return;
      end if;

      if Perm.Writable then
         Flags := Flags or PTE_Writable;
      end if;
      if not Perm.Executable then
         Flags := Flags or PTE_No_Execute;
      end if;
      if Perm.Uncached then
         Flags := Flags or PTE_Cache_Disable or PTE_Write_Through;
      end if;

      Raw_Entry := (Phys_Frame and PTE_Addr_Mask_2M) or Flags;
   end Build_2M_PDE;

   procedure Init_Address_Space (Map : out Address_Space_Map) is
   begin
      Map := (Count => 0, Regions => (others => <>));
   end Init_Address_Space;

   procedure Add_Verified_Region
     (Map    : in out Address_Space_Map;
      Base   : Phys_Addr;
      Length : Word_64;
      Perm   : Page_Permissions;
      Status : out Status_Code)
   is
   begin
      if Length = 0
        or else not Is_Page_Aligned (Base)
        or else not Is_Page_Aligned (Length)
        or else not Can_Add_U64 (Base, Length)
        or else Base + Length - 1 > Max_Canonical_Phys
        or else not Is_WX_Safe (Perm)
      then
         Status := Status_Invalid_Argument;
         return;
      end if;

      if Map.Count = Max_Mapped_Regions then
         Status := Status_Capacity_Reached;
         return;
      end if;

      for I in 1 .. Map.Count loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              Regions_Disjoint (Map.Regions (K).Base, Map.Regions (K).Length,
                                Base, Length)
              and then
              Regions_Disjoint (Base, Length,
                                Map.Regions (K).Base, Map.Regions (K).Length));

         if not Regions_Disjoint
                  (Map.Regions (I).Base, Map.Regions (I).Length, Base, Length)
         then
            Status := Status_Already_Exists;
            return;
         end if;
      end loop;

      Map.Count := Map.Count + 1;
      Map.Regions (Map.Count) :=
        (Active => True,
         Base   => Base,
         Length => Length,
         Perm   => Perm);
      Status := Status_OK;
   end Add_Verified_Region;

end NakedCore.Memory.Page_Tables;
