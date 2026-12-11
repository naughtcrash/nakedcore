------------------------------------------------------------------------------
--  NakedCore Formally Verified Page-Table Entry & W^X Address-Space Logic  --
--  Proves (SPARK_Mode => On):                                              --
--    1. Strict W^X: No constructed PTE/PDE is ever Writable AND Executable --
--    2. Alignment & canonical physical frame boundaries (< 2^52)           --
--    3. Pairwise disjointness across registered address-space regions      --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Memory.Page_Tables
  with SPARK_Mode => On
is

   PTE_Present       : constant Word_64 := 16#0000_0000_0000_0001#;
   PTE_Writable      : constant Word_64 := 16#0000_0000_0000_0002#;
   PTE_Write_Through : constant Word_64 := 16#0000_0000_0000_0008#;
   PTE_Cache_Disable : constant Word_64 := 16#0000_0000_0000_0010#;
   PTE_Huge_Page     : constant Word_64 := 16#0000_0000_0000_0080#;
   PTE_No_Execute    : constant Word_64 := 16#8000_0000_0000_0000#;
   PTE_Addr_Mask_4K  : constant Word_64 := 16#000F_FFFF_FFFF_F000#;
   PTE_Addr_Mask_2M  : constant Word_64 := 16#000F_FFFF_FFE0_0000#;

   type Page_Permissions is record
      Readable   : Boolean := False;
      Writable   : Boolean := False;
      Executable : Boolean := False;
      Uncached   : Boolean := False;
   end record;

   function Is_WX_Safe (Perm : Page_Permissions) return Boolean is
     (not (Perm.Writable and Perm.Executable)
      and then (if Perm.Writable or Perm.Executable then Perm.Readable));

   function Entry_Is_WX_Safe (Raw_Entry : Word_64) return Boolean is
     ((Raw_Entry and PTE_Present) = 0
      or else not (((Raw_Entry and PTE_Writable) /= 0)
                   and ((Raw_Entry and PTE_No_Execute) = 0)));

   procedure Build_4K_PTE
     (Phys_Frame : Phys_Addr;
      Perm       : Page_Permissions;
      Raw_Entry  : out Word_64;
      Status     : out Status_Code)
     with Post =>
       (if not Is_Page_Aligned (Phys_Frame)
          or else Phys_Frame > Max_Canonical_Phys
          or else not Is_WX_Safe (Perm)
        then
           Status = Status_Invalid_Argument and then Raw_Entry = 0
        else
           Status = Status_OK
           and then Entry_Is_WX_Safe (Raw_Entry)
           and then
             (if Perm.Readable then
                 (Raw_Entry and PTE_Present) /= 0
                 and then (Raw_Entry and PTE_Addr_Mask_4K) = Phys_Frame
              else
                 Raw_Entry = 0));

   procedure Build_2M_PDE
     (Phys_Frame : Phys_Addr;
      Perm       : Page_Permissions;
      Raw_Entry  : out Word_64;
      Status     : out Status_Code)
     with Post =>
       (if not Is_2MiB_Aligned (Phys_Frame)
          or else Phys_Frame > Max_Canonical_Phys
          or else not Is_WX_Safe (Perm)
        then
           Status = Status_Invalid_Argument and then Raw_Entry = 0
        else
           Status = Status_OK
           and then Entry_Is_WX_Safe (Raw_Entry)
           and then
             (if Perm.Readable then
                 (Raw_Entry and PTE_Present) /= 0
                 and then (Raw_Entry and PTE_Huge_Page) /= 0
                 and then (Raw_Entry and PTE_Addr_Mask_2M) = Phys_Frame
              else
                 Raw_Entry = 0));

   --  Verified Address-Space Region Table (up to 32 disjoint W^X segments)
   Max_Mapped_Regions : constant := 32;
   subtype Region_Count is Natural range 0 .. Max_Mapped_Regions;
   subtype Region_Slot  is Positive range 1 .. Max_Mapped_Regions;

   type Mapped_Region is record
      Active : Boolean          := False;
      Base   : Phys_Addr        := 0;
      Length : Word_64          := 0;
      Perm   : Page_Permissions := (others => False);
   end record;

   type Mapped_Region_Array is array (Region_Slot) of Mapped_Region;

   type Address_Space_Map is record
      Count   : Region_Count        := 0;
      Regions : Mapped_Region_Array := (others => <>);
   end record;

   function Address_Space_Valid (Map : Address_Space_Map) return Boolean is
     ((for all I in Region_Slot =>
         (if I <= Map.Count then
             Map.Regions (I).Active
             and then Map.Regions (I).Length > 0
             and then Is_Page_Aligned (Map.Regions (I).Base)
             and then Is_Page_Aligned (Map.Regions (I).Length)
             and then Can_Add_U64 (Map.Regions (I).Base, Map.Regions (I).Length)
             and then Map.Regions (I).Base + Map.Regions (I).Length - 1 <= Max_Canonical_Phys
             and then Is_WX_Safe (Map.Regions (I).Perm)
          else
             not Map.Regions (I).Active))
      and then
      (for all I in 1 .. Map.Count =>
         (for all J in 1 .. Map.Count =>
            (if I /= J then
                Regions_Disjoint
                  (Map.Regions (I).Base, Map.Regions (I).Length,
                   Map.Regions (J).Base, Map.Regions (J).Length)))));

   procedure Init_Address_Space (Map : out Address_Space_Map)
     with Post => Address_Space_Valid (Map) and then Map.Count = 0;

   procedure Add_Verified_Region
     (Map    : in out Address_Space_Map;
      Base   : Phys_Addr;
      Length : Word_64;
      Perm   : Page_Permissions;
      Status : out Status_Code)
     with Pre  => Address_Space_Valid (Map),
          Post => Address_Space_Valid (Map)
                  and then
                    (if Status = Status_OK then
                        Map.Count = Map'Old.Count + 1
                        and then Map.Regions (Map.Count).Base = Base
                        and then Map.Regions (Map.Count).Length = Length
                        and then Map.Regions (Map.Count).Perm = Perm
                     else
                        Map = Map'Old);

end NakedCore.Memory.Page_Tables;
