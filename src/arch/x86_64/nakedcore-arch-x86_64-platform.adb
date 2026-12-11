pragma SPARK_Mode (Off);

with System;
with System.Storage_Elements;  use System.Storage_Elements;
with NakedCore.Arch.X86_64.IO; use NakedCore.Arch.X86_64.IO;
with NakedCore.Drivers.Serial;

package body NakedCore.Arch.X86_64.Platform is

   --  Symbols exported by linker/x86_64.ld and src/arch/x86_64/boot_entry.S
   Kernel_Phys_Start_Sym : Unsigned_8
     with Import, Convention => C, External_Name => "__kernel_phys_start";
   Kernel_Phys_End_Sym : Unsigned_8
     with Import, Convention => C, External_Name => "__kernel_phys_end";

   NC_Boot_Magic : Unsigned_64
     with Import, Convention => C, External_Name => "nc_boot_magic";
   NC_Boot_Info_Addr : Unsigned_64
     with Import, Convention => C, External_Name => "nc_boot_info_addr";
   NC_Boot_PML4_Phys : Unsigned_64
     with Import, Convention => C, External_Name => "nc_boot_pml4_phys";
   NC_LAPIC_MMIO_Base : Unsigned_64
     with Import, Convention => C, External_Name => "nc_lapic_mmio_base";
   NC_LAPIC_Timer_Ticks : Unsigned_64
     with Import, Convention => C, External_Name => "nc_lapic_timer_ticks";
   NC_IPI_Received_Count : Unsigned_64
     with Import, Convention => C, External_Name => "nc_ipi_received_count";
   NC_HW_NX_Enabled : Unsigned_32
     with Import, Convention => C, External_Name => "nc_hw_nx_enabled";

   AP_Trampoline_Start : Unsigned_8
     with Import, Convention => C, External_Name => "ap_trampoline_start";
   AP_Trampoline_End : Unsigned_8
     with Import, Convention => C, External_Name => "ap_trampoline_end";
   AP_Stacks_Base : Unsigned_8
     with Import, Convention => C, External_Name => "ap_stacks_base";

   type ISR_Addr_Table is array (0 .. 31) of Unsigned_64;
   Exception_ISRs : ISR_Addr_Table
     with Import, Convention => C, External_Name => "nc_exception_isr_table";

   ISR_LAPIC_Timer : Unsigned_8
     with Import, Convention => C, External_Name => "isr_lapic_timer";
   ISR_IPI_Wakeup : Unsigned_8
     with Import, Convention => C, External_Name => "isr_ipi_wakeup";
   ISR_Spurious_APIC : Unsigned_8
     with Import, Convention => C, External_Name => "isr_spurious_apic";

   Boot_PML4_Sym : Unsigned_8
     with Import, Convention => C, External_Name => "boot_pml4";
   Extra_PT_Pool_Sym : Unsigned_8
     with Import, Convention => C, External_Name => "extra_pt_pool";

   procedure Lock_Trampoline_Asm
     with Import, Convention => C, External_Name => "nc_lock_trampoline_ro_nx";

   ---------------------------------------------------------------------------
   --  Module State                                                         --
   ---------------------------------------------------------------------------
   Caps              : Platform_Capabilities;
   Boot_TSC          : Unsigned_64 := 0;
   Trampoline_Locked : Boolean     := False;
   Extra_PT_Used     : Natural     := 0;
   Max_Extra_PTs     : constant    := 16;

   --  Local APIC Offsets
   LAPIC_Reg_ID       : constant Unsigned_64 := 16#0020#;
   LAPIC_Reg_SVR      : constant Unsigned_64 := 16#00F0#;
   LAPIC_Reg_ESR      : constant Unsigned_64 := 16#0280#;
   LAPIC_Reg_ICR_Low  : constant Unsigned_64 := 16#0300#;
   LAPIC_Reg_ICR_Hi   : constant Unsigned_64 := 16#0310#;
   LAPIC_Reg_LVT_Tmr  : constant Unsigned_64 := 16#0320#;
   LAPIC_Reg_Tmr_Init : constant Unsigned_64 := 16#0380#;
   LAPIC_Reg_Tmr_Div  : constant Unsigned_64 := 16#03E0#;

   --  AP Trampoline Mailbox Addresses
   AP_Tramp_Phys   : constant Unsigned_64 := 16#0000_8000#;
   AP_Mbox_CR3     : constant Unsigned_64 := 16#0000_7F00#;
   AP_Mbox_RSP     : constant Unsigned_64 := 16#0000_7F08#;
   AP_Mbox_Core_ID : constant Unsigned_64 := 16#0000_7F10#;
   AP_Mbox_Ready   : constant Unsigned_64 := 16#0000_7F18#;
   AP_Mbox_Entry   : constant Unsigned_64 := 16#0000_7F20#;

   type Per_Core_HW_Record is record
      Online_Flag : aliased Unsigned_64 := 0;
      Loop_Ticks  : aliased Unsigned_64 := 0;
      HW_LAPIC_ID : Byte                := 0;
      NUMA_Node   : Natural             := 0;
      Pad         : Byte_Array (1 .. 39) := (others => 0);
   end record with Alignment => 64;

   Core_Table        : array (Core_ID) of Per_Core_HW_Record;
   Discovered_LAPICs : array (Core_ID) of Byte := (others => 0);
   Discovered_Count  : Natural := 0;
   LAPIC_To_NUMA     : array (Byte) of Natural := (others => 0);
   Worker_Callback   : AP_Worker_Procedure := null;

   ---------------------------------------------------------------------------
   --  IDT Setup & Exception Reporting                                      --
   ---------------------------------------------------------------------------
   type IDT_Entry is record
      Offset_Low  : Unsigned_16 := 0;
      Selector    : Unsigned_16 := 0;
      IST         : Unsigned_8  := 0;
      Type_Attr   : Unsigned_8  := 0;
      Offset_Mid  : Unsigned_16 := 0;
      Offset_High : Unsigned_32 := 0;
      Zero_Res    : Unsigned_32 := 0;
   end record with Pack, Size => 128;

   type IDT_Array is array (0 .. 255) of IDT_Entry with Alignment => 16;

   type IDTR_Descriptor is record
      Limit : Unsigned_16;
      Base  : Unsigned_64;
   end record with Pack, Size => 80;

   Kernel_IDT  : IDT_Array;
   Kernel_IDTR : IDTR_Descriptor;

   procedure Set_IDT_Gate (Vec : Natural; Handler_Addr : Unsigned_64) is
   begin
      Kernel_IDT (Vec) :=
        (Offset_Low  => Unsigned_16 (Handler_Addr and 16#FFFF#),
         Selector    => 16#0008#,
         IST         => 0,
         Type_Attr   => 16#8E#,
         Offset_Mid  => Unsigned_16 (Shift_Right (Handler_Addr, 16) and 16#FFFF#),
         Offset_High => Unsigned_32 (Shift_Right (Handler_Addr, 32) and 16#FFFF_FFFF#),
         Zero_Res    => 0);
   end Set_IDT_Gate;

   procedure Init_IDT is
      Default_Exc : constant Unsigned_64 := Exception_ISRs (13);
      Tmr_Addr    : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (ISR_LAPIC_Timer'Address));
      IPI_Addr    : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (ISR_IPI_Wakeup'Address));
      Spur_Addr   : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (ISR_Spurious_APIC'Address));
   begin
      for V in 0 .. 31 loop
         Set_IDT_Gate (V, Exception_ISRs (V));
      end loop;
      for V in 32 .. 254 loop
         Set_IDT_Gate (V, Default_Exc);
      end loop;
      Set_IDT_Gate (239, Tmr_Addr);
      Set_IDT_Gate (240, IPI_Addr);
      Set_IDT_Gate (255, Spur_Addr);

      Kernel_IDTR :=
        (Limit => Unsigned_16 (256 * 16 - 1),
         Base  => Unsigned_64 (To_Integer (Kernel_IDT'Address)));
      Load_IDTR (Kernel_IDTR'Address);
   end Init_IDT;

   function Exception_Mnemonic (Vector : Unsigned_64) return String is
   begin
      case Vector is
         when 0  => return "#DE Divide Error";
         when 1  => return "#DB Debug";
         when 2  => return "NMI";
         when 3  => return "#BP Breakpoint";
         when 4  => return "#OF Overflow";
         when 5  => return "#BR Bound Range";
         when 6  => return "#UD Invalid Opcode";
         when 7  => return "#NM Device Not Available";
         when 8  => return "#DF Double Fault";
         when 10 => return "#TS Invalid TSS";
         when 11 => return "#NP Segment Not Present";
         when 12 => return "#SS Stack-Segment Fault";
         when 13 => return "#GP General Protection";
         when 14 => return "#PF Page Fault";
         when 16 => return "#MF x87 FPU Error";
         when 17 => return "#AC Alignment Check";
         when 18 => return "#MC Machine Check";
         when 19 => return "#XM SIMD FP Exception";
         when others => return "CPU Exception";
      end case;
   end Exception_Mnemonic;

   procedure Exception_Report
     (Vector     : Unsigned_64;
      Error_Code : Unsigned_64;
      RIP        : Unsigned_64;
      RSP        : Unsigned_64;
      CR2        : Unsigned_64)
   is
      package S renames NakedCore.Drivers.Serial;
   begin
      S.New_Line;
      S.Put_String ("[NAKEDCORE-EXCEPTION] ");
      S.Put_String (Exception_Mnemonic (Vector));
      S.Put_String (" Vec=");
      S.Put_U64 (Vector);
      S.Put_String (" Err=");
      S.Put_Hex_64 (Error_Code);
      S.Put_String (" RIP=");
      S.Put_Hex_64 (RIP);
      S.Put_String (" RSP=");
      S.Put_Hex_64 (RSP);
      S.Put_String (" CR2=");
      S.Put_Hex_64 (CR2);
      S.New_Line;
      QEMU_Debug_Exit (3);
      Halt_Forever;
   end Exception_Report;

   ---------------------------------------------------------------------------
   --  Dynamic 2 MiB Page Table Mapper (for >3 GiB RAM & >4 GiB 64-bit BARs) --
   ---------------------------------------------------------------------------
   function Alloc_Extra_PT_Phys return Unsigned_64 is
      Pool_Base : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (Extra_PT_Pool_Sym'Address));
      Phys      : Unsigned_64;
   begin
      if Extra_PT_Used >= Max_Extra_PTs then
         return 0;
      end if;
      Phys := Pool_Base + Unsigned_64 (Extra_PT_Used) * 4096;
      Extra_PT_Used := Extra_PT_Used + 1;
      for Off in 0 .. 511 loop
         Mem_Write_64 (Phys + Unsigned_64 (Off * 8), 0);
      end loop;
      return Phys;
   end Alloc_Extra_PT_Phys;

   procedure Ensure_Physical_Mapped
     (Phys_Base  : Phys_Addr;
      Size_Bytes : Word_64;
      Is_MMIO    : Boolean;
      Success    : out Boolean)
   is
      Two_MiB    : constant Unsigned_64 := 16#0020_0000#;
      Addr_Mask  : constant Unsigned_64 := 16#000F_FFFF_FFFF_F000#;
      NX_Mask    : constant Unsigned_64 :=
        (if NC_HW_NX_Enabled /= 0 then Shift_Left (Unsigned_64 (1), 63) else 0);
      PDE_Flags  : constant Unsigned_64 :=
        (if Is_MMIO then 16#9B# else 16#83#) or NX_Mask;
      Start_2M   : constant Unsigned_64 :=
        (Phys_Base / Two_MiB) * Two_MiB;
      End_Byte   : constant Unsigned_64 :=
        (if Size_Bytes > 0 then Phys_Base + Size_Bytes - 1 else Phys_Base);
      End_2M     : constant Unsigned_64 :=
        (End_Byte / Two_MiB) * Two_MiB;
      PML4_Phys  : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (Boot_PML4_Sym'Address));
      Cur        : Unsigned_64 := Start_2M;
   begin
      Success := False;
      if Phys_Base < 16#0100_0000# and then Is_MMIO then
         --  Never remap low 16 MiB kernel W^X region as MMIO
         return;
      end if;

      loop
         --  Leave first 16 MiB fine-grained 4 KiB W^X tables intact
         if Cur >= 16#0100_0000# then
            declare
               PML4_Idx  : constant Unsigned_64 := Shift_Right (Cur, 39) and 16#1FF#;
               PDPT_Idx  : constant Unsigned_64 := Shift_Right (Cur, 30) and 16#1FF#;
               PD_Idx    : constant Unsigned_64 := Shift_Right (Cur, 21) and 16#1FF#;
               PML4_Ent  : constant Unsigned_64 :=
                 Mem_Read_64 (PML4_Phys + PML4_Idx * 8);
               PDPT_Phys : Unsigned_64;
               PDPT_Ent  : Unsigned_64;
               PD_Phys   : Unsigned_64;
            begin
               if (PML4_Ent and 1) = 0 then
                  PDPT_Phys := Alloc_Extra_PT_Phys;
                  if PDPT_Phys = 0 then
                     return;
                  end if;
                  Mem_Write_64 (PML4_Phys + PML4_Idx * 8, PDPT_Phys or 16#03#);
               else
                  PDPT_Phys := PML4_Ent and Addr_Mask;
               end if;

               PDPT_Ent := Mem_Read_64 (PDPT_Phys + PDPT_Idx * 8);
               if (PDPT_Ent and 1) = 0 then
                  PD_Phys := Alloc_Extra_PT_Phys;
                  if PD_Phys = 0 then
                     return;
                  end if;
                  Mem_Write_64 (PDPT_Phys + PDPT_Idx * 8, PD_Phys or 16#03#);
               else
                  PD_Phys := PDPT_Ent and Addr_Mask;
               end if;

               Mem_Write_64 (PD_Phys + PD_Idx * 8, Cur or PDE_Flags);
               Invalidate_Page (Cur);
            end;
         end if;

         exit when Cur >= End_2M;
         Cur := Cur + Two_MiB;
      end loop;

      Memory_Fence;
      Success := True;
   end Ensure_Physical_Mapped;

   ---------------------------------------------------------------------------
   --  Monotonic TSC Calibration (CPUID 0x15/0x16 + 8254 PIT Channel 2)     --
   ---------------------------------------------------------------------------
   procedure Calibrate_TSC is
      Max_Leaf, EAX, EBX, ECX, EDX : Unsigned_32;
      Calibrated_Hz : Unsigned_64 := 0;
   begin
      CPUID (0, 0, Max_Leaf, EBX, ECX, EDX);

      if Max_Leaf >= 16#15# then
         CPUID (16#15#, 0, EAX, EBX, ECX, EDX);
         if EAX /= 0 and then EBX /= 0 and then ECX /= 0 then
            Calibrated_Hz :=
              (Unsigned_64 (ECX) * Unsigned_64 (EBX)) / Unsigned_64 (EAX);
         end if;
      end if;

      if Calibrated_Hz = 0 and then Max_Leaf >= 16#16# then
         CPUID (16#16#, 0, EAX, EBX, ECX, EDX);
         if (EAX and 16#FFFF#) /= 0 then
            Calibrated_Hz := Unsigned_64 (EAX and 16#FFFF#) * 1_000_000;
         end if;
      end if;

      --  Hardware calibration via 8254 PIT Channel 2 (10.000 ms = 11,932 ticks)
      if Calibrated_Hz = 0 then
         declare
            Port_61_Orig : constant Unsigned_8  := In_8 (16#0061#);
            PIT_Count    : constant Unsigned_16 := 11_932;
            T0, T1       : Unsigned_64;
            Done         : Boolean := False;
         begin
            --  Disable speaker (bit 1 = 0), gate low initially (bit 0 = 0)
            Out_8 (16#0061#, Port_61_Orig and 16#FC#);
            --  Channel 2, lobyte/hibyte, Mode 0 (terminal count), binary
            Out_8 (16#0043#, 16#B0#);
            Out_8 (16#0042#, Unsigned_8 (PIT_Count and 16#FF#));
            Out_8 (16#0042#, Unsigned_8 (Shift_Right (PIT_Count, 8) and 16#FF#));

            --  Raise Gate2 (bit 0 = 1) to start countdown
            Out_8 (16#0061#, (Port_61_Orig and 16#FC#) or 16#01#);
            T0 := Read_TSC;

            for Spin in 1 .. 5_000_000 loop
               pragma Unreferenced (Spin);
               if (In_8 (16#0061#) and 16#20#) /= 0 then
                  Done := True;
                  exit;
               end if;
            end loop;
            T1 := Read_TSC;

            Out_8 (16#0061#, Port_61_Orig and 16#FC#);

            if Done and then T1 > T0 then
               Calibrated_Hz := (T1 - T0) * 100;
            end if;
         end;
      end if;

      if Calibrated_Hz < 100_000_000 or else Calibrated_Hz > 12_000_000_000 then
         Calibrated_Hz := 2_000_000_000;
      end if;

      Caps.TSC_Hz := Calibrated_Hz;
      Boot_TSC    := Read_TSC;
   end Calibrate_TSC;

   function Clock_Ticks return Word_64 is
   begin
      return Read_TSC;
   end Clock_Ticks;

   function TSC_Frequency_Hz return Word_64 is
   begin
      return Caps.TSC_Hz;
   end TSC_Frequency_Hz;

   function Clock_Nanoseconds return Word_64 is
      Now     : constant Unsigned_64 := Read_TSC;
      Elapsed : constant Unsigned_64 :=
        (if Now >= Boot_TSC then Now - Boot_TSC else 0);
      Hz      : constant Unsigned_64 :=
        (if Caps.TSC_Hz >= 1_000_000 then Caps.TSC_Hz else 2_000_000_000);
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
         CPU_Pause;
      end loop;
   end Delay_Microseconds;

   ---------------------------------------------------------------------------
   --  Local APIC & ACPI Discovery                                          --
   ---------------------------------------------------------------------------
   function Read_HW_LAPIC_ID return Byte is
      Raw : constant Unsigned_32 :=
        MMIO_Read_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ID);
   begin
      return Byte (Shift_Right (Raw, 24) and 16#FF#);
   end Read_HW_LAPIC_ID;

   procedure Enable_Local_APIC is
      SVR : Unsigned_32;
   begin
      SVR := MMIO_Read_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_SVR);
      MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_SVR, SVR or 16#01FF#);
   end Enable_Local_APIC;

   function Match_Sig_4 (Phys : Unsigned_64; Sig : String) return Boolean is
   begin
      return Mem_Read_8 (Phys + 0) = Character'Pos (Sig (Sig'First + 0))
        and then Mem_Read_8 (Phys + 1) = Character'Pos (Sig (Sig'First + 1))
        and then Mem_Read_8 (Phys + 2) = Character'Pos (Sig (Sig'First + 2))
        and then Mem_Read_8 (Phys + 3) = Character'Pos (Sig (Sig'First + 3));
   end Match_Sig_4;

   function Match_RSDP (Phys : Unsigned_64) return Boolean is
   begin
      return Match_Sig_4 (Phys, "RSD ")
        and then Match_Sig_4 (Phys + 4, "PTR ");
   end Match_RSDP;

   procedure Parse_MADT (MADT_Phys : Unsigned_64) is
      Total_Len : constant Unsigned_32 := Mem_Read_32 (MADT_Phys + 4);
      LAPIC_Adr : constant Unsigned_32 := Mem_Read_32 (MADT_Phys + 36);
      Offset    : Unsigned_64 := 44;
      Map_OK    : Boolean;
   begin
      if LAPIC_Adr /= 0 then
         NC_LAPIC_MMIO_Base   := Unsigned_64 (LAPIC_Adr);
         Caps.LAPIC_Phys_Base := NC_LAPIC_MMIO_Base;
         Ensure_Physical_Mapped (NC_LAPIC_MMIO_Base, 4096, True, Map_OK);
      end if;

      while Offset + 2 <= Unsigned_64 (Total_Len) loop
         declare
            Entry_Type : constant Unsigned_8 := Mem_Read_8 (MADT_Phys + Offset);
            Entry_Len  : constant Unsigned_8 := Mem_Read_8 (MADT_Phys + Offset + 1);
         begin
            exit when Entry_Len < 2;
            if Entry_Type = 0 and then Entry_Len >= 8 then
               declare
                  APIC_ID : constant Byte        := Mem_Read_8 (MADT_Phys + Offset + 3);
                  Flags   : constant Unsigned_32 := Mem_Read_32 (MADT_Phys + Offset + 4);
               begin
                  if (Flags and 16#03#) /= 0
                    and then Discovered_Count < Max_Supported_Cores
                  then
                     Discovered_LAPICs (Core_ID (Discovered_Count)) := APIC_ID;
                     Discovered_Count := Discovered_Count + 1;
                  end if;
               end;
            end if;
            Offset := Offset + Unsigned_64 (Entry_Len);
         end;
      end loop;

      if Discovered_Count >= 1 then
         Caps.Detected_Cores := Discovered_Count;
      end if;
   end Parse_MADT;

   procedure Parse_SRAT (SRAT_Phys : Unsigned_64) is
      Total_Len  : constant Unsigned_32 := Mem_Read_32 (SRAT_Phys + 4);
      Offset     : Unsigned_64 := 48;
      Max_Domain : Natural := 0;
      Found_Dom  : Boolean := False;
   begin
      if Total_Len < 48 or else Total_Len > 32_768 then
         return;
      end if;

      while Offset + 2 <= Unsigned_64 (Total_Len) loop
         declare
            Sub_Type : constant Unsigned_8 := Mem_Read_8 (SRAT_Phys + Offset);
            Sub_Len  : constant Unsigned_8 := Mem_Read_8 (SRAT_Phys + Offset + 1);
         begin
            exit when Sub_Len < 2
              or else Offset + Unsigned_64 (Sub_Len) > Unsigned_64 (Total_Len);

            if Sub_Type = 0 and then Sub_Len >= 16 then
               declare
                  Prox_Lo : constant Unsigned_8  := Mem_Read_8 (SRAT_Phys + Offset + 2);
                  APIC_ID : constant Byte        := Mem_Read_8 (SRAT_Phys + Offset + 3);
                  Flags   : constant Unsigned_32 := Mem_Read_32 (SRAT_Phys + Offset + 4);
                  Dom     : constant Natural     := Natural (Prox_Lo and 16#0F#);
               begin
                  if (Flags and 16#01#) /= 0 then
                     LAPIC_To_NUMA (APIC_ID) := Dom;
                     Found_Dom := True;
                     if Dom > Max_Domain then
                        Max_Domain := Dom;
                     end if;
                  end if;
               end;
            elsif Sub_Type = 1 and then Sub_Len >= 40 then
               declare
                  Dom   : constant Natural :=
                    Natural (Mem_Read_32 (SRAT_Phys + Offset + 2) and 16#0F#);
                  Flags : constant Unsigned_32 := Mem_Read_32 (SRAT_Phys + Offset + 28);
               begin
                  if (Flags and 16#01#) /= 0 then
                     Found_Dom := True;
                     if Dom > Max_Domain then
                        Max_Domain := Dom;
                     end if;
                  end if;
               end;
            end if;

            Offset := Offset + Unsigned_64 (Sub_Len);
         end;
      end loop;

      if Found_Dom then
         Caps.NUMA_Nodes := Max_Domain + 1;
      end if;
   end Parse_SRAT;

   procedure Parse_DMAR (DMAR_Phys : Unsigned_64) is
      Total_Len : constant Unsigned_32 := Mem_Read_32 (DMAR_Phys + 4);
      Offset    : Unsigned_64 := 48;
      Map_OK    : Boolean;
   begin
      if Total_Len < 48 or else Total_Len > 32_768 then
         return;
      end if;

      while Offset + 4 <= Unsigned_64 (Total_Len) loop
         declare
            R_Type : constant Unsigned_16 := Mem_Read_16 (DMAR_Phys + Offset);
            R_Len  : constant Unsigned_16 := Mem_Read_16 (DMAR_Phys + Offset + 2);
         begin
            exit when R_Len < 4
              or else Offset + Unsigned_64 (R_Len) > Unsigned_64 (Total_Len);
            if R_Type = 0 and then R_Len >= 16 then
               declare
                  Reg_Base : constant Unsigned_64 := Mem_Read_64 (DMAR_Phys + Offset + 8);
               begin
                  if Reg_Base /= 0 then
                     Ensure_Physical_Mapped (Reg_Base, 4096, True, Map_OK);
                     if Map_OK then
                        Caps.Has_IOMMU       := True;
                        Caps.IOMMU_Phys_Base := Reg_Base;
                        --  Quiesce any pre-boot UEFI VT-d translation (GSTS.TES)
                        declare
                           GSTS : constant Unsigned_32 := MMIO_Read_32 (Reg_Base + 16#1C#);
                        begin
                           if (GSTS and 16#8000_0000#) /= 0 then
                              MMIO_Write_32 (Reg_Base + 16#18#, GSTS and 16#16FF_FFFF#);
                              for Spin in 1 .. 10_000 loop
                                 pragma Unreferenced (Spin);
                                 exit when
                                   (MMIO_Read_32 (Reg_Base + 16#1C#) and 16#8000_0000#) = 0;
                                 CPU_Pause;
                              end loop;
                           end if;
                        end;
                     end if;
                     return;
                  end if;
               end;
            end if;
            Offset := Offset + Unsigned_64 (R_Len);
         end;
      end loop;
   end Parse_DMAR;

   procedure Parse_ACPI_From_RSDP (RSDP_Phys : Unsigned_64) is
      Rev       : constant Unsigned_8  := Mem_Read_8 (RSDP_Phys + 15);
      RSDT_Phys : constant Unsigned_32 := Mem_Read_32 (RSDP_Phys + 16);
      RSDT_Len  : Unsigned_32;
      Entries   : Natural;
   begin
      LAPIC_To_NUMA := (others => 0);

      if Rev >= 2 then
         declare
            XSDT_Phys : constant Unsigned_64 := Mem_Read_64 (RSDP_Phys + 24);
            XSDT_Len  : Unsigned_32;
         begin
            if XSDT_Phys /= 0 and then Match_Sig_4 (XSDT_Phys, "XSDT") then
               XSDT_Len := Mem_Read_32 (XSDT_Phys + 4);
               if XSDT_Len >= 36 and then XSDT_Len <= 16_384 then
                  Entries := Natural ((XSDT_Len - 36) / 8);
                  for I in 0 .. Entries - 1 loop
                     declare
                        Tbl_Phys : constant Unsigned_64 :=
                          Mem_Read_64 (XSDT_Phys + 36 + Unsigned_64 (I * 8));
                     begin
                        if Tbl_Phys /= 0 then
                           if Match_Sig_4 (Tbl_Phys, "APIC") then
                              Parse_MADT (Tbl_Phys);
                           elsif Match_Sig_4 (Tbl_Phys, "SRAT") then
                              Parse_SRAT (Tbl_Phys);
                           elsif Match_Sig_4 (Tbl_Phys, "DMAR") then
                              Parse_DMAR (Tbl_Phys);
                           end if;
                        end if;
                     end;
                  end loop;
                  return;
               end if;
            end if;
         end;
      end if;

      if RSDT_Phys = 0 or else not Match_Sig_4 (Unsigned_64 (RSDT_Phys), "RSDT") then
         return;
      end if;

      RSDT_Len := Mem_Read_32 (Unsigned_64 (RSDT_Phys) + 4);
      if RSDT_Len < 36 or else RSDT_Len > 16_384 then
         return;
      end if;

      Entries := Natural ((RSDT_Len - 36) / 4);
      for I in 0 .. Entries - 1 loop
         declare
            Tbl_Phys : constant Unsigned_64 :=
              Unsigned_64 (Mem_Read_32 (Unsigned_64 (RSDT_Phys) + 36 + Unsigned_64 (I * 4)));
         begin
            if Tbl_Phys /= 0 then
               if Match_Sig_4 (Tbl_Phys, "APIC") then
                  Parse_MADT (Tbl_Phys);
               elsif Match_Sig_4 (Tbl_Phys, "SRAT") then
                  Parse_SRAT (Tbl_Phys);
               elsif Match_Sig_4 (Tbl_Phys, "DMAR") then
                  Parse_DMAR (Tbl_Phys);
               end if;
            end if;
         end;
      end loop;
   end Parse_ACPI_From_RSDP;

   procedure Add_Memory_Region
     (Base      : Phys_Addr;
      Length    : Word_64;
      Is_Usable : Boolean)
   is
   begin
      if Length = 0 then
         return;
      end if;
      if Caps.Region_Count < Max_Memory_Regions then
         Caps.Region_Count := Caps.Region_Count + 1;
         Caps.Regions (Caps.Region_Count) :=
           (Base      => Base,
            Length    => Length,
            Is_Usable => Is_Usable);
      end if;
      if Is_Usable then
         Caps.Usable_RAM_Bytes := Caps.Usable_RAM_Bytes + Length;
      end if;
   end Add_Memory_Region;

   procedure Discover_Boot_Memory_And_ACPI is
      RSDP_Found : Boolean := False;
   begin
      if NC_Boot_Magic = 16#36D7_6289# and then NC_Boot_Info_Addr /= 0 then
         Caps.Boot_Protocol := Boot_Multiboot2;
         declare
            Base      : constant Unsigned_64 := NC_Boot_Info_Addr;
            Total_Sz  : constant Unsigned_32 := Mem_Read_32 (Base);
            Tag_Off   : Unsigned_64 := 8;
         begin
            while Tag_Off + 8 <= Unsigned_64 (Total_Sz) loop
               declare
                  Tag_Type : constant Unsigned_32 := Mem_Read_32 (Base + Tag_Off);
                  Tag_Size : constant Unsigned_32 := Mem_Read_32 (Base + Tag_Off + 4);
               begin
                  exit when Tag_Type = 0 or else Tag_Size < 8;

                  --  Tag 6: E820 Physical Memory Map
                  if Tag_Type = 6 and then Tag_Size >= 16 then
                     declare
                        Entry_Sz : constant Unsigned_32 := Mem_Read_32 (Base + Tag_Off + 8);
                        M_Off    : Unsigned_64 := 16;
                     begin
                        if Entry_Sz >= 24 then
                           while M_Off + Unsigned_64 (Entry_Sz) <= Unsigned_64 (Tag_Size) loop
                              declare
                                 R_Base : constant Unsigned_64 :=
                                   Mem_Read_64 (Base + Tag_Off + M_Off);
                                 R_Len  : constant Unsigned_64 :=
                                   Mem_Read_64 (Base + Tag_Off + M_Off + 8);
                                 R_Type : constant Unsigned_32 :=
                                   Mem_Read_32 (Base + Tag_Off + M_Off + 16);
                              begin
                                 Add_Memory_Region (R_Base, R_Len, R_Type = 1);
                              end;
                              M_Off := M_Off + Unsigned_64 (Entry_Sz);
                           end loop;
                        end if;
                     end;

                  --  Tag 14 / 15: Embedded ACPI RSDP
                  elsif (Tag_Type = 14 or else Tag_Type = 15) and then not RSDP_Found then
                     if Match_RSDP (Base + Tag_Off + 8) then
                        Parse_ACPI_From_RSDP (Base + Tag_Off + 8);
                        RSDP_Found := True;
                     end if;
                  end if;

                  Tag_Off := Tag_Off + ((Unsigned_64 (Tag_Size) + 7) and not 7);
               end;
            end loop;
         end;

      elsif NC_Boot_Magic = 16#336E_C578# and then NC_Boot_Info_Addr /= 0 then
         --  x86 PVH Direct Boot (hvm_start_info)
         Caps.Boot_Protocol := Boot_PVH;
         declare
            Info_Base   : constant Unsigned_64 := NC_Boot_Info_Addr;
            PVH_Ver     : constant Unsigned_32 := Mem_Read_32 (Info_Base + 4);
            RSDP_Phys   : constant Unsigned_64 := Mem_Read_64 (Info_Base + 16#20#);
         begin
            if PVH_Ver >= 1 then
               declare
                  MMap_Phys    : constant Unsigned_64 := Mem_Read_64 (Info_Base + 16#28#);
                  MMap_Entries : constant Unsigned_32 := Mem_Read_32 (Info_Base + 16#30#);
               begin
                  if MMap_Phys /= 0 and then MMap_Entries > 0 and then MMap_Entries <= 128 then
                     for I in 0 .. Natural (MMap_Entries) - 1 loop
                        declare
                           Ent_Base : constant Unsigned_64 :=
                             MMap_Phys + Unsigned_64 (I * 24);
                           R_Base   : constant Unsigned_64 := Mem_Read_64 (Ent_Base + 0);
                           R_Len    : constant Unsigned_64 := Mem_Read_64 (Ent_Base + 8);
                           R_Type   : constant Unsigned_32 := Mem_Read_32 (Ent_Base + 16);
                        begin
                           Add_Memory_Region (R_Base, R_Len, R_Type = 1);
                        end;
                     end loop;
                  end if;
               end;
            end if;

            if RSDP_Phys /= 0 and then Match_RSDP (RSDP_Phys) then
               Parse_ACPI_From_RSDP (RSDP_Phys);
               RSDP_Found := True;
            end if;
         end;
      end if;

      --  Fallback CMOS RTC RAM discovery if bootloader omitted memory map
      if Caps.Usable_RAM_Bytes = 0 then
         Out_8 (16#0070#, 16#34#);
         declare
            Lo_64K : constant Unsigned_64 := Unsigned_64 (In_8 (16#0071#));
            Hi_64K : Unsigned_64;
            Above_16M : Unsigned_64;
         begin
            Out_8 (16#0070#, 16#35#);
            Hi_64K := Unsigned_64 (In_8 (16#0071#));
            Above_16M := (Shift_Left (Hi_64K, 8) or Lo_64K) * 65_536;
            Add_Memory_Region (16#0010_0000#, 15 * 1024 * 1024 + Above_16M, True);
         end;
      end if;

      --  Fallback BIOS 0xE0000 .. 0xFFFF0 scan for ACPI RSDP
      if not RSDP_Found then
         declare
            Scan : Unsigned_64 := 16#000E_0000#;
         begin
            while Scan < 16#0010_0000# loop
               if Match_RSDP (Scan) then
                  Parse_ACPI_From_RSDP (Scan);
                  exit;
               end if;
               Scan := Scan + 16;
            end loop;
         end;
      end if;
   end Discover_Boot_Memory_And_ACPI;

   procedure Discover_CPU_Capabilities is
      Max_Std, Max_Ext, EAX, EBX, ECX, EDX : Unsigned_32;
   begin
      CPUID (0, 0, Max_Std, EBX, ECX, EDX);
      for B in 0 .. 3 loop
         Caps.CPU_Vendor (1 + B) :=
           Character'Val (Natural (Shift_Right (EBX, B * 8) and 16#FF#));
         Caps.CPU_Vendor (5 + B) :=
           Character'Val (Natural (Shift_Right (EDX, B * 8) and 16#FF#));
         Caps.CPU_Vendor (9 + B) :=
           Character'Val (Natural (Shift_Right (ECX, B * 8) and 16#FF#));
      end loop;

      if Max_Std >= 1 then
         CPUID (1, 0, EAX, EBX, ECX, EDX);
         Caps.Has_TSC    := (EDX and Shift_Left (1, 4)) /= 0;
         Caps.Has_APIC   := (EDX and Shift_Left (1, 9)) /= 0;
         Caps.Has_SSE2   := (EDX and Shift_Left (1, 26)) /= 0;
         Caps.Has_X2APIC := (ECX and Shift_Left (1, 21)) /= 0;
         Caps.Has_RdRand := (ECX and Shift_Left (1, 30)) /= 0;
      end if;

      Caps.Has_NX := (NC_HW_NX_Enabled /= 0);

      CPUID (16#8000_0000#, 0, Max_Ext, EBX, ECX, EDX);
      if Max_Ext >= 16#8000_0007# then
         CPUID (16#8000_0007#, 0, EAX, EBX, ECX, EDX);
         Caps.Has_Invariant_TSC := (EDX and Shift_Left (1, 8)) /= 0;
      end if;
   end Discover_CPU_Capabilities;

   ---------------------------------------------------------------------------
   --  Platform Initialization                                              --
   ---------------------------------------------------------------------------
   procedure Disable_Legacy_8259_PIC is
   begin
      --  Remap 8259 master/slave PICs to vectors 0x20..0x2F so spurious 8259
      --  requests never collide with CPU architectural exceptions 0x00..0x1F,
      --  then mask all 16 legacy PIC lines in favor of Local APIC.
      Out_8 (16#0020#, 16#11#);
      Out_8 (16#00A0#, 16#11#);
      Out_8 (16#0021#, 16#20#);
      Out_8 (16#00A1#, 16#28#);
      Out_8 (16#0021#, 16#04#);
      Out_8 (16#00A1#, 16#02#);
      Out_8 (16#0021#, 16#01#);
      Out_8 (16#00A1#, 16#01#);
      Out_8 (16#0021#, 16#FF#);
      Out_8 (16#00A1#, 16#FF#);
   end Disable_Legacy_8259_PIC;

   procedure Initialize_Platform is
   begin
      NakedCore.Drivers.Serial.Initialize;
      Disable_Legacy_8259_PIC;
      Init_IDT;

      Caps := (others => <>);
      Caps.Kernel_Phys_Base :=
        Unsigned_64 (To_Integer (Kernel_Phys_Start_Sym'Address));
      Caps.Kernel_Phys_End :=
        Unsigned_64 (To_Integer (Kernel_Phys_End_Sym'Address));
      Discovered_Count := 0;

      Discover_CPU_Capabilities;
      Calibrate_TSC;
      Discover_Boot_Memory_And_ACPI;

      if Caps.Has_APIC then
         Enable_Local_APIC;
         Core_Table (0).HW_LAPIC_ID := Read_HW_LAPIC_ID;
      end if;
      Core_Table (0).Online_Flag := 1;
      Core_Table (0).NUMA_Node   := LAPIC_To_NUMA (Core_Table (0).HW_LAPIC_ID);
      Caps.Online_Cores := 1;
   end Initialize_Platform;

   function Get_Capabilities return Platform_Capabilities is
   begin
      return Caps;
   end Get_Capabilities;

   procedure Lock_Trampoline_WX is
   begin
      if not Trampoline_Locked then
         Lock_Trampoline_Asm;
         Trampoline_Locked := True;
      end if;
   end Lock_Trampoline_WX;

   ---------------------------------------------------------------------------
   --  Multicore SMP Bringup & Per-Core Topology                            --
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

   function Core_LAPIC_ID (Core : Core_ID) return Byte is
   begin
      return Core_Table (Core).HW_LAPIC_ID;
   end Core_LAPIC_ID;

   function Core_NUMA_Domain (Core : Core_ID) return Natural is
   begin
      return Core_Table (Core).NUMA_Node;
   end Core_NUMA_Domain;

   function Core_Is_Online (Core : Core_ID) return Boolean is
   begin
      return Atomic_Load_64 (Core_Table (Core).Online_Flag'Address) /= 0;
   end Core_Is_Online;

   function Core_Loop_Iterations (Core : Core_ID) return Word_64 is
   begin
      return Atomic_Load_64 (Core_Table (Core).Loop_Ticks'Address);
   end Core_Loop_Iterations;

   procedure Set_AP_Worker (Worker : AP_Worker_Procedure) is
   begin
      Worker_Callback := Worker;
      Memory_Fence;
   end Set_AP_Worker;

   procedure AP_Entry_C (Raw_Core : Unsigned_64)
     with Convention => C;

   procedure AP_Entry_C (Raw_Core : Unsigned_64) is
      C : constant Core_ID :=
        Core_ID (Natural (Raw_Core) mod Max_Supported_Cores);
   begin
      Load_IDTR (Kernel_IDTR'Address);
      Enable_Local_APIC;
      Enable_Interrupts;

      Core_Table (C).HW_LAPIC_ID := Read_HW_LAPIC_ID;
      Core_Table (C).NUMA_Node   := LAPIC_To_NUMA (Core_Table (C).HW_LAPIC_ID);
      Atomic_Store_64 (Core_Table (C).Online_Flag'Address, 1);

      loop
         declare
            Prev : constant Unsigned_64 :=
              Atomic_Fetch_Add_64 (Core_Table (C).Loop_Ticks'Address, 1);
            pragma Unreferenced (Prev);
         begin
            if Worker_Callback /= null then
               Worker_Callback (C);
            end if;
         end;
         CPU_Pause;
      end loop;
   end AP_Entry_C;

   procedure Start_Application_Processors
     (Max_Cores_To_Boot : Core_Count;
      Online_Count      : out Core_Count)
   is
      BSP_LAPIC  : constant Byte := Core_Table (0).HW_LAPIC_ID;
      Tramp_Src  : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (AP_Trampoline_Start'Address));
      Tramp_End  : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (AP_Trampoline_End'Address));
      Tramp_Len  : constant Natural := Natural (Tramp_End - Tramp_Src);
      Stack_Base : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (AP_Stacks_Base'Address));
      Entry_Addr : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (AP_Entry_C'Address));
      Next_Core  : Natural := 1;
      Target_Lim : constant Natural := Natural (Max_Cores_To_Boot);
   begin
      if Trampoline_Locked or else Target_Lim <= 1 or else Discovered_Count <= 1 then
         Lock_Trampoline_WX;
         Online_Count := Caps.Online_Cores;
         return;
      end if;

      --  Copy 16-bit -> 64-bit trampoline to 0x8000
      for I in 0 .. Tramp_Len - 1 loop
         Mem_Write_8
           (AP_Tramp_Phys + Unsigned_64 (I),
            Mem_Read_8 (Tramp_Src + Unsigned_64 (I)));
      end loop;
      Memory_Fence;

      for Idx in 0 .. Discovered_Count - 1 loop
         exit when Next_Core >= Target_Lim;
         declare
            Target_APIC : constant Byte := Discovered_LAPICs (Core_ID (Idx));
         begin
            if Target_APIC /= BSP_LAPIC then
               declare
                  C       : constant Core_ID := Core_ID (Next_Core);
                  AP_Top  : constant Unsigned_64 :=
                    Stack_Base + Unsigned_64 (Next_Core) * 32_768;
                  Started : Boolean := False;
               begin
                  Mem_Write_64 (AP_Mbox_CR3,     NC_Boot_PML4_Phys);
                  Mem_Write_64 (AP_Mbox_RSP,     AP_Top);
                  Mem_Write_64 (AP_Mbox_Core_ID, Unsigned_64 (C));
                  Mem_Write_64 (AP_Mbox_Ready,   0);
                  Mem_Write_64 (AP_Mbox_Entry,   Entry_Addr);
                  Memory_Fence;

                  --  1. Send INIT IPI
                  MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ESR, 0);
                  MMIO_Write_32
                    (NC_LAPIC_MMIO_Base + LAPIC_Reg_ICR_Hi,
                     Shift_Left (Unsigned_32 (Target_APIC), 24));
                  MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ICR_Low, 16#0000_4500#);
                  Delay_Microseconds (10_000);

                  --  2. Send SIPI #1 (vector 0x08 -> physical 0x8000)
                  MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ESR, 0);
                  MMIO_Write_32
                    (NC_LAPIC_MMIO_Base + LAPIC_Reg_ICR_Hi,
                     Shift_Left (Unsigned_32 (Target_APIC), 24));
                  MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ICR_Low, 16#0000_4608#);
                  Delay_Microseconds (500);

                  if Mem_Read_64 (AP_Mbox_Ready) = 0 then
                     --  3. Send SIPI #2 per Intel MP specification
                     MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ESR, 0);
                     MMIO_Write_32
                       (NC_LAPIC_MMIO_Base + LAPIC_Reg_ICR_Hi,
                        Shift_Left (Unsigned_32 (Target_APIC), 24));
                     MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ICR_Low, 16#0000_4608#);
                  end if;

                  for Wait_Iter in 1 .. 250 loop
                     pragma Unreferenced (Wait_Iter);
                     if Core_Is_Online (C) then
                        Started := True;
                        exit;
                     end if;
                     Delay_Microseconds (1_000);
                  end loop;

                  if Started then
                     Next_Core := Next_Core + 1;
                  end if;
               end;
            end if;
         end;
      end loop;

      --  Lock trampoline 0x8000 down to Read-Only + NX (zero RWX pages remain!)
      Lock_Trampoline_WX;

      Caps.Online_Cores := Next_Core;
      Online_Count      := Next_Core;
   end Start_Application_Processors;

   procedure Send_Wakeup_IPI (Target_Core : Core_ID) is
      APIC_ID : constant Byte := Core_Table (Target_Core).HW_LAPIC_ID;
   begin
      if not Core_Is_Online (Target_Core) then
         return;
      end if;
      MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ESR, 0);
      MMIO_Write_32
        (NC_LAPIC_MMIO_Base + LAPIC_Reg_ICR_Hi,
         Shift_Left (Unsigned_32 (APIC_ID), 24));
      --  Fixed delivery mode (000), Edge, Assert (bit 14), Vector 240 (0xF0)
      MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_ICR_Low, 16#0000_40F0#);
   end Send_Wakeup_IPI;

   function Total_IPIs_Received return Word_64 is
   begin
      return Atomic_Load_64 (NC_IPI_Received_Count'Address);
   end Total_IPIs_Received;

   procedure Start_LAPIC_Periodic_Timer (Initial_Count : Word_32) is
   begin
      Enable_Interrupts;
      --  Divide by 16 (0x03)
      MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_Tmr_Div, 16#0000_0003#);
      --  Periodic mode (bit 17 = 0x20000) | Vector 239 (0xEF)
      MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_LVT_Tmr, 16#0002_00EF#);
      MMIO_Write_32 (NC_LAPIC_MMIO_Base + LAPIC_Reg_Tmr_Init, Initial_Count);
   end Start_LAPIC_Periodic_Timer;

   function LAPIC_Timer_Ticks return Word_64 is
   begin
      return Atomic_Load_64 (NC_LAPIC_Timer_Ticks'Address);
   end LAPIC_Timer_Ticks;

   ---------------------------------------------------------------------------
   --  Panic & Clean Shutdown                                               --
   ---------------------------------------------------------------------------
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
      QEMU_Debug_Exit (2);
      Halt_Forever;
   end Panic_And_Halt;

   procedure Clean_Shutdown (Exit_Success : Boolean) is
   begin
      if Exit_Success then
         --  isa-debug-exit exits QEMU with (0 << 1) | 1 = 1
         QEMU_Debug_Exit (0);
      else
         --  isa-debug-exit exits QEMU with (1 << 1) | 1 = 3
         QEMU_Debug_Exit (1);
      end if;
      Halt_Forever;
   end Clean_Shutdown;

end NakedCore.Arch.X86_64.Platform;
