------------------------------------------------------------------------------
--  NakedCore Standards-Compliant RFC 9293 TCP Protocol Engine              --
--  100% SPARK_Mode => On                                                   --
--    - Full 11-state RFC 9293 connection lifecycle                         --
--    - Passive Listen (3-way handshake via SYN_RECEIVED) & Active Connect  --
--    - Bounded connection table, bounded RX flow-control window, and       --
--      exponential-backoff retransmission timer                            --
--    - Verified protection against malformed headers & bad checksums       --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with NakedCore.Networking.IPv4; use NakedCore.Networking.IPv4;

package NakedCore.Networking.TCP
  with SPARK_Mode => On
is

   TCP_Flag_FIN : constant Byte := 16#01#;
   TCP_Flag_SYN : constant Byte := 16#02#;
   TCP_Flag_RST : constant Byte := 16#04#;
   TCP_Flag_PSH : constant Byte := 16#08#;
   TCP_Flag_ACK : constant Byte := 16#10#;

   Max_TCP_Listeners   : constant := 8;
   Max_TCP_Connections : constant := 12;
   RX_Window_Capacity  : constant := 4_096;

   subtype Listener_Slot   is Positive range 1 .. Max_TCP_Listeners;
   subtype Connection_ID   is Positive range 1 .. Max_TCP_Connections;
   subtype Optional_Conn   is Natural  range 0 .. Max_TCP_Connections;
   No_Connection : constant Optional_Conn := 0;

   subtype RX_Byte_Count is Natural  range 0 .. RX_Window_Capacity;
   subtype RX_Byte_Index is Positive range 1 .. RX_Window_Capacity;
   subtype TX_Byte_Count is Natural  range 0 .. Max_TCP_MSS;
   subtype TX_Byte_Index is Positive range 1 .. Max_TCP_MSS;

   type TCP_State is
     (TCP_Closed,
      TCP_Listen,
      TCP_Syn_Sent,
      TCP_Syn_Received,
      TCP_Established,
      TCP_Fin_Wait_1,
      TCP_Fin_Wait_2,
      TCP_Close_Wait,
      TCP_Closing,
      TCP_Last_Ack,
      TCP_Time_Wait);

   function Legal_TCP_Transition
     (From_S : TCP_State;
      To_S   : TCP_State) return Boolean
   is
     (case From_S is
         when TCP_Closed       =>
           To_S in TCP_Closed | TCP_Listen | TCP_Syn_Sent | TCP_Syn_Received,
         when TCP_Listen       =>
           To_S in TCP_Listen | TCP_Syn_Received | TCP_Closed,
         when TCP_Syn_Sent     =>
           To_S in TCP_Syn_Sent | TCP_Syn_Received | TCP_Established | TCP_Closed,
         when TCP_Syn_Received =>
           To_S in TCP_Syn_Received | TCP_Established | TCP_Fin_Wait_1 | TCP_Close_Wait | TCP_Closed,
         when TCP_Established  =>
           To_S in TCP_Established | TCP_Fin_Wait_1 | TCP_Close_Wait | TCP_Closed,
         when TCP_Fin_Wait_1   =>
           To_S in TCP_Fin_Wait_1 | TCP_Fin_Wait_2 | TCP_Closing | TCP_Time_Wait | TCP_Closed,
         when TCP_Fin_Wait_2   =>
           To_S in TCP_Fin_Wait_2 | TCP_Time_Wait | TCP_Closed,
         when TCP_Close_Wait   =>
           To_S in TCP_Close_Wait | TCP_Last_Ack | TCP_Closed,
         when TCP_Closing      =>
           To_S in TCP_Closing | TCP_Time_Wait | TCP_Closed,
         when TCP_Last_Ack     =>
           To_S in TCP_Last_Ack | TCP_Closed,
         when TCP_Time_Wait    =>
           To_S in TCP_Time_Wait | TCP_Closed);

   type TCP_Listener_Entry is record
      Active : Boolean     := False;
      Port   : Port_Number := 0;
   end record;

   type Listener_Table is array (Listener_Slot) of TCP_Listener_Entry;

   type TCP_Connection is record
      State            : TCP_State                    := TCP_Closed;
      Owner_Core       : Core_ID                      := 0;
      Tenant_ID        : Natural                      := 0;
      Local_Port       : Port_Number                  := 0;
      Remote_Port      : Port_Number                  := 0;
      Remote_IP        : IPv4_Address                 := Zero_IPv4;
      Remote_MAC       : MAC_Address                  := Zero_MAC;
      SND_UNA          : Word_32                      := 0;
      SND_NXT          : Word_32                      := 0;
      RCV_NXT          : Word_32                      := 0;
      Peer_Window      : Word_16                      := 4_096;
      Peer_FIN_Seen    : Boolean                      := False;
      Local_FIN_Sent   : Boolean                      := False;
      Last_Activity_Ms : Word_64                      := 0;
      RTO_Deadline_Ms  : Word_64                      := 0;
      RTO_Backoff_Ms   : Word_64                      := 250;
      Retransmits      : Natural                      := 0;
      RX_Used          : RX_Byte_Count                := 0;
      RX_Buf           : Byte_Array (RX_Byte_Index)   := (others => 0);
      TX_Data_Seq      : Word_32                      := 0;
      TX_Unacked_Len   : TX_Byte_Count                := 0;
      TX_Buf           : Byte_Array (TX_Byte_Index)   := (others => 0);
   end record;

   type Connection_Table is array (Connection_ID) of TCP_Connection;

   type TCP_Engine is record
      IP_Ident      : Word_16          := 1_000;
      ISN_Counter   : Word_32          := 16#1357_9BDF#;
      Active_Count  : Natural          := 0;
      Listeners     : Listener_Table   := (others => <>);
      Conns         : Connection_Table := (others => <>);
   end record;

   procedure Initialize (Eng : in out TCP_Engine)
     with Post =>
       (for all C in Connection_ID => Eng.Conns (C).State = TCP_Closed);

   procedure Listen
     (Eng    : in out TCP_Engine;
      Port   : Port_Number;
      Status : out Status_Code);

   procedure Connect
     (Eng         : in out TCP_Engine;
      Cfg         : Static_IPv4_Config;
      Remote_MAC  : MAC_Address;
      Remote_IP   : IPv4_Address;
      Local_Port  : Port_Number;
      Remote_Port : Port_Number;
      Now_Ms      : Word_64;
      Conn_Out    : out Connection_ID;
      Out_Frame   : out Frame_Buffer;
      Out_Len     : out Frame_Length;
      Has_Frame   : out Boolean;
      Status      : out Status_Code)
     with Post =>
       (if Status = Status_OK then
           Has_Frame
           and then Out_Len > 0
           and then Eng.Conns (Conn_Out).State = TCP_Syn_Sent
           and then Legal_TCP_Transition (Eng'Old.Conns (Conn_Out).State,
                                          Eng.Conns (Conn_Out).State)
        else
           not Has_Frame and then Out_Len = 0);

   procedure Process_Segment
     (Eng         : in out TCP_Engine;
      Cfg         : Static_IPv4_Config;
      Frame       : Frame_Buffer;
      Frame_Len   : Frame_Length;
      Eth_Src_MAC : MAC_Address;
      IP_Hdr      : IPv4_Header;
      Now_Ms      : Word_64;
      Active_Conn : out Optional_Conn;
      Out_Frame   : out Frame_Buffer;
      Out_Len     : out Frame_Length;
      Has_Reply   : out Boolean;
      Status      : out Status_Code)
     with Pre  => IP_Hdr.Payload_First >= 35
                  and then IP_Hdr.Payload_First <= Max_Frame_Bytes
                  and then IP_Hdr.Payload_Len <= Max_Frame_Bytes - 34
                  and then IP_Hdr.Payload_First - 1 + IP_Hdr.Payload_Len <= Frame_Len,
          Post =>
            (if Has_Reply then Out_Len >= Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + Min_TCP_Header_Bytes
             else Out_Len = 0)
            and then
            (for all C in Connection_ID =>
               Legal_TCP_Transition (Eng'Old.Conns (C).State,
                                     Eng.Conns (C).State));

   procedure Receive
     (Eng         : in out TCP_Engine;
      Conn        : Connection_ID;
      Dst_Buf     : out Byte_Array;
      Bytes_Read  : out Natural;
      EOF_Reached : out Boolean;
      Status      : out Status_Code)
     with Post => Bytes_Read <= Dst_Buf'Length
                  and then Eng.Conns (Conn).State = Eng'Old.Conns (Conn).State;

   procedure Send
     (Eng       : in out TCP_Engine;
      Cfg       : Static_IPv4_Config;
      Conn      : Connection_ID;
      Payload   : Byte_Array;
      Now_Ms    : Word_64;
      Out_Frame : out Frame_Buffer;
      Out_Len   : out Frame_Length;
      Has_Frame : out Boolean;
      Status    : out Status_Code)
     with Post =>
       (if Status = Status_OK then Has_Frame and then Out_Len > 0
        else not Has_Frame and then Out_Len = 0)
       and then Eng.Conns (Conn).State = Eng'Old.Conns (Conn).State;

   procedure Close
     (Eng       : in out TCP_Engine;
      Cfg       : Static_IPv4_Config;
      Conn      : Connection_ID;
      Now_Ms    : Word_64;
      Out_Frame : out Frame_Buffer;
      Out_Len   : out Frame_Length;
      Has_Frame : out Boolean;
      Status    : out Status_Code)
     with Post =>
       (if Has_Frame then Out_Len > 0 else Out_Len = 0)
       and then Legal_TCP_Transition (Eng'Old.Conns (Conn).State,
                                      Eng.Conns (Conn).State);

   procedure Sweep_Timers
     (Eng            : in out TCP_Engine;
      Cfg            : Static_IPv4_Config;
      Now_Ms         : Word_64;
      Out_Frame      : out Frame_Buffer;
      Out_Len        : out Frame_Length;
      Has_Retransmit : out Boolean)
     with Post =>
       (if Has_Retransmit then Out_Len > 0 else Out_Len = 0)
       and then
       (for all C in Connection_ID =>
          Legal_TCP_Transition (Eng'Old.Conns (C).State,
                                Eng.Conns (C).State));

end NakedCore.Networking.TCP;
