------------------------------------------------------------------------------
--  NakedCore Boot Memory Bridge — Binds E820/PVH RAM Map to SPARK Pages    --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces;             use Interfaces;
with NakedCore.Memory;       use NakedCore.Memory;
with NakedCore.Memory.Pages; use NakedCore.Memory.Pages;

package NakedCore.Boot.Memory
  with SPARK_Mode => On
is

   procedure Initialize_System_Pages (Mgr : in out Page_Allocator)
     with Global => Boot_State,
          Post   => Allocator_Invariant (Mgr)
                    and then Mgr.Allocated_Count = 0;

   procedure Zeroize_Physical_Frame (Phys : Phys_Addr)
     with Global => null,
          Pre    => Is_Page_Aligned (Phys) and then Phys >= 16#0010_0000#;

end NakedCore.Boot.Memory;
