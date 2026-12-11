------------------------------------------------------------------------------
--  NakedCore AArch64 Active Platform Implementation (ARMv8-A / QEMU virt)  --
--  Implements FDT RAM/CPU discovery, Generic Timers (CNTPCT_EL0), GICv2    --
--  Distributor/CPU Interface & SGI IPIs, and PSCI CPU_ON / SYSTEM_OFF.     --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with Interfaces;                use Interfaces;
with System.Storage_Elements;   use System.Storage_Elements;
with NakedCore.Arch.AArch64.IO; use NakedCore.Arch.AArch64.IO;
with NakedCore.Drivers.Serial;

package body NakedCore.Arch.Active_Platform is

   DRAM_Default_Base : constant Phys_Addr := 16#4000_0000#;
   GICD_Base         : constant Phys_Addr := 16#0800_0000#;
   GICC_Base         : constant Phys_Addr := 16#0801_0000#;

   PSCI_Fn_System_Off : constant Unsigned_64 := 16#8400_0008#;
   PSCI_Fn_CPU_On_64  : constant Unsigned_64 := 16#C400_0003#;

   Kernel_Phys_Start_Sym : Unsigned_8
     with Import, Convention => C, External_Name => "__kernel_phys_start";
   Kernel_Phys_End_Sym : Unsigned_8
     with Import, Convention => C, External_Name => "__kernel_phys_end";
   NC_FDT_Phys_Addr : Unsigned_64
     with Import, Convention => C, External_Name => "nc_fdt_phys_addr";
   AP_PSCI_Entry_Sym : Unsigned_8
     with Import, Convention => C, External_Name => "_ap_psci_entry";
   AP_Stacks_Base : Unsigned_8
     with Import, Convention => C, External_Name => "ap_stacks_base";

   type Per_Core_State is record
      Online_Flag : aliased Unsigned_64 := 0;
      Loop_Ticks  : aliased Unsigned_64 := 0;
      MPIDR       : Unsigned_64         := 0;
      HW_ID_Low   : Byte                := 0;
      NUMA_Node   : Natural             := 0;
      Pad         : Byte_Array (1 .. 31) := (others => 0);
   end record with Alignment => 64;

   Info              : Platform_Info;
   Boot_Counter      : Unsigned_64 := 0;
   PSCI_Use_SMC      : Boolean     := False;
   Discovered_MPIDRs : array (Core_ID) of Unsigned_64 := (others => 0);
   Discovered_CPUs   : Natural     := 0;
   Cores             : array (Core_ID) of Per_Core_State;
   Worker_Fn         : Worker_Callback_Access := null;
   IPI_Count         : aliased Unsigned_64 := 0;

   ---------------------------------------------------------------------------
   --  Exception & GICv2 Hardware IRQ Handlers (called from boot_entry.S)   --
   ---------------------------------------------------------------------------
   procedure Exception_Report
     (ESR_EL1 : Unsigned_64;
      ELR_EL1 : Unsigned_64;
      FAR_EL1 : Unsigned_64;
      Kind    : Unsigned_64)
     with Export,
          Convention    => C,
          External_Name => "nakedcore_aarch64_exception_report";

   procedure Exception_Report
     (ESR_EL1 : Unsigned_64;
      ELR_EL1 : Unsigned_64;
      FAR_EL1 : Unsigned_64;
      Kind    : Unsigned_64)
   is
      package S renames NakedCore.Drivers.Serial;
      EC : constant Unsigned_64 := Shift_Right (ESR_EL1, 26) and 16#3F#;
   begin
      S.New_Line;
      S.Put_String ("[NAKEDCORE-EXCEPTION] AArch64 Kind=");
      S.Put_U64 (Kind);
      S.Put_String (" EC=");
      S.Put_Hex_64 (EC);
      S.Put_String (" ESR=");
      S.Put_Hex_64 (ESR_EL1);
      S.Put_String (" ELR=");
      S.Put_Hex_64 (ELR_EL1);
      S.Put_String (" FAR=");
      S.Put_Hex_64 (FAR_EL1);
      S.New_Line;
      declare
         Dummy : constant Integer_64 :=
           PSCI_Call (PSCI_Use_SMC, PSCI_Fn_System_Off);
         pragma Unreferenced (Dummy);
      begin
         Halt_Forever;
      end;
   end Exception_Report;

   procedure IRQ_Handler
     with Export,
          Convention    => C,
          External_Name => "nakedcore_aarch64_irq_handler";

   procedure IRQ_Handler is
      IAR    : constant Unsigned_32 := MMIO_Read_32 (GICC_Base + 16#00C#);
      IRQ_ID : constant Unsigned_32 := IAR and 16#03FF#;
   begin
      if IRQ_ID < 1020 then
         if IRQ_ID = 1 then
            declare
               Prev : constant Unsigned_64 :=
                 NakedCore.Arch.AArch64.IO.Atomic_Fetch_Add_64
                   (IPI_Count'Address, 1);
               pragma Unreferenced (Prev);
            begin
               null;
            end;
         end if;
         --  Write full IAR (including source CPUID bits [12:10]) to GICC_EOIR
         MMIO_Write_32 (GICC_Base + 16#010#, IAR);
      end if;
   end IRQ_Handler;

   ---------------------------------------------------------------------------
   --  GICv2 Distributor & Per-CPU Interface Setup                          --
   ---------------------------------------------------------------------------
   procedure Init_GIC_Distributor is
   begin
      MMIO_Write_32 (GICD_Base + 16#000#, 0);
      MMIO_Write_32 (GICD_Base + 16#100#, 16#0000_FFFF#);
      MMIO_Write_32 (GICD_Base + 16#000#, 1);
      DSB_ISH;
   end Init_GIC_Distributor;

   procedure Init_GIC_CPU_Interface is
   begin
      --  GICD_ISENABLER0 is banked per CPU for SGIs 0..15
      MMIO_Write_32 (GICD_Base + 16#100#, 16#0000_FFFF#);
      MMIO_Write_32 (GICC_Base + 16#004#, 16#0000_00FF#); --  GICC_PMR
      MMIO_Write_32 (GICC_Base + 16#000#, 1);             --  GICC_CTLR
      DSB_ISH;
   end Init_GIC_CPU_Interface;

   ---------------------------------------------------------------------------
   --  Flattened Device Tree (FDT / DTB) Hardware Discovery                 --
   ---------------------------------------------------------------------------
   function Align_4 (V : Unsigned_64) return Unsigned_64 is
     ((V + 3) and not Unsigned_64 (3));

   function CStr_Equals (Phys : Unsigned_64; Target : String) return Boolean is
   begin
      for I in 0 .. Target'Length - 1 loop
         if Mem_Read_8 (Phys + Unsigned_64 (I)) /=
           Unsigned_8 (Character'Pos (Target (Target'First + I)))
         then
            return False;
         end if;
      end loop;
      return Mem_Read_8 (Phys + Unsigned_64 (Target'Length)) = 0;
   end CStr_Equals;

   function CStr_Starts_With (Phys : Unsigned_64; Prefix : String) return Boolean is
   begin
      for I in 0 .. Prefix'Length - 1 loop
         if Mem_Read_8 (Phys + Unsigned_64 (I)) /=
           Unsigned_8 (Character'Pos (Prefix (Prefix'First + I)))
         then
            return False;
         end if;
      end loop;
      return True;
   end CStr_Starts_With;

   function CStr_Len_Bounded (Phys : Unsigned_64; Limit : Natural := 128) return Natural is
   begin
      for L in 0 .. Limit loop
         if Mem_Read_8 (Phys + Unsigned_64 (L)) = 0 then
            return L;
         end if;
      end loop;
      return Limit;
   end CStr_Len_Bounded;

   procedure Discover_From_FDT is
      FDT_Magic : constant Unsigned_32 := 16#D00D_FEED#;
      FDT_Base  : Unsigned_64 := 0;
      type Node_Focus is (Focus_Other, Focus_Memory, Focus_CPU, Focus_PSCI);
      Depth_Stack : array (0 .. 15) of Node_Focus := (others => Focus_Other);
      Depth       : Integer := -1;
   begin
      if NC_FDT_Phys_Addr >= DRAM_Default_Base
        and then NC_FDT_Phys_Addr < DRAM_Default_Base + 16#4000_0000#
        and then Mem_Read_BE32 (NC_FDT_Phys_Addr) = FDT_Magic
      then
         FDT_Base := NC_FDT_Phys_Addr;
      elsif Mem_Read_BE32 (DRAM_Default_Base) = FDT_Magic then
         FDT_Base := DRAM_Default_Base;
      end if;

      if FDT_Base /= 0 then
         declare
            Total_Sz    : constant Unsigned_32 := Mem_Read_BE32 (FDT_Base + 4);
            Off_Struct  : constant Unsigned_32 := Mem_Read_BE32 (FDT_Base + 8);
            Off_Strings : constant Unsigned_32 := Mem_Read_BE32 (FDT_Base + 12);
            Cur         : Unsigned_64 := FDT_Base + Unsigned_64 (Off_Struct);
            End_Struct  : constant Unsigned_64 := FDT_Base + Unsigned_64 (Total_Sz);
            Str_Base    : constant Unsigned_64 := FDT_Base + Unsigned_64 (Off_Strings);
         begin
            if Total_Sz >= 48 and then Total_Sz <= 2 * 1024 * 1024 then
               for Step in 1 .. 8_192 loop
                  pragma Unreferenced (Step);
                  exit when Cur + 4 > End_Struct;
                  declare
                     Tok : constant Unsigned_32 := Mem_Read_BE32 (Cur);
                  begin
                     Cur := Cur + 4;
                     if Tok = 1 then
                        --  FDT_BEGIN_NODE
                        declare
                           N_Len : constant Natural := CStr_Len_Bounded (Cur);
                           Focus : Node_Focus := Focus_Other;
                        begin
                           if CStr_Equals (Cur, "memory")
                             or else CStr_Starts_With (Cur, "memory@")
                           then
                              Focus := Focus_Memory;
                           elsif CStr_Starts_With (Cur, "cpu@") then
                              Focus := Focus_CPU;
                           elsif CStr_Equals (Cur, "psci")
                             or else CStr_Starts_With (Cur, "psci@")
                           then
                              Focus := Focus_PSCI;
                           end if;

                           Depth := Depth + 1;
                           if Depth in Depth_Stack'Range then
                              Depth_Stack (Depth) := Focus;
                           end if;
                           Cur := Align_4 (Cur + Unsigned_64 (N_Len + 1));
                        end;

                     elsif Tok = 2 then
                        --  FDT_END_NODE
                        if Depth >= 0 then
                           Depth := Depth - 1;
                        end if;

                     elsif Tok = 3 then
                        --  FDT_PROP
                        exit when Cur + 8 > End_Struct;
                        declare
                           P_Len   : constant Unsigned_32 := Mem_Read_BE32 (Cur);
                           Name_Of : constant Unsigned_32 := Mem_Read_BE32 (Cur + 4);
                           Val_Adr : constant Unsigned_64 := Cur + 8;
                           P_Name  : constant Unsigned_64 := Str_Base + Unsigned_64 (Name_Of);
                           Active  : constant Node_Focus  :=
                             (if Depth in Depth_Stack'Range
                              then Depth_Stack (Depth)
                              else Focus_Other);
                        begin
                           exit when Val_Adr + Unsigned_64 (P_Len) > End_Struct;

                           if Active = Focus_Memory
                             and then P_Len >= 16
                             and then CStr_Equals (P_Name, "reg")
                           then
                              declare
                                 M_Base : constant Phys_Addr := Mem_Read_BE64 (Val_Adr);
                                 M_Len  : constant Word_64   := Mem_Read_BE64 (Val_Adr + 8);
                              begin
                                 if M_Len > 0 and then Info.Region_Count < Max_Memory_Regions then
                                    Info.Region_Count := Info.Region_Count + 1;
                                    Info.Regions (Info.Region_Count) :=
                                      (Base      => M_Base,
                                       Length    => M_Len,
                                       Is_Usable => True);
                                    Info.Usable_RAM_Bytes := Info.Usable_RAM_Bytes + M_Len;
                                 end if;
                              end;

                           elsif Active = Focus_CPU
                             and then (P_Len = 4 or else P_Len = 8)
                             and then CStr_Equals (P_Name, "reg")
                           then
                              if Discovered_CPUs < Max_Supported_Cores then
                                 Discovered_MPIDRs (Core_ID (Discovered_CPUs)) :=
                                   (if P_Len = 8
                                    then Mem_Read_BE64 (Val_Adr)
                                    else Unsigned_64 (Mem_Read_BE32 (Val_Adr)));
                                 Discovered_CPUs := Discovered_CPUs + 1;
                              end if;

                           elsif Active = Focus_PSCI
                             and then P_Len >= 4
                             and then CStr_Equals (P_Name, "method")
                           then
                              PSCI_Use_SMC := CStr_Starts_With (Val_Adr, "smc");
                           end if;

                           Cur := Align_4 (Val_Adr + Unsigned_64 (P_Len));
                        end;

                     elsif Tok = 4 then
                        --  FDT_NOP
                        null;
                     elsif Tok = 9 then
                        --  FDT_END
                        exit;
                     else
                        exit;
                     end if;
                  end;
               end loop;
            end if;
         end;
      end if;

      if Info.Usable_RAM_Bytes = 0 then
         Info.Region_Count := 1;
         Info.Regions (1)  :=
           (Base      => DRAM_Default_Base,
            Length    => 128 * 1024 * 1024,
            Is_Usable => True);
         Info.Usable_RAM_Bytes := 128 * 1024 * 1024;
      end if;

      if Discovered_CPUs >= 1 then
         Info.Detected_Cores := Discovered_CPUs;
      else
         Discovered_CPUs       := 1;
         Discovered_MPIDRs (0) := Read_MPIDR_EL1 and 16#FF_00FF_FFFF#;
         Info.Detected_Cores   := 1;
      end if;
   end Discover_From_FDT;

   ---------------------------------------------------------------------------
   --  Platform Initialization & Generic Timer                              --
   ---------------------------------------------------------------------------
   procedure Initialize_Platform is
      Freq     : Unsigned_64;
      BSP_MPID : Unsigned_64;
   begin
      NakedCore.Drivers.Serial.Initialize;

      Info := (others => <>);
      Info.Arch             := Arch_AArch64;
      Info.DRAM_Base_Phys   := DRAM_Default_Base;
      Info.Kernel_Phys_Base :=
        Phys_Addr (To_Integer (Kernel_Phys_Start_Sym'Address));
      Info.Kernel_Phys_End  :=
        Phys_Addr (To_Integer (Kernel_Phys_End_Sym'Address));
      Discovered_CPUs       := 0;

      Freq := Read_CNTFRQ_EL0;
      if Freq < 1_000 or else Freq > 10_000_000_000 then
         Freq := 62_500_000;
      end if;
      Info.Timer_Hz := Freq;
      Boot_Counter  := Read_CNTPCT_EL0;

      Discover_From_FDT;
      Init_GIC_Distributor;
      Init_GIC_CPU_Interface;
      Enable_IRQs;

      BSP_MPID := Read_MPIDR_EL1 and 16#00FF_FFFF#;
      Cores (0).MPIDR       := BSP_MPID;
      Cores (0).HW_ID_Low   := Byte (BSP_MPID and 16#FF#);
      Cores (0).Online_Flag := 1;
      Info.Online_Cores     := 1;
   end Initialize_Platform;

   procedure Finalize_Single_Core_WX is
   begin
      --  AArch64 maps zero RWX pages even during boot (PSCI enters 64-bit .boot.text directly)
      null;
   end Finalize_Single_Core_WX;

   function Target_Arch return Architecture_Kind is
   begin
      return Arch_AArch64;
   end Target_Arch;

   function Target_Arch_Name return String is
   begin
      return "aarch64";
   end Target_Arch_Name;

   function Get_Platform_Info return Platform_Info is
   begin
      return Info;
   end Get_Platform_Info;

   function Clock_Nanoseconds return Word_64 is
      Now     : constant Unsigned_64 := Read_CNTPCT_EL0;
      Elapsed : constant Unsigned_64 :=
        (if Now >= Boot_Counter then Now - Boot_Counter else 0);
      Hz      : constant Unsigned_64 := Info.Timer_Hz;
      Secs    : constant Unsigned_64 := Elapsed / Hz;
      Rem_T   : constant Unsigned_64 := Elapsed mod Hz;
   begin
      return Secs * 1_000_000_000 + (Rem_T * 1_000_000_000) / Hz;
   end Clock_Nanoseconds;

   function Clock_Microseconds return Word_64 is
   begin
      return Clock_Nanoseconds / 1_000;
   end Clock_Microseconds;

   procedure Delay_Microseconds (Micros : Word_64) is
      Target : constant Word_64 := Clock_Microseconds + Micros;
   begin
      while Clock_Microseconds < Target loop
         CPU_Yield;
      end loop;
   end Delay_Microseconds;

   procedure Zeroize_Physical_Page (Phys : Phys_Addr) is
   begin
      for Off in 0 .. (Page_Size_Bytes / 8) - 1 loop
         Mem_Write_64 (Phys + Word_64 (Off * 8), 0);
      end loop;
   end Zeroize_Physical_Page;

   ---------------------------------------------------------------------------
   --  PSCI Multicore Bringup & GICv2 SGI Interprocessor Interrupts         --
   ---------------------------------------------------------------------------
   function Current_Core_ID return Core_ID is
      Probe   : aliased Integer := 0;
      SP_Addr : constant Integer_Address := To_Integer (Probe'Address);
      AP_Base : constant Integer_Address := To_Integer (AP_Stacks_Base'Address);
      AP_Size : constant Integer_Address := 32_768;
   begin
      if SP_Addr >= AP_Base
        and then SP_Addr < AP_Base + Integer_Address (Max_Supported_Cores - 1) * AP_Size
      then
         return Core_ID (1 + Natural ((SP_Addr - AP_Base) / AP_Size));
      else
         return 0;
      end if;
   end Current_Core_ID;

   function Core_HW_ID (Core : Core_ID) return Byte is
   begin
      return Cores (Core).HW_ID_Low;
   end Core_HW_ID;

   function Core_NUMA_Domain (Core : Core_ID) return Natural is
   begin
      return Cores (Core).NUMA_Node;
   end Core_NUMA_Domain;

   function Core_Is_Online (Core : Core_ID) return Boolean is
   begin
      return NakedCore.Arch.AArch64.IO.Atomic_Load_64
               (Cores (Core).Online_Flag'Address) /= 0;
   end Core_Is_Online;

   function Core_Loop_Iterations (Core : Core_ID) return Word_64 is
   begin
      return NakedCore.Arch.AArch64.IO.Atomic_Load_64
               (Cores (Core).Loop_Ticks'Address);
   end Core_Loop_Iterations;

   procedure Set_AP_Worker (Worker : Worker_Callback_Access) is
   begin
      Worker_Fn := Worker;
      DSB_ISH;
   end Set_AP_Worker;

   procedure AP_Entry_C (Raw_Core : Unsigned_64)
     with Export,
          Convention    => C,
          External_Name => "nakedcore_aarch64_ap_entry";

   procedure AP_Entry_C (Raw_Core : Unsigned_64) is
      C     : constant Core_ID     := Core_ID (Natural (Raw_Core) mod Max_Supported_Cores);
      MPIDR : constant Unsigned_64 := Read_MPIDR_EL1 and 16#00FF_FFFF#;
   begin
      Init_GIC_CPU_Interface;
      Enable_IRQs;

      Cores (C).MPIDR     := MPIDR;
      Cores (C).HW_ID_Low := Byte (MPIDR and 16#FF#);
      Atomic_Store_64 (Cores (C).Online_Flag'Address, 1);
      Send_Event;

      loop
         declare
            Prev : constant Unsigned_64 :=
              NakedCore.Arch.AArch64.IO.Atomic_Fetch_Add_64
                (Cores (C).Loop_Ticks'Address, 1);
            pragma Unreferenced (Prev);
         begin
            if Worker_Fn /= null then
               Worker_Fn (C);
            end if;
         end;
         CPU_Yield;
      end loop;
   end AP_Entry_C;

   procedure Start_Application_Processors
     (Max_Cores_To_Boot : Core_Count;
      Online_Count      : out Core_Count)
   is
      BSP_MPID   : constant Unsigned_64 := Cores (0).MPIDR;
      Entry_Phys : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (AP_PSCI_Entry_Sym'Address));
      Next_Core  : Natural := 1;
      Lim        : constant Natural := Natural (Max_Cores_To_Boot);
   begin
      if Info.Online_Cores > 1 or else Lim <= 1 or else Discovered_CPUs <= 1 then
         Online_Count := Info.Online_Cores;
         return;
      end if;

      for Idx in 0 .. Discovered_CPUs - 1 loop
         exit when Next_Core >= Lim;
         declare
            Target_MPID : constant Unsigned_64 := Discovered_MPIDRs (Core_ID (Idx));
         begin
            if Target_MPID /= BSP_MPID then
               declare
                  C   : constant Core_ID := Core_ID (Next_Core);
                  Ret : Integer_64;
               begin
                  Ret := PSCI_Call
                    (Use_SMC => PSCI_Use_SMC,
                     Func_ID => PSCI_Fn_CPU_On_64,
                     Arg1    => Target_MPID,
                     Arg2    => Entry_Phys,
                     Arg3    => Unsigned_64 (C));

                  --  PSCI_SUCCESS = 0, PSCI_ALREADY_ON = -4
                  if Ret = 0 then
                     for Wait_Ms in 1 .. 300 loop
                        pragma Unreferenced (Wait_Ms);
                        exit when Core_Is_Online (C);
                        Delay_Microseconds (1_000);
                     end loop;
                     if Core_Is_Online (C) then
                        Next_Core := Next_Core + 1;
                     end if;
                  end if;
               end;
            end if;
         end;
      end loop;

      Info.Online_Cores := Next_Core;
      Online_Count      := Next_Core;
   end Start_Application_Processors;

   procedure Send_Wakeup_IPI (Target_Core : Core_ID) is
      HW_ID : constant Natural := Natural (Cores (Target_Core).HW_ID_Low);
      SGIR  : Unsigned_32;
   begin
      if not Core_Is_Online (Target_Core) then
         return;
      end if;

      if HW_ID < 8 then
         --  TargetListFilter=0b00, CPUTargetList=(1 << HW_ID), SGI ID = 1
         SGIR := Shift_Left (1, 16 + HW_ID) or 1;
      else
         --  TargetListFilter=0b01 (all other CPUs), SGI ID = 1
         SGIR := Shift_Left (1, 24) or 1;
      end if;
      DSB_ISH;
      MMIO_Write_32 (GICD_Base + 16#F00#, SGIR);
      DSB_ISH;
   end Send_Wakeup_IPI;

   function Total_IPIs_Received return Word_64 is
   begin
      return NakedCore.Arch.AArch64.IO.Atomic_Load_64 (IPI_Count'Address);
   end Total_IPIs_Received;

   procedure Full_Memory_Barrier is
   begin
      DMB_ISH;
   end Full_Memory_Barrier;

   procedure CPU_Pause is
   begin
      CPU_Yield;
   end CPU_Pause;

   function Atomic_Load_64 (Target : System.Address) return Word_64 is
   begin
      return NakedCore.Arch.AArch64.IO.Atomic_Load_64 (Target);
   end Atomic_Load_64;

   function Atomic_Fetch_Add_64
     (Target  : System.Address;
      Delta_V : Word_64) return Word_64
   is
   begin
      return NakedCore.Arch.AArch64.IO.Atomic_Fetch_Add_64 (Target, Delta_V);
   end Atomic_Fetch_Add_64;

   function Spin_Try_Lock (Lock_Byte_Addr : System.Address) return Boolean is
   begin
      return NakedCore.Arch.AArch64.IO.Spin_Try_Lock (Lock_Byte_Addr);
   end Spin_Try_Lock;

   procedure Spin_Lock (Lock_Byte_Addr : System.Address) is
   begin
      NakedCore.Arch.AArch64.IO.Spin_Lock (Lock_Byte_Addr);
   end Spin_Lock;

   procedure Spin_Unlock (Lock_Byte_Addr : System.Address) is
   begin
      NakedCore.Arch.AArch64.IO.Spin_Unlock (Lock_Byte_Addr);
   end Spin_Unlock;

   procedure Panic_And_Halt (Message : String) is
      package S renames NakedCore.Drivers.Serial;
   begin
      S.New_Line;
      S.Put_String ("[NAKEDCORE-PANIC] ");
      if Message'Length <= 4096 then
         S.Put_Line (Message);
      else
         S.Put_Line ("Panic invoked.");
      end if;
      declare
         Dummy : constant Integer_64 :=
           PSCI_Call (PSCI_Use_SMC, PSCI_Fn_System_Off);
         pragma Unreferenced (Dummy);
      begin
         Halt_Forever;
      end;
   end Panic_And_Halt;

   procedure Clean_Shutdown (Exit_Success : Boolean) is
      pragma Unreferenced (Exit_Success);
      Dummy : Integer_64;
   begin
      Dummy := PSCI_Call (PSCI_Use_SMC, PSCI_Fn_System_Off);
      pragma Unreferenced (Dummy);
      Halt_Forever;
   end Clean_Shutdown;

end NakedCore.Arch.Active_Platform;
