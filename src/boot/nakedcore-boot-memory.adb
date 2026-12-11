pragma SPARK_Mode (Off);

with NakedCore.Arch.Active_Platform; use NakedCore.Arch.Active_Platform;

package body NakedCore.Boot.Memory
  with SPARK_Mode => Off
is

   procedure Initialize_System_Pages (Mgr : in out Page_Allocator) is
      Info    : constant Platform_Info := Get_Platform_Info;
      Base    : constant Phys_Addr     := Info.DRAM_Base_Phys;
      Min_Res : constant Phys_Addr     :=
        (if Info.Kernel_Phys_End > Base + 16#0010_0000#
         then Info.Kernel_Phys_End
         else Base + 16#0020_0000#);
   begin
      NakedCore.Memory.Pages.Initialize
        (Mgr            => Mgr,
         Base_Phys      => Base,
         Reserved_Until => Min_Res);

      for I in 1 .. Info.Region_Count loop
         if Info.Regions (I).Is_Usable then
            NakedCore.Memory.Pages.Register_Usable_Region
              (Mgr          => Mgr,
               Region_Base  => Info.Regions (I).Base,
               Region_Bytes => Info.Regions (I).Length);
         end if;
      end loop;
   end Initialize_System_Pages;

   procedure Zeroize_Physical_Frame (Phys : Phys_Addr) is
   begin
      Zeroize_Physical_Page (Phys);
   end Zeroize_Physical_Frame;

end NakedCore.Boot.Memory;
