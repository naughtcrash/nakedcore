pragma SPARK_Mode (On);

package body NakedCore.Networking.Ethernet
  with SPARK_Mode => On
is

   procedure Parse_Frame
     (Frame     : Frame_Buffer;
      Frame_Len : Frame_Length;
      Hdr       : out Ethernet_Header;
      Status    : out Status_Code)
   is
   begin
      Hdr := (others => <>);
      if Frame_Len < Ethernet_Header_Bytes then
         Status := Status_Malformed_Input;
         return;
      end if;

      for I in 1 .. 6 loop
         Hdr.Dst_MAC (I) := Frame (I);
         Hdr.Src_MAC (I) := Frame (6 + I);
      end loop;

      Hdr.EtherType     := Read_BE16 (Frame, 13);
      Hdr.Payload_First := Ethernet_Header_Bytes + 1;
      Hdr.Payload_Len   := Frame_Len - Ethernet_Header_Bytes;
      Status            := Status_OK;
   end Parse_Frame;

   procedure Write_Header
     (Frame     : in out Frame_Buffer;
      Dst_MAC   : MAC_Address;
      Src_MAC   : MAC_Address;
      EtherType : Word_16)
   is
   begin
      for I in 1 .. 6 loop
         Frame (I)     := Dst_MAC (I);
         Frame (6 + I) := Src_MAC (I);
      end loop;
      Write_BE16 (Frame, 13, EtherType);
   end Write_Header;

end NakedCore.Networking.Ethernet;
