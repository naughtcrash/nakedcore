------------------------------------------------------------------------------
--  Milestone 4 & 5 Bare-Metal Application: Dual TCP (:9001) & UDP (:9000)  --
--  Echo Server (100% SPARK_Mode => On)                                     --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces;                  use Interfaces;
with NakedCore;                   use NakedCore;
with NakedCore.Boot;
with NakedCore.Drivers.Serial;
with NakedCore.Drivers.Virtio.Net;
with NakedCore.Networking;        use NakedCore.Networking;
with NakedCore.Networking.UDP;    use NakedCore.Networking.UDP;
with NakedCore.Networking.TCP;    use NakedCore.Networking.TCP;
with NakedCore.Networking.Stack;  use NakedCore.Networking.Stack;
with TCP_Echo_State;              use TCP_Echo_State;

procedure TCP_Echo_Main
  with SPARK_Mode => On
is
   package Ser renames NakedCore.Drivers.Serial;
   package NIC renames NakedCore.Drivers.Virtio.Net;

   UDP_Port      : constant Port_Number := 9_000;
   TCP_Port      : constant Port_Number := 9_001;
   Local_MAC     : MAC_Address := Zero_MAC;
   St            : Status_Code;
   Rx_Len        : Natural;
   Tx_Len        : Frame_Length;
   App_Tx_Len    : Frame_Length;
   Got_Frame     : Boolean;
   Has_Tx        : Boolean;
   Has_App_Tx    : Boolean;
   Ev            : Network_Event;
   Bytes_Read    : Natural;
   EOF_Seen      : Boolean;
   Now_Ms        : Word_64;
   Last_Sweep_Ms : Word_64 := 0;
   Shutdown_Pending : Boolean := False;
   Shutdown_At_Ms   : Word_64 := 0;

   function Matches_Quit
     (Buf : Byte_Array;
      Len : Natural) return Boolean
   is
      Cmd : constant String (1 .. 14) := "NAKEDCORE_QUIT";
   begin
      if Len < 14 or else Buf'Length < 14 then
         return False;
      end if;
      for I in 0 .. 13 loop
         if Buf (Buf'First + I) /= Byte (Character'Pos (Cmd (1 + I))) then
            return False;
         end if;
      end loop;
      return True;
   end Matches_Quit;

begin
   NakedCore.Boot.Initialize (Emit_Banner => True);

   NIC.Discover_And_Initialize (Local_MAC, St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("VirtIO-Net initialization failed");
   end if;

   Initialize (Net_Ctx, Local_MAC => Local_MAC);
   Bind_Port (Net_Ctx.UDP, UDP_Port, St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("UDP bind failed");
   end if;

   Listen (Net_Ctx.TCP, TCP_Port, St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("TCP listen failed");
   end if;

   Ser.Put_Line ("TCP/UDP Echo listening on 10.0.2.15 (UDP:9000, TCP:9001)");
   Ser.Put_Line ("NAKEDCORE_TCP_READY");
   Ser.Put_Line ("NAKEDCORE_BOOT_OK");

   loop
      Now_Ms := NakedCore.Boot.Clock_Microseconds / 1_000;

      if Shutdown_Pending and then Now_Ms >= Shutdown_At_Ms then
         Ser.Put_Line ("NAKEDCORE_TCP_ECHO_OK");
         NakedCore.Boot.Shutdown (Success => True);
      end if;

      NIC.Poll_Receive (Rx_Frame, Rx_Len, Got_Frame);
      if Got_Frame and then Rx_Len > 0 then
         Process_Inbound_Frame
           (Ctx      => Net_Ctx,
            Rx_Frame => Rx_Frame,
            Rx_Len   => Rx_Len,
            Now_Ms   => Now_Ms,
            Tx_Frame => Tx_Frame,
            Tx_Len   => Tx_Len,
            Has_Tx   => Has_Tx,
            Event    => Ev);

         if Has_Tx and then Tx_Len > 0 then
            NIC.Transmit (Tx_Frame, Tx_Len, St);
         end if;

         if Ev.Kind = Event_UDP_Datagram then
            declare
               P_First : constant Positive := Ev.UDP_View.Payload_First;
               P_Len   : constant Natural  := Ev.UDP_View.Payload_Len;
            begin
               Build_Datagram_Frame
                 (Tbl       => Net_Ctx.UDP,
                  Cfg       => Net_Ctx.Config,
                  Dst_MAC   => Ev.Sender_MAC,
                  Dst_IP    => Ev.UDP_View.Src_IP,
                  Src_Port  => UDP_Port,
                  Dst_Port  => Ev.UDP_View.Src_Port,
                  Payload   => Rx_Frame (P_First .. P_First + P_Len - 1),
                  Out_Frame => App_Tx,
                  Out_Len   => App_Tx_Len,
                  Status    => St);
               if St = Status_OK and then App_Tx_Len > 0 then
                  NIC.Transmit (App_Tx, App_Tx_Len, St);
               end if;
            end;

         elsif Ev.Kind = Event_TCP_Activity
           and then Ev.TCP_Conn /= No_Connection
         then
            declare
               CID : constant Connection_ID := Ev.TCP_Conn;
            begin
               Receive (Net_Ctx.TCP, CID, App_Buf, Bytes_Read, EOF_Seen, St);
               if St = Status_OK and then Bytes_Read > 0 then
                  declare
                     Want_Quit : constant Boolean := Matches_Quit (App_Buf, Bytes_Read);
                  begin
                     Send
                       (Eng       => Net_Ctx.TCP,
                        Cfg       => Net_Ctx.Config,
                        Conn      => CID,
                        Payload   => App_Buf (1 .. Bytes_Read),
                        Now_Ms    => Now_Ms,
                        Out_Frame => App_Tx,
                        Out_Len   => App_Tx_Len,
                        Has_Frame => Has_App_Tx,
                        Status    => St);
                     if St = Status_OK and then Has_App_Tx and then App_Tx_Len > 0 then
                        NIC.Transmit (App_Tx, App_Tx_Len, St);
                     end if;

                     if Want_Quit then
                        Close (Net_Ctx.TCP, Net_Ctx.Config, CID, Now_Ms,
                               App_Tx, App_Tx_Len, Has_App_Tx, St);
                        if Has_App_Tx and then App_Tx_Len > 0 then
                           NIC.Transmit (App_Tx, App_Tx_Len, St);
                        end if;
                        Shutdown_Pending := True;
                        Shutdown_At_Ms   :=
                          (if Now_Ms <= Word_64'Last - 150 then Now_Ms + 150 else Now_Ms);
                     end if;
                  end;
               end if;

               if EOF_Seen
                 and then Net_Ctx.TCP.Conns (CID).State = TCP_Close_Wait
               then
                  Close (Net_Ctx.TCP, Net_Ctx.Config, CID, Now_Ms,
                         App_Tx, App_Tx_Len, Has_App_Tx, St);
                  if Has_App_Tx and then App_Tx_Len > 0 then
                     NIC.Transmit (App_Tx, App_Tx_Len, St);
                  end if;
               end if;
            end;
         end if;
      end if;

      if Now_Ms >= Last_Sweep_Ms + 50 then
         Last_Sweep_Ms := Now_Ms;
         Sweep_Timers (Net_Ctx.TCP, Net_Ctx.Config, Now_Ms,
                       App_Tx, App_Tx_Len, Has_App_Tx);
         if Has_App_Tx and then App_Tx_Len > 0 then
            NIC.Transmit (App_Tx, App_Tx_Len, St);
         end if;
      end if;
   end loop;
end TCP_Echo_Main;
