------------------------------------------------------------------------------
--  NakedCore Modular Application-Facing Network Stack Coordinator          --
--  100% SPARK_Mode => On — Zero-heap static state & direct buffer views.   --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with NakedCore.Networking.ARP; use NakedCore.Networking.ARP;
with NakedCore.Networking.UDP; use NakedCore.Networking.UDP;
with NakedCore.Networking.TCP; use NakedCore.Networking.TCP;

package NakedCore.Networking.Stack
  with SPARK_Mode => On
is

   type Network_Event_Kind is
     (Event_None,
      Event_ARP_Handled,
      Event_ICMP_Echo_Handled,
      Event_UDP_Datagram,
      Event_TCP_Activity,
      Event_Dropped_Malformed);

   type Network_Event is record
      Kind        : Network_Event_Kind := Event_None;
      UDP_View    : UDP_Datagram_View  := (others => <>);
      TCP_Conn    : Optional_Conn      := No_Connection;
      Sender_MAC  : MAC_Address        := Zero_MAC;
   end record;

   type Network_Context is record
      Config         : Static_IPv4_Config := (others => <>);
      ARP            : ARP_Table          := (others => <>);
      UDP            : UDP_Table          := (others => <>);
      TCP            : TCP_Engine         := (others => <>);
      Frames_Rx      : Word_64            := 0;
      Frames_Tx      : Word_64            := 0;
      Dropped_Frames : Word_64            := 0;
   end record;

   procedure Initialize
     (Ctx       : in out Network_Context;
      Local_MAC : MAC_Address;
      Local_IP  : IPv4_Address := (10, 0, 2, 15);
      Netmask   : IPv4_Address := (255, 255, 255, 0);
      Gateway   : IPv4_Address := (10, 0, 2, 2));

   procedure Process_Inbound_Frame
     (Ctx       : in out Network_Context;
      Rx_Frame  : Frame_Buffer;
      Rx_Len    : Frame_Length;
      Now_Ms    : Word_64;
      Tx_Frame  : out Frame_Buffer;
      Tx_Len    : out Frame_Length;
      Has_Tx    : out Boolean;
      Event     : out Network_Event)
     with Post =>
       (if Has_Tx then Tx_Len > 0 else Tx_Len = 0)
       and then
       (if Event.Kind = Event_UDP_Datagram then
           Event.UDP_View.Payload_Len <= Max_UDP_Payload_Bytes
           and then Event.UDP_View.Payload_First - 1 + Event.UDP_View.Payload_Len <= Rx_Len);

end NakedCore.Networking.Stack;
