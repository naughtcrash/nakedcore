------------------------------------------------------------------------------
--  NakedCore VirtIO-Net PCI Network Driver                                 --
--  SPARK_Mode => On Contract Specification; TCB DMA Transport Body         --
--  driven by Formally Verified NakedCore.Drivers.Virtio.Split_Ring.        --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Drivers.Virtio.Net
  with Abstract_State => (NIC_State with External => (Async_Readers, Async_Writers)),
       Initializes    => NIC_State,
       SPARK_Mode     => On
is

   Max_Ethernet_Frame_Bytes : constant := 1_514;
   subtype MAC_Index is Positive range 1 .. 6;
   subtype MAC_Bytes is Byte_Array (MAC_Index);

   procedure Discover_And_Initialize
     (MAC_Out : out MAC_Bytes;
      Status  : out Status_Code)
     with Global => (In_Out => NIC_State);

   function Is_Ready return Boolean
     with Volatile_Function,
          Global => NIC_State;

   procedure Poll_Receive
     (Frame_Buf : out Byte_Array;
      Frame_Len : out Natural;
      Received  : out Boolean)
     with Global => (In_Out => NIC_State),
          Pre    => Frame_Buf'First = 1
                    and then Frame_Buf'Last >= Max_Ethernet_Frame_Bytes,
          Post   => Frame_Len <= Max_Ethernet_Frame_Bytes
                    and then (if not Received then Frame_Len = 0);

   procedure Transmit
     (Frame_Buf : Byte_Array;
      Frame_Len : Positive;
      Status    : out Status_Code)
     with Global => (In_Out => NIC_State),
          Pre    => Frame_Len <= Frame_Buf'Length
                    and then Frame_Len <= Max_Ethernet_Frame_Bytes;

end NakedCore.Drivers.Virtio.Net;
