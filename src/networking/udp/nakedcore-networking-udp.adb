pragma SPARK_Mode (On);

with NakedCore.Networking.Ethernet;

package body NakedCore.Networking.UDP
  with SPARK_Mode => On
is

   procedure Initialize (Tbl : in out UDP_Table) is
   begin
      Tbl.Next_IP_Ident := 100;
      Tbl.Listeners     := (others => <>);
   end Initialize;

   procedure Bind_Port
     (Tbl    : in out UDP_Table;
      Port   : Port_Number;
      Status : out Status_Code)
   is
   begin
      if Port = 0 then
         Status := Status_Invalid_Argument;
         return;
      end if;

      for S in Endpoint_Slot loop
         if Tbl.Listeners (S).Active and then Tbl.Listeners (S).Port = Port then
            Status := Status_Already_Exists;
            return;
         end if;
      end loop;

      for S in Endpoint_Slot loop
         if not Tbl.Listeners (S).Active then
            Tbl.Listeners (S) :=
              (Active     => True,
               Port       => Port,
               Packets_Rx => 0,
               Bytes_Rx   => 0);
            Status := Status_OK;
            return;
         end if;
      end loop;

      Status := Status_Capacity_Reached;
   end Bind_Port;

   procedure Unbind_Port
     (Tbl    : in out UDP_Table;
      Port   : Port_Number;
      Status : out Status_Code)
   is
   begin
      for S in Endpoint_Slot loop
         if Tbl.Listeners (S).Active and then Tbl.Listeners (S).Port = Port then
            Tbl.Listeners (S) := (others => <>);
            Status := Status_OK;
            return;
         end if;
      end loop;
      Status := Status_Not_Found;
   end Unbind_Port;

   function Is_Port_Bound
     (Tbl  : UDP_Table;
      Port : Port_Number) return Boolean
   is
   begin
      for S in Endpoint_Slot loop
         if Tbl.Listeners (S).Active and then Tbl.Listeners (S).Port = Port then
            return True;
         end if;
      end loop;
      return False;
   end Is_Port_Bound;

   procedure Parse_Datagram
     (Tbl       : in out UDP_Table;
      Frame     : Frame_Buffer;
      Frame_Len : Frame_Length;
      IP_Hdr    : IPv4_Header;
      View      : out UDP_Datagram_View;
      Matched   : out Boolean;
      Status    : out Status_Code)
   is
      pragma Unreferenced (Frame_Len);
      U_Pos    : constant Positive := IP_Hdr.Payload_First;
      U_Avail  : constant Natural  := IP_Hdr.Payload_Len;
      UDP_Len  : Natural;
      Wire_Sum : Word_16;
   begin
      View    := (others => <>);
      Matched := False;

      if U_Avail < UDP_Header_Bytes then
         Status := Status_Malformed_Input;
         return;
      end if;

      UDP_Len := Natural (Read_BE16 (Frame, U_Pos + 4));
      if UDP_Len < UDP_Header_Bytes
        or else UDP_Len > U_Avail
        or else UDP_Len - UDP_Header_Bytes > Max_UDP_Payload_Bytes
      then
         Status := Status_Malformed_Input;
         return;
      end if;

      Wire_Sum := Read_BE16 (Frame, U_Pos + 6);
      if Wire_Sum /= 0 then
         if Transport_Checksum
              (Src_IP     => IP_Hdr.Src_IP,
               Dst_IP     => IP_Hdr.Dst_IP,
               Protocol   => IP_Proto_UDP,
               Buf        => Frame,
               First_Byte => U_Pos,
               Seg_Length => UDP_Len) /= 0
         then
            Status := Status_Checksum_Error;
            return;
         end if;
      end if;

      View.Src_IP        := IP_Hdr.Src_IP;
      View.Dst_IP        := IP_Hdr.Dst_IP;
      View.Src_Port      := Read_BE16 (Frame, U_Pos + 0);
      View.Dst_Port      := Read_BE16 (Frame, U_Pos + 2);
      View.Payload_First := U_Pos + UDP_Header_Bytes;
      View.Payload_Len   := UDP_Len - UDP_Header_Bytes;

      for S in Endpoint_Slot loop
         if Tbl.Listeners (S).Active
           and then Tbl.Listeners (S).Port = View.Dst_Port
         then
            Matched := True;
            if Tbl.Listeners (S).Packets_Rx < Word_64'Last then
               Tbl.Listeners (S).Packets_Rx := Tbl.Listeners (S).Packets_Rx + 1;
            end if;
            if Tbl.Listeners (S).Bytes_Rx <= Word_64'Last - Word_64 (View.Payload_Len) then
               Tbl.Listeners (S).Bytes_Rx :=
                 Tbl.Listeners (S).Bytes_Rx + Word_64 (View.Payload_Len);
            end if;
            exit;
         end if;
      end loop;

      Status := Status_OK;
   end Parse_Datagram;

   procedure Build_Datagram_Frame
     (Tbl       : in out UDP_Table;
      Cfg       : Static_IPv4_Config;
      Dst_MAC   : MAC_Address;
      Dst_IP    : IPv4_Address;
      Src_Port  : Port_Number;
      Dst_Port  : Port_Number;
      Payload   : Byte_Array;
      Out_Frame : out Frame_Buffer;
      Out_Len   : out Frame_Length;
      Status    : out Status_Code)
   is
      U_Pos   : constant Positive := Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + 1;
      P_Pos   : constant Positive := U_Pos + UDP_Header_Bytes;
      P_Len   : constant Natural  := Payload'Length;
      UDP_Len : Natural;
      Csum    : Word_16;
   begin
      Out_Frame := (others => 0);
      Out_Len   := 0;

      if Src_Port = 0 or else Dst_Port = 0
        or else P_Len > Max_UDP_Payload_Bytes
      then
         Status := Status_Invalid_Argument;
         return;
      end if;

      UDP_Len := UDP_Header_Bytes + P_Len;

      Ethernet.Write_Header (Out_Frame, Dst_MAC, Cfg.Local_MAC, EtherType_IPv4);

      if P_Len > 0 then
         for Off in 0 .. P_Len - 1 loop
            Out_Frame (P_Pos + Off) := Payload (Payload'First + Off);
         end loop;
      end if;

      Write_BE16 (Out_Frame, U_Pos + 0, Src_Port);
      Write_BE16 (Out_Frame, U_Pos + 2, Dst_Port);
      Write_BE16 (Out_Frame, U_Pos + 4, Word_16 (UDP_Len));
      Write_BE16 (Out_Frame, U_Pos + 6, 0);

      Csum := Transport_Checksum
        (Src_IP     => Cfg.Local_IP,
         Dst_IP     => Dst_IP,
         Protocol   => IP_Proto_UDP,
         Buf        => Out_Frame,
         First_Byte => U_Pos,
         Seg_Length => UDP_Len);
      if Csum = 0 then
         Csum := 16#FFFF#;
      end if;
      Write_BE16 (Out_Frame, U_Pos + 6, Csum);

      Tbl.Next_IP_Ident := Tbl.Next_IP_Ident + 1;
      Write_IPv4_Header
        (Frame       => Out_Frame,
         Payload_Len => UDP_Len,
         Ident       => Tbl.Next_IP_Ident,
         Protocol    => IP_Proto_UDP,
         Src_IP      => Cfg.Local_IP,
         Dst_IP      => Dst_IP,
         Total_Frame => Out_Len);

      Status := Status_OK;
   end Build_Datagram_Frame;

end NakedCore.Networking.UDP;
