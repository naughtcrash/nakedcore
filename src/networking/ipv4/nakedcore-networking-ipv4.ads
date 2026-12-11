------------------------------------------------------------------------------
--  NakedCore RFC 791 IPv4 & RFC 792 ICMP Parser and Builder                --
--  100% SPARK_Mode => On — Rejects malformed, truncated, fragmented, or    --
--  bad-checksum packets without memory corruption.                         --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Networking.IPv4
  with SPARK_Mode => On
is

   subtype Valid_IPv4_Hdr_Bytes is Positive range 20 .. 60;

   type IPv4_Header is record
      Header_Bytes  : Valid_IPv4_Hdr_Bytes := 20;
      Total_Length  : Positive             := 20;
      Protocol      : Byte                 := 0;
      TTL           : Byte                 := 64;
      Src_IP        : IPv4_Address         := Zero_IPv4;
      Dst_IP        : IPv4_Address         := Zero_IPv4;
      Payload_First : Positive             := 35;
      Payload_Len   : Natural              := 0;
   end record;

   procedure Parse_IPv4_Packet
     (Frame     : Frame_Buffer;
      Frame_Len : Frame_Length;
      Hdr       : out IPv4_Header;
      Status    : out Status_Code)
     with Post =>
       (if Status = Status_OK then
           Frame_Len >= Ethernet_Header_Bytes + Min_IPv4_Header_Bytes
           and then Hdr.Payload_First = Ethernet_Header_Bytes + Hdr.Header_Bytes + 1
           and then Hdr.Payload_First >= 35
           and then Hdr.Payload_First <= 75
           and then Hdr.Payload_Len <= Max_Frame_Bytes - 34
           and then Hdr.Payload_First - 1 + Hdr.Payload_Len <= Frame_Len);

   procedure Write_IPv4_Header
     (Frame        : in out Frame_Buffer;
      Payload_Len  : Natural;
      Ident        : Word_16;
      Protocol     : Byte;
      Src_IP       : IPv4_Address;
      Dst_IP       : IPv4_Address;
      Total_Frame  : out Frame_Length)
     with Pre  => Payload_Len <= Max_Frame_Bytes - (Ethernet_Header_Bytes + Min_IPv4_Header_Bytes),
          Post => Total_Frame = Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + Payload_Len;

   procedure Process_ICMP_Echo
     (Cfg         : Static_IPv4_Config;
      Frame       : Frame_Buffer;
      Frame_Len   : Frame_Length;
      Eth_Src_MAC : MAC_Address;
      IP_Hdr      : IPv4_Header;
      Out_Frame   : out Frame_Buffer;
      Out_Len     : out Frame_Length;
      Has_Reply   : out Boolean;
      Status      : out Status_Code)
     with Pre  => IP_Hdr.Payload_First >= 35
                  and then IP_Hdr.Payload_First <= Max_Frame_Bytes
                  and then IP_Hdr.Payload_Len <= Max_Frame_Bytes - 34
                  and then IP_Hdr.Payload_First - 1 + IP_Hdr.Payload_Len <= Frame_Len,
          Post => (if Has_Reply then Out_Len >= Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + ICMP_Min_Bytes
                   else Out_Len = 0);

end NakedCore.Networking.IPv4;
