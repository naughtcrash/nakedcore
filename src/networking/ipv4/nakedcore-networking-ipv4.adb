pragma SPARK_Mode (On);

with NakedCore.Networking.Ethernet;

package body NakedCore.Networking.IPv4
  with SPARK_Mode => On
is

   procedure Parse_IPv4_Packet
     (Frame     : Frame_Buffer;
      Frame_Len : Frame_Length;
      Hdr       : out IPv4_Header;
      Status    : out Status_Code)
   is
      IP_Pos     : constant Positive := Ethernet_Header_Bytes + 1;
      Ver_IHL    : Byte;
      Version    : Byte;
      IHL_Words  : Byte;
      Hdr_Len    : Natural;
      Total_Len  : Natural;
      Flags_Frag : Word_16;
   begin
      Hdr := (others => <>);

      if Frame_Len < Ethernet_Header_Bytes + Min_IPv4_Header_Bytes then
         Status := Status_Malformed_Input;
         return;
      end if;

      Ver_IHL   := Frame (IP_Pos);
      Version   := Shift_Right (Ver_IHL, 4);
      IHL_Words := Ver_IHL and 16#0F#;

      if Version /= 4 or else IHL_Words < 5 then
         Status := Status_Malformed_Input;
         return;
      end if;

      Hdr_Len := Natural (IHL_Words) * 4;
      if Frame_Len < Ethernet_Header_Bytes + Hdr_Len then
         Status := Status_Malformed_Input;
         return;
      end if;

      Total_Len := Natural (Read_BE16 (Frame, IP_Pos + 2));
      if Total_Len < Hdr_Len
        or else Ethernet_Header_Bytes + Total_Len > Frame_Len
      then
         Status := Status_Malformed_Input;
         return;
      end if;

      --  Reject IPv4 fragments (More-Fragments bit 0x2000 or Frag_Offset 0x1FFF)
      Flags_Frag := Read_BE16 (Frame, IP_Pos + 6);
      if (Flags_Frag and 16#3FFF#) /= 0 then
         Status := Status_Malformed_Input;
         return;
      end if;

      if Internet_Checksum (Frame, IP_Pos, Hdr_Len) /= 0 then
         Status := Status_Checksum_Error;
         return;
      end if;

      Hdr.Header_Bytes := Hdr_Len;
      Hdr.Total_Length := Total_Len;
      Hdr.TTL          := Frame (IP_Pos + 8);
      Hdr.Protocol     := Frame (IP_Pos + 9);

      for I in 0 .. 3 loop
         Hdr.Src_IP (1 + I) := Frame (IP_Pos + 12 + I);
         Hdr.Dst_IP (1 + I) := Frame (IP_Pos + 16 + I);
      end loop;

      Hdr.Payload_First := Ethernet_Header_Bytes + Hdr_Len + 1;
      Hdr.Payload_Len   := Total_Len - Hdr_Len;
      Status            := Status_OK;
   end Parse_IPv4_Packet;

   procedure Write_IPv4_Header
     (Frame       : in out Frame_Buffer;
      Payload_Len : Natural;
      Ident       : Word_16;
      Protocol    : Byte;
      Src_IP      : IPv4_Address;
      Dst_IP      : IPv4_Address;
      Total_Frame : out Frame_Length)
   is
      IP_Pos  : constant Positive := Ethernet_Header_Bytes + 1;
      IP_Tot  : constant Word_16  := Word_16 (Min_IPv4_Header_Bytes + Payload_Len);
      Csum    : Word_16;
   begin
      Frame (IP_Pos + 0) := 16#45#; --  IPv4, IHL = 5 (20 bytes)
      Frame (IP_Pos + 1) := 16#00#; --  DSCP / ECN
      Write_BE16 (Frame, IP_Pos + 2, IP_Tot);
      Write_BE16 (Frame, IP_Pos + 4, Ident);
      Write_BE16 (Frame, IP_Pos + 6, 16#4000#); --  Don't Fragment
      Frame (IP_Pos + 8) := 64;     --  TTL
      Frame (IP_Pos + 9) := Protocol;
      Write_BE16 (Frame, IP_Pos + 10, 0);

      for I in 0 .. 3 loop
         Frame (IP_Pos + 12 + I) := Src_IP (1 + I);
         Frame (IP_Pos + 16 + I) := Dst_IP (1 + I);
      end loop;

      Csum := Internet_Checksum (Frame, IP_Pos, Min_IPv4_Header_Bytes);
      Write_BE16 (Frame, IP_Pos + 10, Csum);
      Total_Frame := Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + Payload_Len;
   end Write_IPv4_Header;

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
   is
      pragma Unreferenced (Frame_Len);
      P_First   : constant Positive := IP_Hdr.Payload_First;
      P_Len     : constant Natural  := IP_Hdr.Payload_Len;
      Reply_Pos : constant Positive := Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + 1;
      ICMP_Csum : Word_16;
   begin
      Out_Frame := (others => 0);
      Out_Len   := 0;
      Has_Reply := False;

      if IP_Hdr.Dst_IP /= Cfg.Local_IP then
         Status := Status_OK;
         return;
      end if;

      if P_Len < ICMP_Min_Bytes
        or else P_Len > Max_Frame_Bytes - (Ethernet_Header_Bytes + Min_IPv4_Header_Bytes)
      then
         Status := Status_Malformed_Input;
         return;
      end if;

      if Internet_Checksum (Frame, P_First, P_Len) /= 0 then
         Status := Status_Checksum_Error;
         return;
      end if;

      --  ICMP Echo Request: Type = 8, Code = 0
      if Frame (P_First) /= 8 or else Frame (P_First + 1) /= 0 then
         Status := Status_OK;
         return;
      end if;

      Ethernet.Write_Header (Out_Frame, Eth_Src_MAC, Cfg.Local_MAC, EtherType_IPv4);

      for Off in 0 .. P_Len - 1 loop
         Out_Frame (Reply_Pos + Off) := Frame (P_First + Off);
      end loop;

      Out_Frame (Reply_Pos + 0) := 0; --  Type 0 = Echo Reply
      Out_Frame (Reply_Pos + 1) := 0;
      Write_BE16 (Out_Frame, Reply_Pos + 2, 0);

      ICMP_Csum := Internet_Checksum (Out_Frame, Reply_Pos, P_Len);
      Write_BE16 (Out_Frame, Reply_Pos + 2, ICMP_Csum);

      Write_IPv4_Header
        (Frame       => Out_Frame,
         Payload_Len => P_Len,
         Ident       => 1,
         Protocol    => IP_Proto_ICMP,
         Src_IP      => Cfg.Local_IP,
         Dst_IP      => IP_Hdr.Src_IP,
         Total_Frame => Out_Len);

      Has_Reply := True;
      Status    := Status_OK;
   end Process_ICMP_Echo;

end NakedCore.Networking.IPv4;
