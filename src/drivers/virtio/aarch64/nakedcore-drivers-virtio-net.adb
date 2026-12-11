------------------------------------------------------------------------------
--  NakedCore VirtIO-MMIO Network Driver (AArch64 QEMU virt / microVM)      --
--  Supports BOTH VirtIO-MMIO v1 (Legacy) and VirtIO-MMIO v2 (Modern 1.0+), --
--  driven by Formally Verified NakedCore.Drivers.Virtio.Split_Ring.        --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with Interfaces;                          use Interfaces;
with System.Storage_Elements;             use System.Storage_Elements;
with NakedCore.Arch.AArch64.IO;           use NakedCore.Arch.AArch64.IO;
with NakedCore.Drivers.Virtio.Split_Ring; use NakedCore.Drivers.Virtio.Split_Ring;

package body NakedCore.Drivers.Virtio.Net
  with SPARK_Mode => Off
is

   MMIO_Slots_Base : constant Phys_Addr := 16#0A00_0000#;
   MMIO_Slot_Size  : constant Phys_Addr := 16#0000_0200#;
   Num_MMIO_Slots  : constant := 32;

   --  VirtIO-MMIO Register Offsets
   Reg_Magic_Value     : constant Phys_Addr := 16#000#; --  0x74726976 ("virt")
   Reg_Version         : constant Phys_Addr := 16#004#; --  1 or 2
   Reg_Device_ID       : constant Phys_Addr := 16#008#; --  1 = Network
   Reg_Dev_Features    : constant Phys_Addr := 16#010#;
   Reg_Dev_Feat_Sel    : constant Phys_Addr := 16#014#;
   Reg_Drv_Features    : constant Phys_Addr := 16#020#;
   Reg_Drv_Feat_Sel    : constant Phys_Addr := 16#024#;
   Reg_Guest_Page_Size : constant Phys_Addr := 16#028#; --  v1 only
   Reg_Queue_Sel       : constant Phys_Addr := 16#030#;
   Reg_Queue_Num_Max   : constant Phys_Addr := 16#034#;
   Reg_Queue_Num       : constant Phys_Addr := 16#038#;
   Reg_Queue_Align     : constant Phys_Addr := 16#03C#; --  v1 only
   Reg_Queue_PFN       : constant Phys_Addr := 16#040#; --  v1 only
   Reg_Queue_Ready     : constant Phys_Addr := 16#044#; --  v2 only
   Reg_Queue_Notify    : constant Phys_Addr := 16#050#;
   Reg_Status          : constant Phys_Addr := 16#070#;
   Reg_Queue_Desc_Lo   : constant Phys_Addr := 16#080#; --  v2 only
   Reg_Queue_Desc_Hi   : constant Phys_Addr := 16#084#; --  v2 only
   Reg_Queue_Avail_Lo  : constant Phys_Addr := 16#090#; --  v2 only
   Reg_Queue_Avail_Hi  : constant Phys_Addr := 16#094#; --  v2 only
   Reg_Queue_Used_Lo   : constant Phys_Addr := 16#0A0#; --  v2 only
   Reg_Queue_Used_Hi   : constant Phys_Addr := 16#0A4#; --  v2 only
   Reg_Config_MAC      : constant Phys_Addr := 16#100#;

   VirtIO_Magic        : constant Word_32 := 16#7472_6976#;
   Stat_Acknowledge    : constant Word_32 := 1;
   Stat_Driver         : constant Word_32 := 2;
   Stat_Driver_OK      : constant Word_32 := 4;
   Stat_Features_OK    : constant Word_32 := 8;

   Feat_MAC            : constant Word_32 := Shift_Left (1, 5);
   Feat_Version_1_Hi   : constant Word_32 := 1; --  Bit 32 (Sel=1, Bit 0)
   Desc_Flag_Write     : constant Word_16 := 2;

   Num_RX_Descs        : constant Active_Queue_Size := 16;
   Num_TX_Descs        : constant Active_Queue_Size := 8;
   DMA_Slot_Bytes      : constant := 2_048;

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
   Dev_Base      : Phys_Addr := 0;
   MMIO_Ver      : Word_32   := 1;
   Net_Hdr_Bytes : Positive  := 10;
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

   procedure Program_Queue_Addresses
     (Q_Index    : Word_32;
      Q_Size     : Positive;
      Desc_Phys  : Phys_Addr;
      Avail_Phys : Phys_Addr;
      Used_Phys  : Phys_Addr)
   is
   begin
      MMIO_Write_32 (Dev_Base + Reg_Queue_Sel, Q_Index);
      MMIO_Write_32 (Dev_Base + Reg_Queue_Num, Word_32 (Q_Size));
      if MMIO_Ver = 1 then
         MMIO_Write_32 (Dev_Base + Reg_Queue_Align, 4096);
         MMIO_Write_32 (Dev_Base + Reg_Queue_PFN,
                        Word_32 (Shift_Right (Desc_Phys, 12)));
      else
         MMIO_Write_32 (Dev_Base + Reg_Queue_Desc_Lo,
                        Word_32 (Desc_Phys and 16#FFFF_FFFF#));
         MMIO_Write_32 (Dev_Base + Reg_Queue_Desc_Hi,
                        Word_32 (Shift_Right (Desc_Phys, 32)));
         MMIO_Write_32 (Dev_Base + Reg_Queue_Avail_Lo,
                        Word_32 (Avail_Phys and 16#FFFF_FFFF#));
         MMIO_Write_32 (Dev_Base + Reg_Queue_Avail_Hi,
                        Word_32 (Shift_Right (Avail_Phys, 32)));
         MMIO_Write_32 (Dev_Base + Reg_Queue_Used_Lo,
                        Word_32 (Used_Phys and 16#FFFF_FFFF#));
         MMIO_Write_32 (Dev_Base + Reg_Queue_Used_Hi,
                        Word_32 (Shift_Right (Used_Phys, 32)));
         MMIO_Write_32 (Dev_Base + Reg_Queue_Ready, 1);
      end if;
      DSB_ISH;
   end Program_Queue_Addresses;

   procedure Reclaim_Completed_TX is
      HW_Used : Word_16;
      Slot_P  : Phys_Addr;
      Raw_ID  : Word_32;
      Valid_D : Desc_Index;
      St      : Status_Code;
   begin
      DMB_ISH;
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
      Feat_Lo : Word_32;
      Feat_Hi : Word_32;
      Q0_Max  : Word_32;
      Q1_Max  : Word_32;
      Q0_Use  : Positive;
      Q1_Use  : Positive;
   begin
      MAC_Out    := (others => 0);
      Ready_Flag := False;
      Dev_Base   := 0;

      for Slot in 0 .. Num_MMIO_Slots - 1 loop
         declare
            Cand : constant Phys_Addr := MMIO_Slots_Base + Phys_Addr (Slot) * MMIO_Slot_Size;
         begin
            if MMIO_Read_32 (Cand + Reg_Magic_Value) = VirtIO_Magic
              and then MMIO_Read_32 (Cand + Reg_Device_ID) = 1
            then
               MMIO_Ver := MMIO_Read_32 (Cand + Reg_Version);
               if MMIO_Ver = 1 or else MMIO_Ver = 2 then
                  Dev_Base := Cand;
                  exit;
               end if;
            end if;
         end;
      end loop;

      if Dev_Base = 0 then
         Status := Status_Not_Found;
         return;
      end if;

      --  1. Reset and set ACKNOWLEDGE | DRIVER
      MMIO_Write_32 (Dev_Base + Reg_Status, 0);
      DSB_ISH;
      MMIO_Write_32 (Dev_Base + Reg_Status, Stat_Acknowledge or Stat_Driver);

      --  2. Feature negotiation
      MMIO_Write_32 (Dev_Base + Reg_Dev_Feat_Sel, 0);
      Feat_Lo := MMIO_Read_32 (Dev_Base + Reg_Dev_Features);
      MMIO_Write_32 (Dev_Base + Reg_Drv_Feat_Sel, 0);
      MMIO_Write_32 (Dev_Base + Reg_Drv_Features, Feat_Lo and Feat_MAC);

      if MMIO_Ver = 2 then
         MMIO_Write_32 (Dev_Base + Reg_Dev_Feat_Sel, 1);
         Feat_Hi := MMIO_Read_32 (Dev_Base + Reg_Dev_Features);
         MMIO_Write_32 (Dev_Base + Reg_Drv_Feat_Sel, 1);
         MMIO_Write_32 (Dev_Base + Reg_Drv_Features, Feat_Hi and Feat_Version_1_Hi);

         MMIO_Write_32
           (Dev_Base + Reg_Status,
            Stat_Acknowledge or Stat_Driver or Stat_Features_OK);
         if (MMIO_Read_32 (Dev_Base + Reg_Status) and Stat_Features_OK) = 0 then
            Status := Status_Device_Error;
            return;
         end if;
         Net_Hdr_Bytes := 12; --  Modern virtio_net_hdr_v1 is 12 bytes
      else
         MMIO_Write_32 (Dev_Base + Reg_Guest_Page_Size, 4096);
         Net_Hdr_Bytes := 10; --  Legacy virtio_net_hdr is 10 bytes
      end if;

      for I in 0 .. 5 loop
         MAC_Out (I + 1) := Mem_Read_8 (Dev_Base + Reg_Config_MAC + Phys_Addr (I));
      end loop;

      --  3. Configure Queue 0 (RX)
      MMIO_Write_32 (Dev_Base + Reg_Queue_Sel, 0);
      Q0_Max := MMIO_Read_32 (Dev_Base + Reg_Queue_Num_Max);
      if Q0_Max < Word_32 (Num_RX_Descs) then
         Status := Status_Device_Error;
         return;
      end if;
      Q0_Use := (if Q0_Max > 256 then 256 else Positive (Q0_Max));

      Initialize (RX_Tracker, Num_RX_Descs, Q0_Use);
      RX_Ring_Arena := (others => 0);
      RX_Base_Phys  := Phys_Addr (To_Integer (RX_Ring_Arena'Address));
      RX_Avail_Phys := RX_Base_Phys + Phys_Addr (16 * Q0_Use);
      RX_Used_Phys  := RX_Base_Phys + Used_Ring_Offset (Q0_Use);
      Program_Queue_Addresses (0, Q0_Use, RX_Base_Phys, RX_Avail_Phys, RX_Used_Phys);

      --  4. Configure Queue 1 (TX)
      MMIO_Write_32 (Dev_Base + Reg_Queue_Sel, 1);
      Q1_Max := MMIO_Read_32 (Dev_Base + Reg_Queue_Num_Max);
      if Q1_Max < Word_32 (Num_TX_Descs) then
         Status := Status_Device_Error;
         return;
      end if;
      Q1_Use := (if Q1_Max > 256 then 256 else Positive (Q1_Max));

      Initialize (TX_Tracker, Num_TX_Descs, Q1_Use);
      TX_Ring_Arena := (others => 0);
      TX_Base_Phys  := Phys_Addr (To_Integer (TX_Ring_Arena'Address));
      TX_Avail_Phys := TX_Base_Phys + Phys_Addr (16 * Q1_Use);
      TX_Used_Phys  := TX_Base_Phys + Used_Ring_Offset (Q1_Use);
      Program_Queue_Addresses (1, Q1_Use, TX_Base_Phys, TX_Avail_Phys, TX_Used_Phys);

      --  5. Post all RX buffers via verified Split_Ring tracker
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
            Write_HW_Desc (RX_Base_Phys, D, Buf_Phys, DMA_Slot_Bytes, Desc_Flag_Write);

            Submit_To_Device (RX_Tracker, D, Avail_Slot, New_Avail, St);
            if St /= Status_OK then
               Status := Status_Device_Error;
               return;
            end if;

            Mem_Write_16 (RX_Avail_Phys + 4 + Phys_Addr (Avail_Slot * 2), Word_16 (D));
            DMB_ISH;
            Mem_Write_16 (RX_Avail_Phys + 2, New_Avail);
         end;
      end loop;

      DSB_ISH;
      MMIO_Write_32
        (Dev_Base + Reg_Status,
         Stat_Acknowledge or Stat_Driver or Stat_Driver_OK
         or (if MMIO_Ver = 2 then Stat_Features_OK else 0));
      DSB_ISH;
      MMIO_Write_32 (Dev_Base + Reg_Queue_Notify, 0);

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

      DMB_ISH;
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

         if Total_Len > Net_Hdr_Bytes then
            declare
               Eth_Len  : constant Natural := Total_Len - Net_Hdr_Bytes;
               Copy_Len : constant Natural :=
                 (if Eth_Len > Max_Ethernet_Frame_Bytes
                  then Max_Ethernet_Frame_Bytes
                  else Eth_Len);
            begin
               for I in 0 .. Copy_Len - 1 loop
                  Frame_Buf (1 + I) := RX_Buffers (Valid_D) (Net_Hdr_Bytes + 1 + I);
               end loop;
               for I in 1 .. Net_Hdr_Bytes + Copy_Len loop
                  RX_Buffers (Valid_D) (I) := 0;
               end loop;
               Frame_Len := Copy_Len;
               Received  := True;
            end;
         end if;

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
                  DMB_ISH;
                  Mem_Write_16 (RX_Avail_Phys + 2, New_Avail);
                  DSB_ISH;
                  MMIO_Write_32 (Dev_Base + Reg_Queue_Notify, 0);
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
         for Spin in 1 .. 50_000 loop
            pragma Unreferenced (Spin);
            Reclaim_Completed_TX;
            Acquire_Free_Descriptor (TX_Tracker, D, St);
            exit when St = Status_OK;
            CPU_Yield;
         end loop;
         if St /= Status_OK or else D >= Num_TX_Descs then
            Status := Status_Capacity_Reached;
            return;
         end if;
      end if;

      for I in 1 .. Net_Hdr_Bytes loop
         TX_Buffers (D) (I) := 0;
      end loop;
      for I in 0 .. Frame_Len - 1 loop
         TX_Buffers (D) (Net_Hdr_Bytes + 1 + I) := Frame_Buf (Frame_Buf'First + I);
      end loop;

      DMA_Len := Net_Hdr_Bytes + Frame_Len;
      if DMA_Len < Net_Hdr_Bytes + 60 then
         for Pad in DMA_Len + 1 .. Net_Hdr_Bytes + 60 loop
            TX_Buffers (D) (Pad) := 0;
         end loop;
         DMA_Len := Net_Hdr_Bytes + 60;
      end if;

      Buf_Phys := Phys_Addr (To_Integer (TX_Buffers (D)'Address));
      Write_HW_Desc (TX_Base_Phys, D, Buf_Phys, Word_32 (DMA_Len), 0);

      Submit_To_Device (TX_Tracker, D, Avail_Slot, New_Avail, St);
      if St /= Status_OK then
         Status := Status_Device_Error;
         return;
      end if;

      Mem_Write_16 (TX_Avail_Phys + 4 + Phys_Addr (Avail_Slot * 2), Word_16 (D));
      DMB_ISH;
      Mem_Write_16 (TX_Avail_Phys + 2, New_Avail);
      DSB_ISH;
      MMIO_Write_32 (Dev_Base + Reg_Queue_Notify, 1);

      Reclaim_Completed_TX;
      Status := Status_OK;
   end Transmit;

end NakedCore.Drivers.Virtio.Net;
