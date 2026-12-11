------------------------------------------------------------------------------
--  NakedCore Memory Subsystem — Shared Arithmetic & Region Predicates      --
--  100% SPARK_Mode => On                                                   --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package NakedCore.Memory
  with Pure, SPARK_Mode => On
is

   Max_Canonical_Phys : constant Phys_Addr := 16#000F_FFFF_FFFF_FFFF#; --  2^52 - 1

   function Is_Page_Aligned (Addr : Phys_Addr) return Boolean is
     ((Addr and 16#0FFF#) = 0);

   function Is_2MiB_Aligned (Addr : Phys_Addr) return Boolean is
     ((Addr and 16#001F_FFFF#) = 0);

   function Can_Add_U64 (A, B : Word_64) return Boolean is
     (A <= Word_64'Last - B);

   function Regions_Disjoint
     (Base_A : Phys_Addr; Len_A : Word_64;
      Base_B : Phys_Addr; Len_B : Word_64) return Boolean
   is
     (Len_A = 0
      or else Len_B = 0
      or else (Can_Add_U64 (Base_A, Len_A)
               and then Base_A + Len_A <= Base_B)
      or else (Can_Add_U64 (Base_B, Len_B)
               and then Base_B + Len_B <= Base_A));

end NakedCore.Memory;
