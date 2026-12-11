pragma SPARK_Mode (On);

with NakedCore.Networking.Ethernet; use NakedCore.Networking.Ethernet;
with NakedCore.Networking.IPv4;     use NakedCore.Networking.IPv4;

package body NakedCore.Networking.Stack
  with SPARK_Mode => On
is

   procedure Bump_Counter (Counter : in out Word_64) is
   begin
      if Counter < Word_64'Last then
         Counter := Counter + 1;
      end if;
   end Bump_Counter;

   procedure Initialize
     (Ctx       : in out Network_Context;
      Local_MAC : MAC_Address;
      Local_IP  : IPv4_Address := (10, 0, 2, 15);
      Netmask   : IPv4_Address := (255, 255, 255, 0);
      Gateway   : IPv4_Address := (10, 0, 2, 2))
   is
   begin
      Ctx.Config :=
        (Local_MAC   => Local_MAC,
         Local_IP    => Local_IP,
         Subnet_Mask => Netmask,
         Gateway_IP  => Gateway);
      NakedCore.Networking.ARP.Initialize (Ctx.ARP);
      NakedCore.Networking.UDP.Initialize (Ctx.UDP);
      NakedCore.Networking.TCP.Initialize (Ctx.TCP);
      Ctx.Frames_Rx      := 0;
      Ctx.Frames_Tx      := 0;
      Ctx.Dropped_Frames := 0;
   end Initialize;

   procedure Process_Inbound_Frame
     (Ctx      : in out Network_Context;
      Rx_Frame : Frame_Buffer;
      Rx_Len   : Frame_Length;
      Now_Ms   : Word_64;
      Tx_Frame : out Frame_Buffer;
      Tx_Len   : out Frame_Length;
      Has_Tx   : out Boolean;
      Event    : out Network_Event)
   is
      Eth_Hdr : Ethernet_Header;
      IP_Hdr  : IPv4_Header;
      St      : Status_Code;
      Matched : Boolean;
   begin
      Tx_Frame := (others => 0);
      Tx_Len   := 0;
      Has_Tx   := False;
      Event    := (others => <>);

      Bump_Counter (Ctx.Frames_Rx);

      Parse_Frame (Rx_Frame, Rx_Len, Eth_Hdr, St);
      if St /= Status_OK then
         Bump_Counter (Ctx.Dropped_Frames);
         Event.Kind := Event_Dropped_Malformed;
         return;
      end if;

      Event.Sender_MAC := Eth_Hdr.Src_MAC;

      if Eth_Hdr.EtherType = EtherType_ARP then
         Process_ARP_Frame
           (Tbl       => Ctx.ARP,
            Cfg       => Ctx.Config,
            Frame     => Rx_Frame,
            Frame_Len => Rx_Len,
            Now_Ms    => Now_Ms,
            Out_Frame => Tx_Frame,
            Out_Len   => Tx_Len,
            Has_Reply => Has_Tx,
            Status    => St);
         if St = Status_OK then
            if Has_Tx then
               Bump_Counter (Ctx.Frames_Tx);
            end if;
            Event.Kind := Event_ARP_Handled;
         else
            Bump_Counter (Ctx.Dropped_Frames);
            Event.Kind := Event_Dropped_Malformed;
         end if;
         return;
      end if;

      if Eth_Hdr.EtherType /= EtherType_IPv4 then
         return;
      end if;

      Parse_IPv4_Packet (Rx_Frame, Rx_Len, IP_Hdr, St);
      if St /= Status_OK then
         Bump_Counter (Ctx.Dropped_Frames);
         Event.Kind := Event_Dropped_Malformed;
         return;
      end if;

      --  Opportunistically refresh ARP table from valid same-link IPv4 sender
      Learn_Mapping (Ctx.ARP, IP_Hdr.Src_IP, Eth_Hdr.Src_MAC, Now_Ms);

      if IP_Hdr.Protocol = IP_Proto_ICMP then
         Process_ICMP_Echo
           (Cfg         => Ctx.Config,
            Frame       => Rx_Frame,
            Frame_Len   => Rx_Len,
            Eth_Src_MAC => Eth_Hdr.Src_MAC,
            IP_Hdr      => IP_Hdr,
            Out_Frame   => Tx_Frame,
            Out_Len     => Tx_Len,
            Has_Reply   => Has_Tx,
            Status      => St);
         if St = Status_OK then
            if Has_Tx then
               Bump_Counter (Ctx.Frames_Tx);
            end if;
            Event.Kind := Event_ICMP_Echo_Handled;
         else
            Bump_Counter (Ctx.Dropped_Frames);
            Event.Kind := Event_Dropped_Malformed;
         end if;

      elsif IP_Hdr.Protocol = IP_Proto_UDP then
         Parse_Datagram
           (Tbl       => Ctx.UDP,
            Frame     => Rx_Frame,
            Frame_Len => Rx_Len,
            IP_Hdr    => IP_Hdr,
            View      => Event.UDP_View,
            Matched   => Matched,
            Status    => St);
         if St = Status_OK then
            if Matched then
               Event.Kind := Event_UDP_Datagram;
            end if;
         else
            Bump_Counter (Ctx.Dropped_Frames);
            Event.Kind := Event_Dropped_Malformed;
         end if;

      elsif IP_Hdr.Protocol = IP_Proto_TCP then
         Process_Segment
           (Eng         => Ctx.TCP,
            Cfg         => Ctx.Config,
            Frame       => Rx_Frame,
            Frame_Len   => Rx_Len,
            Eth_Src_MAC => Eth_Hdr.Src_MAC,
            IP_Hdr      => IP_Hdr,
            Now_Ms      => Now_Ms,
            Active_Conn => Event.TCP_Conn,
            Out_Frame   => Tx_Frame,
            Out_Len     => Tx_Len,
            Has_Reply   => Has_Tx,
            Status      => St);
         if St = Status_OK or else St = Status_Capacity_Reached then
            if Has_Tx then
               Bump_Counter (Ctx.Frames_Tx);
            end if;
            Event.Kind := Event_TCP_Activity;
         else
            Bump_Counter (Ctx.Dropped_Frames);
            Event.Kind := Event_Dropped_Malformed;
         end if;
      end if;
   end Process_Inbound_Frame;

end NakedCore.Networking.Stack;
