pragma SPARK_Mode (Off);

with Interfaces;                     use Interfaces;
with NakedCore.Arch.X86_64.IO;       use NakedCore.Arch.X86_64.IO;
with NakedCore.Arch.X86_64.Platform; use NakedCore.Arch.X86_64.Platform;

package body NakedCore.Drivers.PCI is

   PCI_Config_Address : constant Unsigned_16 := 16#0CF8#;
   PCI_Config_Data    : constant Unsigned_16 := 16#0CFC#;

   function Make_Address (Bus, Slot, Func, Offset : Byte) return Word_32 is
   begin
      return 16#8000_0000#
        or Shift_Left (Word_32 (Bus), 16)
        or Shift_Left (Word_32 (Slot and 16#1F#), 11)
        or Shift_Left (Word_32 (Func and 16#07#), 8)
        or Word_32 (Offset and 16#FC#);
   end Make_Address;

   function Config_Read_32
     (Bus, Slot, Func, Offset : Byte) return Word_32
   is
   begin
      Out_32 (PCI_Config_Address, Make_Address (Bus, Slot, Func, Offset));
      return In_32 (PCI_Config_Data);
   end Config_Read_32;

   function Config_Read_16
     (Bus, Slot, Func, Offset : Byte) return Word_16
   is
      Raw   : constant Word_32 := Config_Read_32 (Bus, Slot, Func, Offset);
      Shift : constant Natural := Natural (Offset and 2) * 8;
   begin
      return Word_16 (Shift_Right (Raw, Shift) and 16#FFFF#);
   end Config_Read_16;

   function Config_Read_8
     (Bus, Slot, Func, Offset : Byte) return Byte
   is
      Raw   : constant Word_32 := Config_Read_32 (Bus, Slot, Func, Offset);
      Shift : constant Natural := Natural (Offset and 3) * 8;
   begin
      return Byte (Shift_Right (Raw, Shift) and 16#FF#);
   end Config_Read_8;

   procedure Config_Write_32
     (Bus, Slot, Func, Offset : Byte; Val : Word_32)
   is
   begin
      Out_32 (PCI_Config_Address, Make_Address (Bus, Slot, Func, Offset));
      Out_32 (PCI_Config_Data, Val);
   end Config_Write_32;

   procedure Config_Write_16
     (Bus, Slot, Func, Offset : Byte; Val : Word_16)
   is
      Aligned : constant Byte    := Offset and 16#FC#;
      Shift   : constant Natural := Natural (Offset and 2) * 8;
      Mask    : constant Word_32 := not Shift_Left (Word_32 (16#FFFF#), Shift);
      Old_Val : constant Word_32 := Config_Read_32 (Bus, Slot, Func, Aligned);
      New_Val : constant Word_32 :=
        (Old_Val and Mask) or Shift_Left (Word_32 (Val), Shift);
   begin
      Config_Write_32 (Bus, Slot, Func, Aligned, New_Val);
   end Config_Write_16;

   procedure Inspect_Function
     (Bus, Slot, Func : Byte;
      Info            : out PCI_Device_Info)
   is
      ID_Reg   : constant Word_32 := Config_Read_32 (Bus, Slot, Func, 16#00#);
      Vend     : constant Word_16 := Word_16 (ID_Reg and 16#FFFF#);
      Dev      : constant Word_16 := Word_16 (Shift_Right (ID_Reg, 16) and 16#FFFF#);
      Class_R  : Word_32;
      Hdr_Type : Byte;
      Bar_Idx  : Byte := 0;
   begin
      Info := (others => <>);
      if Vend = 16#FFFF# or else Vend = 0 then
         return;
      end if;

      Class_R  := Config_Read_32 (Bus, Slot, Func, 16#08#);
      Hdr_Type := Config_Read_8 (Bus, Slot, Func, 16#0E#) and 16#7F#;

      Info.Present    := True;
      Info.Bus        := Bus;
      Info.Slot       := Slot;
      Info.Func       := Func;
      Info.Vendor_ID  := Vend;
      Info.Device_ID  := Dev;
      Info.Prog_IF    := Byte (Shift_Right (Class_R, 8) and 16#FF#);
      Info.Subclass   := Byte (Shift_Right (Class_R, 16) and 16#FF#);
      Info.Class_Code := Byte (Shift_Right (Class_R, 24) and 16#FF#);
      Info.IRQ_Line   := Config_Read_8 (Bus, Slot, Func, 16#3C#);

      if Hdr_Type = 0 then
         Info.Subsys_ID := Config_Read_16 (Bus, Slot, Func, 16#2E#);
         while Bar_Idx <= 5 loop
            declare
               Off    : constant Byte    := 16#10# + Bar_Idx * 4;
               Bar_Lo : constant Word_32 := Config_Read_32 (Bus, Slot, Func, Off);
            begin
               if Bar_Lo /= 0 then
                  if (Bar_Lo and 1) /= 0 then
                     if Info.IO_BAR = 0 then
                        Info.IO_BAR := Word_16 (Bar_Lo and 16#FFFC#);
                     end if;
                     Bar_Idx := Bar_Idx + 1;
                  else
                     declare
                        Bar_Type : constant Word_32 := Shift_Right (Bar_Lo, 1) and 3;
                        Phys_64  : Phys_Addr := Phys_Addr (Bar_Lo and 16#FFFF_FFF0#);
                     begin
                        if Bar_Type = 2 and then Bar_Idx < 5 then
                           declare
                              Bar_Hi : constant Word_32 :=
                                Config_Read_32 (Bus, Slot, Func, Off + 4);
                           begin
                              Phys_64 := Phys_64 or Shift_Left (Phys_Addr (Bar_Hi), 32);
                           end;
                           Bar_Idx := Bar_Idx + 2;
                        else
                           Bar_Idx := Bar_Idx + 1;
                        end if;
                        if Info.MMIO_BAR = 0 and then Phys_64 /= 0 then
                           Info.MMIO_BAR := Phys_64;
                        end if;
                     end;
                  end if;
               else
                  Bar_Idx := Bar_Idx + 1;
               end if;
            end;
         end loop;
      end if;
   end Inspect_Function;

   procedure Enumerate_Bus
     (Devices : out PCI_Device_List;
      Count   : out PCI_Device_Count)
   is
      Info : PCI_Device_Info;
   begin
      Devices := (others => <>);
      Count   := 0;

      for Bus in Byte range 0 .. 15 loop
         for Slot in Byte range 0 .. 31 loop
            Inspect_Function (Bus, Slot, 0, Info);
            if Info.Present then
               if Count < Max_PCI_Devices then
                  Count := Count + 1;
                  Devices (Count) := Info;
               end if;

               --  Check multi-function bit 7 in Header Type
               if (Config_Read_8 (Bus, Slot, 0, 16#0E#) and 16#80#) /= 0 then
                  for Func in Byte range 1 .. 7 loop
                     Inspect_Function (Bus, Slot, Func, Info);
                     if Info.Present and then Count < Max_PCI_Devices then
                        Count := Count + 1;
                        Devices (Count) := Info;
                     end if;
                  end loop;
               end if;
            end if;
         end loop;
      end loop;
   end Enumerate_Bus;

   procedure Enable_Bus_Master_And_Space (Dev : PCI_Device_Info) is
      Cmd    : Word_16;
      Map_OK : Boolean;
   begin
      if not Dev.Present then
         return;
      end if;
      Cmd := Config_Read_16 (Dev.Bus, Dev.Slot, Dev.Func, 16#04#);
      --  Enable I/O Space (bit 0), Memory Space (bit 1), Bus Master DMA (bit 2)
      Cmd := Cmd or 16#0007#;
      Config_Write_16 (Dev.Bus, Dev.Slot, Dev.Func, 16#04#, Cmd);

      if Dev.MMIO_BAR /= 0 then
         Ensure_Physical_Mapped (Dev.MMIO_BAR, 16#0020_0000#, True, Map_OK);
      end if;
   end Enable_Bus_Master_And_Space;

   procedure Find_Device
     (Vendor_ID : Word_16;
      Device_ID : Word_16;
      Found_Dev : out PCI_Device_Info;
      Found     : out Boolean)
   is
      Devs : PCI_Device_List;
      Cnt  : PCI_Device_Count;
   begin
      Found_Dev := (others => <>);
      Found     := False;
      Enumerate_Bus (Devs, Cnt);
      for I in 1 .. Cnt loop
         if Devs (I).Vendor_ID = Vendor_ID
           and then Devs (I).Device_ID = Device_ID
         then
            Found_Dev := Devs (I);
            Found     := True;
            return;
         end if;
      end loop;
   end Find_Device;

end NakedCore.Drivers.PCI;
