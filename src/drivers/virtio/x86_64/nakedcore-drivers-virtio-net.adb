pragma SPARK_Mode (Off);

with Interfaces;                          use Interfaces;
with System.Storage_Elements;             use System.Storage_Elements;
with NakedCore.Arch.X86_64.IO;            use NakedCore.Arch.X86_64.IO;
with NakedCore.Drivers.PCI;               use NakedCore.Drivers.PCI;
with NakedCore.Drivers.Virtio.Split_Ring; use NakedCore.Drivers.Virtio.Split_Ring;

package body NakedCore.Drivers.Virtio.Net
  with SPARK_Mode => Off
is

   --  VirtIO PCI Legacy / Transitional I/O Register Offsets
   Reg_Host_Features  : constant Word_16 := 16#00#;
   Reg_Guest_Features : constant Word_16 := 16#04#;
   Reg_Queue_PFN      : constant Word_16 := 16#08#;
   Reg_Queue_Num      : constant Word_16 := 16#0C#;
   Reg_Queue_Sel      : constant Word_16 := 16#0E#;
   Reg_Queue_Notify   : constant Word_16 := 16#10#;
   Reg_Status         : constant Word_16 := 16#12#;
   Reg_MAC_Base       : constant Word_16 := 16#14#;

   Stat_Acknowledge   : constant Byte := 1;
   Stat_Driver        : constant Byte := 2;
   Stat_Driver_OK     : constant Byte := 4;

   Feat_MAC           : constant Word_32 := Shift_Left (1, 5);
   Desc_Flag_Write    : constant Word_16 := 2;

   VirtIO_Hdr_Bytes   : constant := 10;
   Num_RX_Descs       : constant Active_Queue_Size := 16;
   Num_TX_Descs       : constant Active_Queue_Size := 8;
   DMA_Slot_Bytes     : constant := 2_048;

   RX_Ring_Arena : Byte_Array (1 .. 16_384) := (others => 0) with Alignment => 4096;
   TX_Ring_Arena : Byte_Array (1 .. 16_384) := (others => 0) with Alignment => 4096;

   type RX_Buffer_Array is array (Desc_Index range 0 .. Num_RX_Descs - 1)
     of Byte_Array (1 .. DMA_Slot_Bytes) with Alignment => 4096;
   type TX_Buffer_Array is array (Desc_Index range 0 .. Num_TX_Descs - 1)
     of Byte_Array (1 .. DMA_Slot_Bytes) with Alignment => 4096;

   RX_Buffers : RX_Buffer_Array := (others => (others => 0));
   TX_Buffers : TX_Buffer_Array := (others => (others => 0));

   RX_Tracker : Split_Ring_Tracker;
   TX_Tracker : Split_Ring_Tracker;

   Ready_Flag    : Boolean   := False;
   IO_Base       : Word_16   := 0;
   RX_Base_Phys  : Phys_Addr := 0;
   RX_Avail_Phys : Phys_Addr := 0;
   RX_Used_Phys  : Phys_Addr := 0;
   TX_Base_Phys  : Phys_Addr := 0;
   TX_Avail_Phys : Phys_Addr := 0;
   TX_Used_Phys  : Phys_Addr := 0;

   function Used_Ring_Offset (HW_Q_Size : Positive) return Phys_Addr is
      Avail_End : constant Natural := 16 * HW_Q_Size + 6 + 2 * HW_Q_Size;
      Aligned   : constant Natural := ((Avail_End + 4095) / 4096) * 4096;
   begin
      return Phys_Addr (Aligned);
   end Used_Ring_Offset;

   procedure Write_HW_Desc
     (Ring_Base : Phys_Addr;
      Idx       : Desc_Index;
      Buf_Phys  : Phys_Addr;
      Buf_Len   : Word_32;
      Flags     : Word_16)
   is
      Off : constant Phys_Addr := Ring_Base + Phys_Addr (Idx * 16);
   begin
      Mem_Write_64 (Off + 0,  Buf_Phys);
      Mem_Write_32 (Off + 8,  Buf_Len);
      Mem_Write_16 (Off + 12, Flags);
      Mem_Write_16 (Off + 14, 0);
   end Write_HW_Desc;

   procedure Reclaim_Completed_TX is
      HW_Used : Word_16;
      Slot_P  : Phys_Addr;
      Raw_ID  : Word_32;
      Valid_D : Desc_Index;
      St      : Status_Code;
   begin
      Memory_Fence;
      loop
         HW_Used := Mem_Read_16 (TX_Used_Phys + 2);
         exit when HW_Used = TX_Tracker.Last_Used_Idx;

         Slot_P := TX_Used_Phys + 4
           + Phys_Addr (Natural (TX_Tracker.Last_Used_Idx) mod TX_Tracker.Hardware_Q_Size) * 8;
         Raw_ID := Mem_Read_32 (Slot_P);

         Complete_From_Device (TX_Tracker, Raw_ID, Valid_D, St);
         if St = Status_OK and then Valid_D < Num_TX_Descs then
            TX_Buffers (Valid_D) := (others => 0);
         end if;
      end loop;
   end Reclaim_Completed_TX;

   procedure Discover_And_Initialize
     (MAC_Out : out MAC_Bytes;
      Status  : out Status_Code)
   is
      PCI_Dev   : PCI_Device_Info;
      Found     : Boolean;
      Host_Feat : Word_32;
      Q0_Size   : Word_16;
      Q1_Size   : Word_16;
   begin
      MAC_Out    := (others => 0);
      Ready_Flag := False;

      --  VirtIO Transitional Network Device: Vendor 0x1AF4, Device 0x1000
      Find_Device (16#1AF4#, 16#1000#, PCI_Dev, Found);
      if not Found or else PCI_Dev.IO_BAR = 0 then
         Status := Status_Not_Found;
         return;
      end if;

      Enable_Bus_Master_And_Space (PCI_Dev);
      IO_Base := PCI_Dev.IO_BAR;

      --  Reset & advertise ACKNOWLEDGE | DRIVER
      Out_8 (IO_Base + Reg_Status, 0);
      Out_8 (IO_Base + Reg_Status, Stat_Acknowledge or Stat_Driver);

      Host_Feat := In_32 (IO_Base + Reg_Host_Features);
      Out_32 (IO_Base + Reg_Guest_Features, Host_Feat and Feat_MAC);

      for I in 0 .. 5 loop
         MAC_Out (I + 1) := In_8 (IO_Base + Reg_MAC_Base + Word_16 (I));
      end loop;

      --  Queue 0: RX Virtqueue
      Out_16 (IO_Base + Reg_Queue_Sel, 0);
      Q0_Size := In_16 (IO_Base + Reg_Queue_Num);
      if Q0_Size < Word_16 (Num_RX_Descs) or else Q0_Size > 1024 then
         Status := Status_Device_Error;
         return;
      end if;

      Initialize (RX_Tracker, Num_RX_Descs, Positive (Q0_Size));
      RX_Ring_Arena := (others => 0);
      RX_Base_Phys  := Phys_Addr (To_Integer (RX_Ring_Arena'Address));
      RX_Avail_Phys := RX_Base_Phys + Phys_Addr (16 * Positive (Q0_Size));
      RX_Used_Phys  := RX_Base_Phys + Used_Ring_Offset (Positive (Q0_Size));
      Out_32 (IO_Base + Reg_Queue_PFN, Word_32 (Shift_Right (RX_Base_Phys, 12)));

      --  Queue 1: TX Virtqueue
      Out_16 (IO_Base + Reg_Queue_Sel, 1);
      Q1_Size := In_16 (IO_Base + Reg_Queue_Num);
      if Q1_Size < Word_16 (Num_TX_Descs) or else Q1_Size > 1024 then
         Status := Status_Device_Error;
         return;
      end if;

      Initialize (TX_Tracker, Num_TX_Descs, Positive (Q1_Size));
      TX_Ring_Arena := (others => 0);
      TX_Base_Phys  := Phys_Addr (To_Integer (TX_Ring_Arena'Address));
      TX_Avail_Phys := TX_Base_Phys + Phys_Addr (16 * Positive (Q1_Size));
      TX_Used_Phys  := TX_Base_Phys + Used_Ring_Offset (Positive (Q1_Size));
      Out_32 (IO_Base + Reg_Queue_PFN, Word_32 (Shift_Right (TX_Base_Phys, 12)));

      --  Post all RX DMA descriptors through verified Split_Ring tracker
      for Step in 1 .. Num_RX_Descs loop
         pragma Unreferenced (Step);
         declare
            D          : Desc_Index;
            Avail_Slot : Natural;
            New_Avail  : Word_16;
            St         : Status_Code;
            Buf_Phys   : Phys_Addr;
         begin
            Acquire_Free_Descriptor (RX_Tracker, D, St);
            if St /= Status_OK then
               Status := Status_Device_Error;
               return;
            end if;

            Buf_Phys := Phys_Addr (To_Integer (RX_Buffers (D)'Address));
            Write_HW_Desc
              (Ring_Base => RX_Base_Phys,
               Idx       => D,
               Buf_Phys  => Buf_Phys,
               Buf_Len   => DMA_Slot_Bytes,
               Flags     => Desc_Flag_Write);

            Submit_To_Device (RX_Tracker, D, Avail_Slot, New_Avail, St);
            if St /= Status_OK then
               Status := Status_Device_Error;
               return;
            end if;

            Mem_Write_16
              (RX_Avail_Phys + 4 + Phys_Addr (Avail_Slot * 2),
               Word_16 (D));
            Memory_Fence;
            Mem_Write_16 (RX_Avail_Phys + 2, New_Avail);
         end;
      end loop;

      Memory_Fence;
      Out_8 (IO_Base + Reg_Status,
             Stat_Acknowledge or Stat_Driver or Stat_Driver_OK);
      Out_16 (IO_Base + Reg_Queue_Notify, 0);

      Ready_Flag := True;
      Status     := Status_OK;
   end Discover_And_Initialize;

   function Is_Ready return Boolean is
   begin
      return Ready_Flag;
   end Is_Ready;

   procedure Poll_Receive
     (Frame_Buf : out Byte_Array;
      Frame_Len : out Natural;
      Received  : out Boolean)
   is
      HW_Used : Word_16;
   begin
      Frame_Buf := (others => 0);
      Frame_Len := 0;
      Received  := False;

      if not Ready_Flag then
         return;
      end if;

      Memory_Fence;
      HW_Used := Mem_Read_16 (RX_Used_Phys + 2);
      if HW_Used = RX_Tracker.Last_Used_Idx then
         return;
      end if;

      declare
         Slot_P    : constant Phys_Addr :=
           RX_Used_Phys + 4
           + Phys_Addr (Natural (RX_Tracker.Last_Used_Idx) mod RX_Tracker.Hardware_Q_Size) * 8;
         Raw_ID    : constant Word_32 := Mem_Read_32 (Slot_P);
         Total_Len : constant Natural := Natural (Mem_Read_32 (Slot_P + 4));
         Valid_D   : Desc_Index;
         St        : Status_Code;
      begin
         Complete_From_Device (RX_Tracker, Raw_ID, Valid_D, St);
         if St /= Status_OK or else Valid_D >= Num_RX_Descs then
            return;
         end if;

         if Total_Len > VirtIO_Hdr_Bytes then
            declare
               Eth_Len  : constant Natural := Total_Len - VirtIO_Hdr_Bytes;
               Copy_Len : constant Natural :=
                 (if Eth_Len > Max_Ethernet_Frame_Bytes
                  then Max_Ethernet_Frame_Bytes
                  else Eth_Len);
            begin
               for I in 0 .. Copy_Len - 1 loop
                  Frame_Buf (1 + I) := RX_Buffers (Valid_D) (VirtIO_Hdr_Bytes + 1 + I);
               end loop;
               for I in 1 .. VirtIO_Hdr_Bytes + Copy_Len loop
                  RX_Buffers (Valid_D) (I) := 0;
               end loop;
               Frame_Len := Copy_Len;
               Received  := True;
            end;
         end if;

         --  Re-acquire and repost recycled RX descriptor
         declare
            New_D      : Desc_Index;
            Avail_Slot : Natural;
            New_Avail  : Word_16;
            Buf_Phys   : Phys_Addr;
         begin
            Acquire_Free_Descriptor (RX_Tracker, New_D, St);
            if St = Status_OK and then New_D < Num_RX_Descs then
               Buf_Phys := Phys_Addr (To_Integer (RX_Buffers (New_D)'Address));
               Write_HW_Desc (RX_Base_Phys, New_D, Buf_Phys, DMA_Slot_Bytes, Desc_Flag_Write);
               Submit_To_Device (RX_Tracker, New_D, Avail_Slot, New_Avail, St);
               if St = Status_OK then
                  Mem_Write_16 (RX_Avail_Phys + 4 + Phys_Addr (Avail_Slot * 2), Word_16 (New_D));
                  Memory_Fence;
                  Mem_Write_16 (RX_Avail_Phys + 2, New_Avail);
                  Memory_Fence;
                  Out_16 (IO_Base + Reg_Queue_Notify, 0);
               end if;
            end if;
         end;
      end;
   end Poll_Receive;

   procedure Transmit
     (Frame_Buf : Byte_Array;
      Frame_Len : Positive;
      Status    : out Status_Code)
   is
      D          : Desc_Index;
      Avail_Slot : Natural;
      New_Avail  : Word_16;
      St         : Status_Code;
      DMA_Len    : Natural;
      Buf_Phys   : Phys_Addr;
   begin
      if not Ready_Flag then
         Status := Status_Not_Initialized;
         return;
      end if;

      Reclaim_Completed_TX;
      Acquire_Free_Descriptor (TX_Tracker, D, St);
      if St /= Status_OK or else D >= Num_TX_Descs then
         --  Spin briefly for in-flight TX DMA completion before declaring backpressure
         for Spin in 1 .. 50_000 loop
            pragma Unreferenced (Spin);
            Reclaim_Completed_TX;
            Acquire_Free_Descriptor (TX_Tracker, D, St);
            exit when St = Status_OK;
            CPU_Pause;
         end loop;
         if St /= Status_OK or else D >= Num_TX_Descs then
            Status := Status_Capacity_Reached;
            return;
         end if;
      end if;

      for I in 1 .. VirtIO_Hdr_Bytes loop
         TX_Buffers (D) (I) := 0;
      end loop;
      for I in 0 .. Frame_Len - 1 loop
         TX_Buffers (D) (VirtIO_Hdr_Bytes + 1 + I) := Frame_Buf (Frame_Buf'First + I);
      end loop;

      DMA_Len := VirtIO_Hdr_Bytes + Frame_Len;
      if DMA_Len < VirtIO_Hdr_Bytes + 60 then
         for Pad in DMA_Len + 1 .. VirtIO_Hdr_Bytes + 60 loop
            TX_Buffers (D) (Pad) := 0;
         end loop;
         DMA_Len := VirtIO_Hdr_Bytes + 60;
      end if;

      Buf_Phys := Phys_Addr (To_Integer (TX_Buffers (D)'Address));
      Write_HW_Desc
        (Ring_Base => TX_Base_Phys,
         Idx       => D,
         Buf_Phys  => Buf_Phys,
         Buf_Len   => Word_32 (DMA_Len),
         Flags     => 0);

      Submit_To_Device (TX_Tracker, D, Avail_Slot, New_Avail, St);
      if St /= Status_OK then
         Status := Status_Device_Error;
         return;
      end if;

      Mem_Write_16 (TX_Avail_Phys + 4 + Phys_Addr (Avail_Slot * 2), Word_16 (D));
      Memory_Fence;
      Mem_Write_16 (TX_Avail_Phys + 2, New_Avail);
      Memory_Fence;
      Out_16 (IO_Base + Reg_Queue_Notify, 1);

      Reclaim_Completed_TX;
      Status := Status_OK;
   end Transmit;

end NakedCore.Drivers.Virtio.Net;
