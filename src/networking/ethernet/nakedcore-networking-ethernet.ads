------------------------------------------------------------------------------
--  NakedCore Ethernet II Frame Parser & Serializer (100% SPARK_Mode => On) --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Networking.Ethernet
  with SPARK_Mode => On
is

   type Ethernet_Header is record
      Dst_MAC       : MAC_Address := Zero_MAC;
      Src_MAC       : MAC_Address := Zero_MAC;
      EtherType     : Word_16     := 0;
      Payload_First : Positive    := Ethernet_Header_Bytes + 1;
      Payload_Len   : Natural     := 0;
   end record;

   procedure Parse_Frame
     (Frame     : Frame_Buffer;
      Frame_Len : Frame_Length;
      Hdr       : out Ethernet_Header;
      Status    : out Status_Code)
     with Post =>
       (if Frame_Len < Ethernet_Header_Bytes then
           Status = Status_Malformed_Input
        else
           Status = Status_OK
           and then Hdr.Payload_First = Ethernet_Header_Bytes + 1
           and then Hdr.Payload_Len = Frame_Len - Ethernet_Header_Bytes
           and then Hdr.Payload_First - 1 + Hdr.Payload_Len = Frame_Len);

   procedure Write_Header
     (Frame     : in out Frame_Buffer;
      Dst_MAC   : MAC_Address;
      Src_MAC   : MAC_Address;
      EtherType : Word_16);

end NakedCore.Networking.Ethernet;
