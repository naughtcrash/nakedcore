pragma SPARK_Mode (On);

with NakedCore.Networking.Ethernet;

package body NakedCore.Networking.TCP
  with SPARK_Mode => On
is

   Max_Retransmissions : constant := 5;
   Time_Wait_Duration  : constant Word_64 := 2_000;
   Syn_Rcvd_Timeout    : constant Word_64 := 5_000;
   Idle_Conn_Timeout   : constant Word_64 := 60_000;

   function Seq_LT (A, B : Word_32) return Boolean is
     (((A - B) and 16#8000_0000#) /= 0);

   function Seq_LEQ (A, B : Word_32) return Boolean is
     (A = B or else Seq_LT (A, B));

   procedure Reset_Conn_Slot (Slot : in out TCP_Connection)
     with Post => Slot.State = TCP_Closed
   is
   begin
      Slot.State            := TCP_Closed;
      Slot.Owner_Core       := 0;
      Slot.Tenant_ID        := 0;
      Slot.Local_Port       := 0;
      Slot.Remote_Port      := 0;
      Slot.Remote_IP        := Zero_IPv4;
      Slot.Remote_MAC       := Zero_MAC;
      Slot.SND_UNA          := 0;
      Slot.SND_NXT          := 0;
      Slot.RCV_NXT          := 0;
      Slot.Peer_Window      := 4_096;
      Slot.Peer_FIN_Seen    := False;
      Slot.Local_FIN_Sent   := False;
      Slot.Last_Activity_Ms := 0;
      Slot.RTO_Deadline_Ms  := 0;
      Slot.RTO_Backoff_Ms   := 250;
      Slot.Retransmits      := 0;
      Slot.RX_Used          := 0;
      Slot.RX_Buf           := (others => 0);
      Slot.TX_Data_Seq      := 0;
      Slot.TX_Unacked_Len   := 0;
      Slot.TX_Buf           := (others => 0);
   end Reset_Conn_Slot;

   procedure Build_TCP_Segment
     (IP_Ident    : in out Word_16;
      Cfg         : Static_IPv4_Config;
      Dst_MAC     : MAC_Address;
      Dst_IP      : IPv4_Address;
      Src_Port    : Port_Number;
      Dst_Port    : Port_Number;
      Seq_Num     : Word_32;
      Ack_Num     : Word_32;
      Flags       : Byte;
      Window_Size : Word_16;
      Payload     : Byte_Array;
      Payload_Len : Natural;
      Out_Frame   : out Frame_Buffer;
      Out_Len     : out Frame_Length)
     with Pre  => Payload_Len <= Payload'Length
                  and then Payload_Len <= Max_TCP_MSS,
          Post => Out_Len = Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + Min_TCP_Header_Bytes + Payload_Len
   is
      T_Pos   : constant Positive := Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + 1;
      P_Pos   : constant Positive := T_Pos + Min_TCP_Header_Bytes;
      TCP_Len : constant Positive := Min_TCP_Header_Bytes + Payload_Len;
      Csum    : Word_16;
   begin
      Out_Frame := (others => 0);
      Ethernet.Write_Header (Out_Frame, Dst_MAC, Cfg.Local_MAC, EtherType_IPv4);

      Write_BE16 (Out_Frame, T_Pos + 0, Src_Port);
      Write_BE16 (Out_Frame, T_Pos + 2, Dst_Port);
      Write_BE32 (Out_Frame, T_Pos + 4, Seq_Num);
      Write_BE32 (Out_Frame, T_Pos + 8, Ack_Num);
      Out_Frame (T_Pos + 12) := 16#50#; --  Data offset = 5 (20 bytes)
      Out_Frame (T_Pos + 13) := Flags;
      Write_BE16 (Out_Frame, T_Pos + 14, Window_Size);
      Write_BE16 (Out_Frame, T_Pos + 16, 0);
      Write_BE16 (Out_Frame, T_Pos + 18, 0);

      if Payload_Len > 0 then
         for Off in 0 .. Payload_Len - 1 loop
            Out_Frame (P_Pos + Off) := Payload (Payload'First + Off);
         end loop;
      end if;

      Csum := Transport_Checksum
        (Src_IP     => Cfg.Local_IP,
         Dst_IP     => Dst_IP,
         Protocol   => IP_Proto_TCP,
         Buf        => Out_Frame,
         First_Byte => T_Pos,
         Seg_Length => TCP_Len);
      Write_BE16 (Out_Frame, T_Pos + 16, Csum);

      IP_Ident := IP_Ident + 1;
      Write_IPv4_Header
        (Frame       => Out_Frame,
         Payload_Len => TCP_Len,
         Ident       => IP_Ident,
         Protocol    => IP_Proto_TCP,
         Src_IP      => Cfg.Local_IP,
         Dst_IP      => Dst_IP,
         Total_Frame => Out_Len);
   end Build_TCP_Segment;

   function Advertised_Window (C : TCP_Connection) return Word_16 is
     (Word_16 (RX_Window_Capacity - C.RX_Used));

   function Safe_Deadline (Now_Ms, Delta_Ms : Word_64) return Word_64 is
     (if Now_Ms <= Word_64'Last - Delta_Ms then Now_Ms + Delta_Ms else Word_64'Last);

   function Next_ISN (Eng : TCP_Engine; Now_Ms : Word_64) return Word_32 is
     (Eng.ISN_Counter + Word_32 (Now_Ms and 16#FFFF_FFFF#) * 64_007 + 16#0102_0305#);

   procedure Initialize (Eng : in out TCP_Engine) is
   begin
      Eng.IP_Ident     := 1_000;
      Eng.ISN_Counter  := 16#1357_9BDF#;
      Eng.Active_Count := 0;
      Eng.Listeners    := (others => <>);
      for C in Connection_ID loop
         pragma Loop_Invariant
           (for all K in 1 .. C - 1 => Eng.Conns (K).State = TCP_Closed);
         Reset_Conn_Slot (Eng.Conns (C));
      end loop;
   end Initialize;

   procedure Listen
     (Eng    : in out TCP_Engine;
      Port   : Port_Number;
      Status : out Status_Code)
   is
   begin
      if Port = 0 then
         Status := Status_Invalid_Argument;
         return;
      end if;

      for L in Listener_Slot loop
         if Eng.Listeners (L).Active and then Eng.Listeners (L).Port = Port then
            Status := Status_Already_Exists;
            return;
         end if;
      end loop;

      for L in Listener_Slot loop
         if not Eng.Listeners (L).Active then
            Eng.Listeners (L) := (Active => True, Port => Port);
            Status := Status_OK;
            return;
         end if;
      end loop;

      Status := Status_Capacity_Reached;
   end Listen;

   function Is_Listening (Eng : TCP_Engine; Port : Port_Number) return Boolean is
   begin
      for L in Listener_Slot loop
         if Eng.Listeners (L).Active and then Eng.Listeners (L).Port = Port then
            return True;
         end if;
      end loop;
      return False;
   end Is_Listening;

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
   is
      Empty_Buf : constant Byte_Array (1 .. 1) := (1 => 0);
      ISS       : Word_32;
   begin
      Conn_Out  := 1;
      Out_Frame := (others => 0);
      Out_Len   := 0;
      Has_Frame := False;

      if Local_Port = 0 or else Remote_Port = 0 or else Remote_IP = Zero_IPv4 then
         Status := Status_Invalid_Argument;
         return;
      end if;

      for C in Connection_ID loop
         if Eng.Conns (C).State = TCP_Closed then
            ISS             := Next_ISN (Eng, Now_Ms);
            Eng.ISN_Counter := ISS;

            Reset_Conn_Slot (Eng.Conns (C));
            Eng.Conns (C).State            := TCP_Syn_Sent;
            Eng.Conns (C).Local_Port       := Local_Port;
            Eng.Conns (C).Remote_Port      := Remote_Port;
            Eng.Conns (C).Remote_IP        := Remote_IP;
            Eng.Conns (C).Remote_MAC       := Remote_MAC;
            Eng.Conns (C).SND_UNA          := ISS;
            Eng.Conns (C).SND_NXT          := ISS + 1;
            Eng.Conns (C).Last_Activity_Ms := Now_Ms;
            Eng.Conns (C).RTO_Backoff_Ms   := 250;
            Eng.Conns (C).RTO_Deadline_Ms  := Safe_Deadline (Now_Ms, 250);

            Build_TCP_Segment
              (IP_Ident    => Eng.IP_Ident,
               Cfg         => Cfg,
               Dst_MAC     => Remote_MAC,
               Dst_IP      => Remote_IP,
               Src_Port    => Local_Port,
               Dst_Port    => Remote_Port,
               Seq_Num     => ISS,
               Ack_Num     => 0,
               Flags       => TCP_Flag_SYN,
               Window_Size => Word_16 (RX_Window_Capacity),
               Payload     => Empty_Buf,
               Payload_Len => 0,
               Out_Frame   => Out_Frame,
               Out_Len     => Out_Len);

            Conn_Out  := C;
            Has_Frame := True;
            Status    := Status_OK;
            return;
         end if;
      end loop;

      Status := Status_Capacity_Reached;
   end Connect;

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
   is
      pragma Unreferenced (Frame_Len);
      Empty_Buf  : constant Byte_Array (1 .. 1) := (1 => 0);
      T_Pos      : constant Positive := IP_Hdr.Payload_First;
      T_Avail    : constant Natural  := IP_Hdr.Payload_Len;
      Src_Port   : Port_Number;
      Dst_Port   : Port_Number;
      Seq_Num    : Word_32;
      Ack_Num    : Word_32;
      Data_Words : Byte;
      Hdr_Bytes  : Natural;
      Flags      : Byte;
      Peer_Wnd   : Word_16;
      Seg_First  : Positive;
      Seg_Len    : Natural;
      Has_SYN    : Boolean;
      Has_ACK    : Boolean;
      Has_FIN    : Boolean;
      Has_RST    : Boolean;
      Match_ID   : Optional_Conn := No_Connection;
   begin
      Active_Conn := No_Connection;
      Out_Frame   := (others => 0);
      Out_Len     := 0;
      Has_Reply   := False;

      if IP_Hdr.Dst_IP /= Cfg.Local_IP then
         Status := Status_OK;
         return;
      end if;

      if T_Avail < Min_TCP_Header_Bytes then
         Status := Status_Malformed_Input;
         return;
      end if;

      Data_Words := Shift_Right (Frame (T_Pos + 12), 4);
      if Data_Words < 5 then
         Status := Status_Malformed_Input;
         return;
      end if;

      Hdr_Bytes := Natural (Data_Words) * 4;
      if T_Avail < Hdr_Bytes then
         Status := Status_Malformed_Input;
         return;
      end if;

      if Transport_Checksum
           (Src_IP     => IP_Hdr.Src_IP,
            Dst_IP     => IP_Hdr.Dst_IP,
            Protocol   => IP_Proto_TCP,
            Buf        => Frame,
            First_Byte => T_Pos,
            Seg_Length => T_Avail) /= 0
      then
         Status := Status_Checksum_Error;
         return;
      end if;

      Src_Port  := Read_BE16 (Frame, T_Pos + 0);
      Dst_Port  := Read_BE16 (Frame, T_Pos + 2);
      Seq_Num   := Read_BE32 (Frame, T_Pos + 4);
      Ack_Num   := Read_BE32 (Frame, T_Pos + 8);
      Flags     := Frame (T_Pos + 13);
      Peer_Wnd  := Read_BE16 (Frame, T_Pos + 14);
      Seg_First := T_Pos + Hdr_Bytes;
      Seg_Len   := T_Avail - Hdr_Bytes;

      if Src_Port = 0 or else Dst_Port = 0 then
         Status := Status_Malformed_Input;
         return;
      end if;

      Has_FIN := (Flags and TCP_Flag_FIN) /= 0;
      Has_SYN := (Flags and TCP_Flag_SYN) /= 0;
      Has_RST := (Flags and TCP_Flag_RST) /= 0;
      Has_ACK := (Flags and TCP_Flag_ACK) /= 0;

      if Has_SYN and then Has_FIN then
         --  Illegal SYN+FIN Christmas-tree combination
         Status := Status_Malformed_Input;
         return;
      end if;

      --  1. Match existing 4-tuple connection
      for C in Connection_ID loop
         if Eng.Conns (C).State /= TCP_Closed
           and then Eng.Conns (C).Local_Port = Dst_Port
           and then Eng.Conns (C).Remote_Port = Src_Port
           and then Eng.Conns (C).Remote_IP = IP_Hdr.Src_IP
         then
            Match_ID := C;
            exit;
         end if;
      end loop;

      --  2. No existing 4-tuple: handle passive LISTEN or send RFC RST
      if Match_ID = No_Connection then
         if Has_RST then
            Status := Status_OK;
            return;
         end if;

         if Is_Listening (Eng, Dst_Port) and then Has_SYN and then not Has_ACK then
            for C in Connection_ID loop
               if Eng.Conns (C).State = TCP_Closed then
                  declare
                     ISS : constant Word_32 := Next_ISN (Eng, Now_Ms);
                  begin
                     Eng.ISN_Counter := ISS;
                     Reset_Conn_Slot (Eng.Conns (C));
                     Eng.Conns (C).State            := TCP_Syn_Received;
                     Eng.Conns (C).Local_Port       := Dst_Port;
                     Eng.Conns (C).Remote_Port      := Src_Port;
                     Eng.Conns (C).Remote_IP        := IP_Hdr.Src_IP;
                     Eng.Conns (C).Remote_MAC       := Eth_Src_MAC;
                     Eng.Conns (C).SND_UNA          := ISS;
                     Eng.Conns (C).SND_NXT          := ISS + 1;
                     Eng.Conns (C).RCV_NXT          := Seq_Num + 1;
                     Eng.Conns (C).Peer_Window      := Peer_Wnd;
                     Eng.Conns (C).Last_Activity_Ms := Now_Ms;
                     Eng.Conns (C).RTO_Backoff_Ms   := 250;
                     Eng.Conns (C).RTO_Deadline_Ms  := Safe_Deadline (Now_Ms, 250);

                     Build_TCP_Segment
                       (IP_Ident    => Eng.IP_Ident,
                        Cfg         => Cfg,
                        Dst_MAC     => Eth_Src_MAC,
                        Dst_IP      => IP_Hdr.Src_IP,
                        Src_Port    => Dst_Port,
                        Dst_Port    => Src_Port,
                        Seq_Num     => ISS,
                        Ack_Num     => Seq_Num + 1,
                        Flags       => TCP_Flag_SYN or TCP_Flag_ACK,
                        Window_Size => Word_16 (RX_Window_Capacity),
                        Payload     => Empty_Buf,
                        Payload_Len => 0,
                        Out_Frame   => Out_Frame,
                        Out_Len     => Out_Len);
                     Active_Conn := C;
                     Has_Reply   := True;
                     Status      := Status_OK;
                     return;
                  end;
               end if;
            end loop;

            Status := Status_Capacity_Reached;
            return;
         end if;

         --  Closed/unmatched port: reply with RFC 9293 RST
         declare
            RST_Seq   : constant Word_32 := (if Has_ACK then Ack_Num else 0);
            RST_Ack   : constant Word_32 :=
              Seq_Num + Word_32 (Seg_Len) + (if Has_SYN or Has_FIN then 1 else 0);
            RST_Flags : constant Byte :=
              (if Has_ACK then TCP_Flag_RST else TCP_Flag_RST or TCP_Flag_ACK);
         begin
            Build_TCP_Segment
              (IP_Ident    => Eng.IP_Ident,
               Cfg         => Cfg,
               Dst_MAC     => Eth_Src_MAC,
               Dst_IP      => IP_Hdr.Src_IP,
               Src_Port    => Dst_Port,
               Dst_Port    => Src_Port,
               Seq_Num     => RST_Seq,
               Ack_Num     => RST_Ack,
               Flags       => RST_Flags,
               Window_Size => 0,
               Payload     => Empty_Buf,
               Payload_Len => 0,
               Out_Frame   => Out_Frame,
               Out_Len     => Out_Len);
            Has_Reply := True;
            Status    := Status_OK;
            return;
         end;
      end if;

      --  3. Matched active connection Match_ID
      declare
         ID        : constant Connection_ID := Match_ID;
         Cur_State : constant TCP_State     := Eng.Conns (ID).State;
      begin
         Active_Conn := ID;
         Eng.Conns (ID).Remote_MAC       := Eth_Src_MAC;
         Eng.Conns (ID).Peer_Window      := Peer_Wnd;
         Eng.Conns (ID).Last_Activity_Ms := Now_Ms;

         --  3a. SYN_SENT state (active outbound Connect)
         if Cur_State = TCP_Syn_Sent then
            if Has_ACK then
               if Seq_LEQ (Ack_Num, Eng.Conns (ID).SND_UNA)
                 or else Seq_LT (Eng.Conns (ID).SND_NXT, Ack_Num)
               then
                  if not Has_RST then
                     Build_TCP_Segment
                       (IP_Ident    => Eng.IP_Ident,
                        Cfg         => Cfg,
                        Dst_MAC     => Eth_Src_MAC,
                        Dst_IP      => IP_Hdr.Src_IP,
                        Src_Port    => Dst_Port,
                        Dst_Port    => Src_Port,
                        Seq_Num     => Ack_Num,
                        Ack_Num     => 0,
                        Flags       => TCP_Flag_RST,
                        Window_Size => 0,
                        Payload     => Empty_Buf,
                        Payload_Len => 0,
                        Out_Frame   => Out_Frame,
                        Out_Len     => Out_Len);
                     Has_Reply := True;
                  end if;
                  Status := Status_OK;
                  return;
               end if;
            end if;

            if Has_RST then
               if Has_ACK then
                  Reset_Conn_Slot (Eng.Conns (ID));
               end if;
               Status := Status_OK;
               return;
            end if;

            if Has_SYN then
               Eng.Conns (ID).RCV_NXT := Seq_Num + 1;
               if Has_ACK then
                  Eng.Conns (ID).SND_UNA        := Ack_Num;
                  Eng.Conns (ID).RTO_Deadline_Ms := 0;
                  Eng.Conns (ID).Retransmits    := 0;
                  Eng.Conns (ID).State          := TCP_Established;

                  Build_TCP_Segment
                    (IP_Ident    => Eng.IP_Ident,
                     Cfg         => Cfg,
                     Dst_MAC     => Eth_Src_MAC,
                     Dst_IP      => IP_Hdr.Src_IP,
                     Src_Port    => Dst_Port,
                     Dst_Port    => Src_Port,
                     Seq_Num     => Eng.Conns (ID).SND_NXT,
                     Ack_Num     => Eng.Conns (ID).RCV_NXT,
                     Flags       => TCP_Flag_ACK,
                     Window_Size => Advertised_Window (Eng.Conns (ID)),
                     Payload     => Empty_Buf,
                     Payload_Len => 0,
                     Out_Frame   => Out_Frame,
                     Out_Len     => Out_Len);
                  Has_Reply := True;
               else
                  --  Simultaneous open per RFC 9293: SYN_SENT -> SYN_RECEIVED
                  Eng.Conns (ID).State := TCP_Syn_Received;
                  Build_TCP_Segment
                    (IP_Ident    => Eng.IP_Ident,
                     Cfg         => Cfg,
                     Dst_MAC     => Eth_Src_MAC,
                     Dst_IP      => IP_Hdr.Src_IP,
                     Src_Port    => Dst_Port,
                     Dst_Port    => Src_Port,
                     Seq_Num     => Eng.Conns (ID).SND_UNA,
                     Ack_Num     => Eng.Conns (ID).RCV_NXT,
                     Flags       => TCP_Flag_SYN or TCP_Flag_ACK,
                     Window_Size => Advertised_Window (Eng.Conns (ID)),
                     Payload     => Empty_Buf,
                     Payload_Len => 0,
                     Out_Frame   => Out_Frame,
                     Out_Len     => Out_Len);
                  Has_Reply := True;
               end if;
            end if;

            Status := Status_OK;
            return;
         end if;

         --  3b. All synchronized / post-SYN states
         if Has_RST then
            if Seq_Num = Eng.Conns (ID).RCV_NXT then
               Reset_Conn_Slot (Eng.Conns (ID));
            end if;
            Status := Status_OK;
            return;
         end if;

         --  Retransmitted SYN in SYN_RECEIVED: re-send SYN|ACK
         if Cur_State = TCP_Syn_Received and then Has_SYN and then not Has_ACK
           and then Seq_Num + 1 = Eng.Conns (ID).RCV_NXT
         then
            Build_TCP_Segment
              (IP_Ident    => Eng.IP_Ident,
               Cfg         => Cfg,
               Dst_MAC     => Eth_Src_MAC,
               Dst_IP      => IP_Hdr.Src_IP,
               Src_Port    => Dst_Port,
               Dst_Port    => Src_Port,
               Seq_Num     => Eng.Conns (ID).SND_UNA,
               Ack_Num     => Eng.Conns (ID).RCV_NXT,
               Flags       => TCP_Flag_SYN or TCP_Flag_ACK,
               Window_Size => Advertised_Window (Eng.Conns (ID)),
               Payload     => Empty_Buf,
               Payload_Len => 0,
               Out_Frame   => Out_Frame,
               Out_Len     => Out_Len);
            Has_Reply := True;
            Status    := Status_OK;
            return;
         end if;

         --  Unexpected SYN in synchronized state -> challenge ACK
         if Has_SYN or else not Has_ACK then
            Build_TCP_Segment
              (IP_Ident    => Eng.IP_Ident,
               Cfg         => Cfg,
               Dst_MAC     => Eth_Src_MAC,
               Dst_IP      => IP_Hdr.Src_IP,
               Src_Port    => Dst_Port,
               Dst_Port    => Src_Port,
               Seq_Num     => Eng.Conns (ID).SND_NXT,
               Ack_Num     => Eng.Conns (ID).RCV_NXT,
               Flags       => TCP_Flag_ACK,
               Window_Size => Advertised_Window (Eng.Conns (ID)),
               Payload     => Empty_Buf,
               Payload_Len => 0,
               Out_Frame   => Out_Frame,
               Out_Len     => Out_Len);
            Has_Reply := True;
            Status    := Status_OK;
            return;
         end if;

         --  Validate ACK progression
         if Cur_State = TCP_Syn_Received then
            if Ack_Num = Eng.Conns (ID).SND_NXT then
               Eng.Conns (ID).SND_UNA         := Ack_Num;
               Eng.Conns (ID).RTO_Deadline_Ms := 0;
               Eng.Conns (ID).Retransmits     := 0;
               Eng.Conns (ID).State           := TCP_Established;
            else
               Build_TCP_Segment
                 (IP_Ident    => Eng.IP_Ident,
                  Cfg         => Cfg,
                  Dst_MAC     => Eth_Src_MAC,
                  Dst_IP      => IP_Hdr.Src_IP,
                  Src_Port    => Dst_Port,
                  Dst_Port    => Src_Port,
                  Seq_Num     => Ack_Num,
                  Ack_Num     => 0,
                  Flags       => TCP_Flag_RST,
                  Window_Size => 0,
                  Payload     => Empty_Buf,
                  Payload_Len => 0,
                  Out_Frame   => Out_Frame,
                  Out_Len     => Out_Len);
               Has_Reply := True;
               Status    := Status_OK;
               return;
            end if;
         else
            if Seq_LT (Eng.Conns (ID).SND_UNA, Ack_Num)
              and then Seq_LEQ (Ack_Num, Eng.Conns (ID).SND_NXT)
            then
               Eng.Conns (ID).SND_UNA := Ack_Num;
               if Eng.Conns (ID).SND_UNA = Eng.Conns (ID).SND_NXT then
                  Eng.Conns (ID).TX_Unacked_Len  := 0;
                  Eng.Conns (ID).RTO_Deadline_Ms := 0;
                  Eng.Conns (ID).Retransmits     := 0;
               end if;
            elsif Seq_LT (Eng.Conns (ID).SND_NXT, Ack_Num) then
               --  ACK for unsent data -> RFC 9293 Section 3.10.7.4 ACK reply
               Build_TCP_Segment
                 (IP_Ident    => Eng.IP_Ident,
                  Cfg         => Cfg,
                  Dst_MAC     => Eth_Src_MAC,
                  Dst_IP      => IP_Hdr.Src_IP,
                  Src_Port    => Dst_Port,
                  Dst_Port    => Src_Port,
                  Seq_Num     => Eng.Conns (ID).SND_NXT,
                  Ack_Num     => Eng.Conns (ID).RCV_NXT,
                  Flags       => TCP_Flag_ACK,
                  Window_Size => Advertised_Window (Eng.Conns (ID)),
                  Payload     => Empty_Buf,
                  Payload_Len => 0,
                  Out_Frame   => Out_Frame,
                  Out_Len     => Out_Len);
               Has_Reply := True;
               Status    := Status_OK;
               return;
            end if;
         end if;

         --  State transitions driven by ACK of our FIN
         if Eng.Conns (ID).State = TCP_Fin_Wait_1
           and then Eng.Conns (ID).SND_UNA = Eng.Conns (ID).SND_NXT
         then
            Eng.Conns (ID).State := TCP_Fin_Wait_2;
         elsif Eng.Conns (ID).State = TCP_Closing
           and then Eng.Conns (ID).SND_UNA = Eng.Conns (ID).SND_NXT
         then
            Eng.Conns (ID).State           := TCP_Time_Wait;
            Eng.Conns (ID).RTO_Deadline_Ms := Safe_Deadline (Now_Ms, Time_Wait_Duration);
         elsif Eng.Conns (ID).State = TCP_Last_Ack
           and then Eng.Conns (ID).SND_UNA = Eng.Conns (ID).SND_NXT
         then
            Reset_Conn_Slot (Eng.Conns (ID));
            Status := Status_OK;
            return;
         end if;

         --  Check sequence match for payload & FIN processing
         if Seq_Num /= Eng.Conns (ID).RCV_NXT then
            if Seg_Len > 0 or else Has_FIN then
               Build_TCP_Segment
                 (IP_Ident    => Eng.IP_Ident,
                  Cfg         => Cfg,
                  Dst_MAC     => Eth_Src_MAC,
                  Dst_IP      => IP_Hdr.Src_IP,
                  Src_Port    => Dst_Port,
                  Dst_Port    => Src_Port,
                  Seq_Num     => Eng.Conns (ID).SND_NXT,
                  Ack_Num     => Eng.Conns (ID).RCV_NXT,
                  Flags       => TCP_Flag_ACK,
                  Window_Size => Advertised_Window (Eng.Conns (ID)),
                  Payload     => Empty_Buf,
                  Payload_Len => 0,
                  Out_Frame   => Out_Frame,
                  Out_Len     => Out_Len);
               Has_Reply := True;
            end if;
            Status := Status_OK;
            return;
         end if;

         --  Accept in-order payload bytes up to remaining RX window
         declare
            Need_Ack : Boolean := False;
            Room     : constant Natural := RX_Window_Capacity - Eng.Conns (ID).RX_Used;
            Take_Len : constant Natural := (if Seg_Len <= Room then Seg_Len else Room);
         begin
            if Seg_Len > 0
              and then Eng.Conns (ID).State in TCP_Established | TCP_Fin_Wait_1 | TCP_Fin_Wait_2
            then
               if Take_Len > 0 then
                  for Off in 0 .. Take_Len - 1 loop
                     Eng.Conns (ID).RX_Buf (Eng.Conns (ID).RX_Used + 1 + Off) :=
                       Frame (Seg_First + Off);
                  end loop;
                  Eng.Conns (ID).RX_Used := Eng.Conns (ID).RX_Used + Take_Len;
                  Eng.Conns (ID).RCV_NXT := Eng.Conns (ID).RCV_NXT + Word_32 (Take_Len);
               end if;
               Need_Ack := True;
            end if;

            --  Process peer FIN only when all preceding payload bytes fit
            if Has_FIN and then Take_Len = Seg_Len then
               Eng.Conns (ID).RCV_NXT       := Eng.Conns (ID).RCV_NXT + 1;
               Eng.Conns (ID).Peer_FIN_Seen := True;
               Need_Ack                     := True;

               case Eng.Conns (ID).State is
                  when TCP_Established =>
                     Eng.Conns (ID).State := TCP_Close_Wait;
                  when TCP_Fin_Wait_1 =>
                     Eng.Conns (ID).State := TCP_Closing;
                  when TCP_Fin_Wait_2 =>
                     Eng.Conns (ID).State           := TCP_Time_Wait;
                     Eng.Conns (ID).RTO_Deadline_Ms :=
                       Safe_Deadline (Now_Ms, Time_Wait_Duration);
                  when TCP_Time_Wait =>
                     Eng.Conns (ID).RTO_Deadline_Ms :=
                       Safe_Deadline (Now_Ms, Time_Wait_Duration);
                  when others =>
                     null;
               end case;
            end if;

            if Need_Ack then
               Build_TCP_Segment
                 (IP_Ident    => Eng.IP_Ident,
                  Cfg         => Cfg,
                  Dst_MAC     => Eth_Src_MAC,
                  Dst_IP      => IP_Hdr.Src_IP,
                  Src_Port    => Dst_Port,
                  Dst_Port    => Src_Port,
                  Seq_Num     => Eng.Conns (ID).SND_NXT,
                  Ack_Num     => Eng.Conns (ID).RCV_NXT,
                  Flags       => TCP_Flag_ACK,
                  Window_Size => Advertised_Window (Eng.Conns (ID)),
                  Payload     => Empty_Buf,
                  Payload_Len => 0,
                  Out_Frame   => Out_Frame,
                  Out_Len     => Out_Len);
               Has_Reply := True;
            end if;
         end;

         Status := Status_OK;
      end;
   end Process_Segment;

   procedure Receive
     (Eng         : in out TCP_Engine;
      Conn        : Connection_ID;
      Dst_Buf     : out Byte_Array;
      Bytes_Read  : out Natural;
      EOF_Reached : out Boolean;
      Status      : out Status_Code)
   is
      Avail : constant Natural := Eng.Conns (Conn).RX_Used;
      Take  : Natural;
      Rem_B : Natural;
   begin
      Dst_Buf     := (others => 0);
      Bytes_Read  := 0;
      EOF_Reached := False;

      if Eng.Conns (Conn).State = TCP_Closed then
         Status := Status_Invalid_State;
         return;
      end if;

      if Avail = 0 then
         EOF_Reached := Eng.Conns (Conn).Peer_FIN_Seen;
         Status      := (if EOF_Reached then Status_OK else Status_Would_Block);
         return;
      end if;

      if Dst_Buf'Length = 0 then
         Status := Status_Invalid_Argument;
         return;
      end if;

      Take  := (if Avail <= Dst_Buf'Length then Avail else Dst_Buf'Length);
      Rem_B := Avail - Take;

      for Off in 0 .. Take - 1 loop
         Dst_Buf (Dst_Buf'First + Off) := Eng.Conns (Conn).RX_Buf (1 + Off);
      end loop;

      if Rem_B > 0 then
         for Off in 0 .. Rem_B - 1 loop
            Eng.Conns (Conn).RX_Buf (1 + Off) :=
              Eng.Conns (Conn).RX_Buf (1 + Take + Off);
         end loop;
      end if;
      for Z in Rem_B + 1 .. Avail loop
         Eng.Conns (Conn).RX_Buf (Z) := 0;
      end loop;

      Eng.Conns (Conn).RX_Used := Rem_B;
      Bytes_Read  := Take;
      EOF_Reached := (Rem_B = 0 and then Eng.Conns (Conn).Peer_FIN_Seen);
      Status      := Status_OK;
   end Receive;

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
   is
      P_Len : constant Natural := Payload'Length;
      Seq   : Word_32;
   begin
      Out_Frame := (others => 0);
      Out_Len   := 0;
      Has_Frame := False;

      if Eng.Conns (Conn).State not in TCP_Established | TCP_Close_Wait then
         Status := Status_Invalid_State;
         return;
      end if;

      if P_Len = 0 or else P_Len > Max_TCP_MSS then
         Status := Status_Invalid_Argument;
         return;
      end if;

      if Eng.Conns (Conn).TX_Unacked_Len /= 0
        or else Natural (Eng.Conns (Conn).Peer_Window) < P_Len
      then
         Status := Status_Would_Block;
         return;
      end if;

      Seq := Eng.Conns (Conn).SND_NXT;
      for Off in 0 .. P_Len - 1 loop
         Eng.Conns (Conn).TX_Buf (1 + Off) := Payload (Payload'First + Off);
      end loop;
      Eng.Conns (Conn).TX_Data_Seq      := Seq;
      Eng.Conns (Conn).TX_Unacked_Len   := P_Len;
      Eng.Conns (Conn).SND_NXT          := Seq + Word_32 (P_Len);
      Eng.Conns (Conn).Last_Activity_Ms := Now_Ms;
      Eng.Conns (Conn).RTO_Backoff_Ms   := 250;
      Eng.Conns (Conn).RTO_Deadline_Ms  := Safe_Deadline (Now_Ms, 250);
      Eng.Conns (Conn).Retransmits      := 0;

      Build_TCP_Segment
        (IP_Ident    => Eng.IP_Ident,
         Cfg         => Cfg,
         Dst_MAC     => Eng.Conns (Conn).Remote_MAC,
         Dst_IP      => Eng.Conns (Conn).Remote_IP,
         Src_Port    => Eng.Conns (Conn).Local_Port,
         Dst_Port    => Eng.Conns (Conn).Remote_Port,
         Seq_Num     => Seq,
         Ack_Num     => Eng.Conns (Conn).RCV_NXT,
         Flags       => TCP_Flag_PSH or TCP_Flag_ACK,
         Window_Size => Advertised_Window (Eng.Conns (Conn)),
         Payload     => Payload,
         Payload_Len => P_Len,
         Out_Frame   => Out_Frame,
         Out_Len     => Out_Len);

      Has_Frame := True;
      Status    := Status_OK;
   end Send;

   procedure Close
     (Eng       : in out TCP_Engine;
      Cfg       : Static_IPv4_Config;
      Conn      : Connection_ID;
      Now_Ms    : Word_64;
      Out_Frame : out Frame_Buffer;
      Out_Len   : out Frame_Length;
      Has_Frame : out Boolean;
      Status    : out Status_Code)
   is
      Empty_Buf : constant Byte_Array (1 .. 1) := (1 => 0);
      Cur_State : constant TCP_State := Eng.Conns (Conn).State;
      FIN_Seq   : Word_32;
   begin
      Out_Frame := (others => 0);
      Out_Len   := 0;
      Has_Frame := False;

      case Cur_State is
         when TCP_Closed =>
            Status := Status_Invalid_State;

         when TCP_Listen | TCP_Syn_Sent =>
            Reset_Conn_Slot (Eng.Conns (Conn));
            Status := Status_OK;

         when TCP_Syn_Received | TCP_Established =>
            FIN_Seq                        := Eng.Conns (Conn).SND_NXT;
            Eng.Conns (Conn).SND_NXT       := FIN_Seq + 1;
            Eng.Conns (Conn).Local_FIN_Sent := True;
            Eng.Conns (Conn).State         := TCP_Fin_Wait_1;
            Eng.Conns (Conn).RTO_Backoff_Ms := 250;
            Eng.Conns (Conn).RTO_Deadline_Ms := Safe_Deadline (Now_Ms, 250);

            Build_TCP_Segment
              (IP_Ident    => Eng.IP_Ident,
               Cfg         => Cfg,
               Dst_MAC     => Eng.Conns (Conn).Remote_MAC,
               Dst_IP      => Eng.Conns (Conn).Remote_IP,
               Src_Port    => Eng.Conns (Conn).Local_Port,
               Dst_Port    => Eng.Conns (Conn).Remote_Port,
               Seq_Num     => FIN_Seq,
               Ack_Num     => Eng.Conns (Conn).RCV_NXT,
               Flags       => TCP_Flag_FIN or TCP_Flag_ACK,
               Window_Size => Advertised_Window (Eng.Conns (Conn)),
               Payload     => Empty_Buf,
               Payload_Len => 0,
               Out_Frame   => Out_Frame,
               Out_Len     => Out_Len);
            Has_Frame := True;
            Status    := Status_OK;

         when TCP_Close_Wait =>
            FIN_Seq                        := Eng.Conns (Conn).SND_NXT;
            Eng.Conns (Conn).SND_NXT       := FIN_Seq + 1;
            Eng.Conns (Conn).Local_FIN_Sent := True;
            Eng.Conns (Conn).State         := TCP_Last_Ack;
            Eng.Conns (Conn).RTO_Backoff_Ms := 250;
            Eng.Conns (Conn).RTO_Deadline_Ms := Safe_Deadline (Now_Ms, 250);

            Build_TCP_Segment
              (IP_Ident    => Eng.IP_Ident,
               Cfg         => Cfg,
               Dst_MAC     => Eng.Conns (Conn).Remote_MAC,
               Dst_IP      => Eng.Conns (Conn).Remote_IP,
               Src_Port    => Eng.Conns (Conn).Local_Port,
               Dst_Port    => Eng.Conns (Conn).Remote_Port,
               Seq_Num     => FIN_Seq,
               Ack_Num     => Eng.Conns (Conn).RCV_NXT,
               Flags       => TCP_Flag_FIN or TCP_Flag_ACK,
               Window_Size => Advertised_Window (Eng.Conns (Conn)),
               Payload     => Empty_Buf,
               Payload_Len => 0,
               Out_Frame   => Out_Frame,
               Out_Len     => Out_Len);
            Has_Frame := True;
            Status    := Status_OK;

         when TCP_Fin_Wait_1 | TCP_Fin_Wait_2 | TCP_Closing | TCP_Last_Ack | TCP_Time_Wait =>
            Status := Status_OK;
      end case;
   end Close;

   procedure Sweep_Timers
     (Eng            : in out TCP_Engine;
      Cfg            : Static_IPv4_Config;
      Now_Ms         : Word_64;
      Out_Frame      : out Frame_Buffer;
      Out_Len        : out Frame_Length;
      Has_Retransmit : out Boolean)
   is
      Empty_Buf : constant Byte_Array (1 .. 1) := (1 => 0);
      Orig_States : array (Connection_ID) of TCP_State :=
        (others => TCP_Closed) with Ghost;
   begin
      Out_Frame      := (others => 0);
      Out_Len        := 0;
      Has_Retransmit := False;

      for C in Connection_ID loop
         pragma Loop_Invariant
           (for all K in 1 .. C - 1 => Orig_States (K) = Eng.Conns (K).State);
         Orig_States (C) := Eng.Conns (C).State;
      end loop;

      for C in Connection_ID loop
         pragma Loop_Invariant
           (if Has_Retransmit then Out_Len > 0 else Out_Len = 0);
         pragma Loop_Invariant
           (for all K in 1 .. C - 1 =>
              Legal_TCP_Transition (Orig_States (K), Eng.Conns (K).State));
         pragma Loop_Invariant
           (for all K in C .. Connection_ID'Last =>
              Eng.Conns (K).State = Orig_States (K));

         if Eng.Conns (C).State = TCP_Time_Wait then
            if Eng.Conns (C).RTO_Deadline_Ms /= 0
              and then Now_Ms >= Eng.Conns (C).RTO_Deadline_Ms
            then
               Reset_Conn_Slot (Eng.Conns (C));
            end if;

         elsif Eng.Conns (C).State /= TCP_Closed
           and then Eng.Conns (C).State /= TCP_Listen
         then
            --  Reclaim half-open SYN_RECEIVED or long-idle stale connections
            if Eng.Conns (C).State = TCP_Syn_Received
              and then Now_Ms > Eng.Conns (C).Last_Activity_Ms
              and then Now_Ms - Eng.Conns (C).Last_Activity_Ms > Syn_Rcvd_Timeout
            then
               Reset_Conn_Slot (Eng.Conns (C));

            elsif Now_Ms > Eng.Conns (C).Last_Activity_Ms
              and then Now_Ms - Eng.Conns (C).Last_Activity_Ms > Idle_Conn_Timeout
            then
               Reset_Conn_Slot (Eng.Conns (C));

            elsif not Has_Retransmit
              and then Eng.Conns (C).RTO_Deadline_Ms /= 0
              and then Now_Ms >= Eng.Conns (C).RTO_Deadline_Ms
            then
               if Eng.Conns (C).Retransmits >= Max_Retransmissions then
                  Reset_Conn_Slot (Eng.Conns (C));
               else
                  Eng.Conns (C).Retransmits := Eng.Conns (C).Retransmits + 1;
                  if Eng.Conns (C).RTO_Backoff_Ms <= 4_000 then
                     Eng.Conns (C).RTO_Backoff_Ms := Eng.Conns (C).RTO_Backoff_Ms * 2;
                  end if;
                  Eng.Conns (C).RTO_Deadline_Ms :=
                    Safe_Deadline (Now_Ms, Eng.Conns (C).RTO_Backoff_Ms);

                  if Eng.Conns (C).State = TCP_Syn_Sent then
                     Build_TCP_Segment
                       (IP_Ident    => Eng.IP_Ident,
                        Cfg         => Cfg,
                        Dst_MAC     => Eng.Conns (C).Remote_MAC,
                        Dst_IP      => Eng.Conns (C).Remote_IP,
                        Src_Port    => Eng.Conns (C).Local_Port,
                        Dst_Port    => Eng.Conns (C).Remote_Port,
                        Seq_Num     => Eng.Conns (C).SND_UNA,
                        Ack_Num     => 0,
                        Flags       => TCP_Flag_SYN,
                        Window_Size => Advertised_Window (Eng.Conns (C)),
                        Payload     => Empty_Buf,
                        Payload_Len => 0,
                        Out_Frame   => Out_Frame,
                        Out_Len     => Out_Len);
                     Has_Retransmit := True;

                  elsif Eng.Conns (C).State = TCP_Syn_Received then
                     Build_TCP_Segment
                       (IP_Ident    => Eng.IP_Ident,
                        Cfg         => Cfg,
                        Dst_MAC     => Eng.Conns (C).Remote_MAC,
                        Dst_IP      => Eng.Conns (C).Remote_IP,
                        Src_Port    => Eng.Conns (C).Local_Port,
                        Dst_Port    => Eng.Conns (C).Remote_Port,
                        Seq_Num     => Eng.Conns (C).SND_UNA,
                        Ack_Num     => Eng.Conns (C).RCV_NXT,
                        Flags       => TCP_Flag_SYN or TCP_Flag_ACK,
                        Window_Size => Advertised_Window (Eng.Conns (C)),
                        Payload     => Empty_Buf,
                        Payload_Len => 0,
                        Out_Frame   => Out_Frame,
                        Out_Len     => Out_Len);
                     Has_Retransmit := True;

                  elsif Eng.Conns (C).TX_Unacked_Len > 0
                    and then Eng.Conns (C).SND_UNA = Eng.Conns (C).TX_Data_Seq
                  then
                     declare
                        ULen  : constant Positive := Eng.Conns (C).TX_Unacked_Len;
                        Flgs  : constant Byte :=
                          TCP_Flag_PSH or TCP_Flag_ACK
                          or (if Eng.Conns (C).Local_FIN_Sent then TCP_Flag_FIN else 0);
                     begin
                        Build_TCP_Segment
                          (IP_Ident    => Eng.IP_Ident,
                           Cfg         => Cfg,
                           Dst_MAC     => Eng.Conns (C).Remote_MAC,
                           Dst_IP      => Eng.Conns (C).Remote_IP,
                           Src_Port    => Eng.Conns (C).Local_Port,
                           Dst_Port    => Eng.Conns (C).Remote_Port,
                           Seq_Num     => Eng.Conns (C).TX_Data_Seq,
                           Ack_Num     => Eng.Conns (C).RCV_NXT,
                           Flags       => Flgs,
                           Window_Size => Advertised_Window (Eng.Conns (C)),
                           Payload     => Eng.Conns (C).TX_Buf,
                           Payload_Len => ULen,
                           Out_Frame   => Out_Frame,
                           Out_Len     => Out_Len);
                        Has_Retransmit := True;
                     end;

                  elsif Eng.Conns (C).Local_FIN_Sent
                    and then Eng.Conns (C).SND_UNA /= Eng.Conns (C).SND_NXT
                  then
                     Build_TCP_Segment
                       (IP_Ident    => Eng.IP_Ident,
                        Cfg         => Cfg,
                        Dst_MAC     => Eng.Conns (C).Remote_MAC,
                        Dst_IP      => Eng.Conns (C).Remote_IP,
                        Src_Port    => Eng.Conns (C).Local_Port,
                        Dst_Port    => Eng.Conns (C).Remote_Port,
                        Seq_Num     => Eng.Conns (C).SND_NXT - 1,
                        Ack_Num     => Eng.Conns (C).RCV_NXT,
                        Flags       => TCP_Flag_FIN or TCP_Flag_ACK,
                        Window_Size => Advertised_Window (Eng.Conns (C)),
                        Payload     => Empty_Buf,
                        Payload_Len => 0,
                        Out_Frame   => Out_Frame,
                        Out_Len     => Out_Len);
                     Has_Retransmit := True;
                  end if;
               end if;
            end if;
         end if;
      end loop;
   end Sweep_Timers;

end NakedCore.Networking.TCP;
