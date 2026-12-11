------------------------------------------------------------------------------
--  NakedCore PCI/PCIe Bus Enumeration Driver (x86-64 Mechanism #1)         --
--  TRUSTED COMPUTING BASE (TCB) — Hardware Configuration Space Access.     --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

package NakedCore.Drivers.PCI is

   Max_PCI_Devices : constant := 32;
   subtype PCI_Device_Count is Natural range 0 .. Max_PCI_Devices;
   subtype PCI_Device_Index is Positive range 1 .. Max_PCI_Devices;

   type PCI_Device_Info is record
      Present      : Boolean     := False;
      Bus          : Byte        := 0;
      Slot         : Byte        := 0;
      Func         : Byte        := 0;
      Vendor_ID    : Word_16     := 0;
      Device_ID    : Word_16     := 0;
      Subsys_ID    : Word_16     := 0;
      Class_Code   : Byte        := 0;
      Subclass     : Byte        := 0;
      Prog_IF      : Byte        := 0;
      IRQ_Line     : Byte        := 0;
      IO_BAR       : Word_16     := 0;
      MMIO_BAR     : Phys_Addr   := 0;
   end record;

   type PCI_Device_List is array (PCI_Device_Index) of PCI_Device_Info;

   function Config_Read_32
     (Bus, Slot, Func, Offset : Byte) return Word_32;

   function Config_Read_16
     (Bus, Slot, Func, Offset : Byte) return Word_16;

   function Config_Read_8
     (Bus, Slot, Func, Offset : Byte) return Byte;

   procedure Config_Write_32
     (Bus, Slot, Func, Offset : Byte; Val : Word_32);

   procedure Config_Write_16
     (Bus, Slot, Func, Offset : Byte; Val : Word_16);

   procedure Enumerate_Bus
     (Devices : out PCI_Device_List;
      Count   : out PCI_Device_Count);

   procedure Enable_Bus_Master_And_Space (Dev : PCI_Device_Info);

   procedure Find_Device
     (Vendor_ID : Word_16;
      Device_ID : Word_16;
      Found_Dev : out PCI_Device_Info;
      Found     : out Boolean);

end NakedCore.Drivers.PCI;
