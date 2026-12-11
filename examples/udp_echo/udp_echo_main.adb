------------------------------------------------------------------------------
--  Milestone 4 & 5 Bare-Metal Application: UDP Echo Server (:9000)         --
--  100% SPARK_Mode => On                                                   --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces;                  use Interfaces;
with NakedCore;                   use NakedCore;
with NakedCore.Boot;
with NakedCore.Drivers.Serial;
with NakedCore.Drivers.Virtio.Net;
with NakedCore.Networking;        use NakedCore.Networking;
with NakedCore.Networking.UDP;    use NakedCore.Networking.UDP;
with NakedCore.Networking.Stack;  use NakedCore.Networking.Stack;
with UDP_Echo_State;              use UDP_Echo_State;

procedure UDP_Echo_Main
  with SPARK_Mode => On
is
   package Ser renames NakedCore.Drivers.Serial;
   package NIC renames NakedCore.Drivers.Virtio.Net;

   Echo_Port : constant Port_Number := 9_000;
   Local_MAC : MAC_Address := Zero_MAC;
   St        : Status_Code;
   Rx_Len    : Natural;
   Tx_Len    : Frame_Length;
   Echo_Len  : Frame_Length;
   Got_Frame : Boolean;
   Has_Tx    : Boolean;
   Ev        : Network_Event;
   Echoed    : Word_64 := 0;

   function Is_Quit_Command
     (Buf   : Frame_Buffer;
      First : Positive;
      Len   : Natural) return Boolean
   is
      Cmd : constant String (1 .. 14) := "NAKEDCORE_QUIT";
   begin
      if Len /= 14 or else First > Max_Frame_Bytes - 13 then
         return False;
      end if;
      for I in 0 .. 13 loop
         if Buf (First + I) /= Byte (Character'Pos (Cmd (1 + I))) then
            return False;
         end if;
      end loop;
      return True;
   end Is_Quit_Command;

begin
   NakedCore.Boot.Initialize (Emit_Banner => True);

   NIC.Discover_And_Initialize (Local_MAC, St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("VirtIO-Net initialization failed");
   end if;

   Initialize (Net_Ctx, Local_MAC => Local_MAC);
   Bind_Port (Net_Ctx.UDP, Echo_Port, St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("UDP port bind failed");
   end if;

   Ser.Put_Line ("UDP Echo listening on 10.0.2.15:9000");
   Ser.Put_Line ("NAKEDCORE_UDP_READY");
   Ser.Put_Line ("NAKEDCORE_BOOT_OK");

   loop
      NIC.Poll_Receive (Rx_Frame, Rx_Len, Got_Frame);
      if Got_Frame and then Rx_Len > 0 then
         Process_Inbound_Frame
           (Ctx      => Net_Ctx,
            Rx_Frame => Rx_Frame,
            Rx_Len   => Rx_Len,
            Now_Ms   => NakedCore.Boot.Clock_Microseconds / 1_000,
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
               Quit    : constant Boolean  :=
                 Is_Quit_Command (Rx_Frame, P_First, P_Len);
            begin
               Build_Datagram_Frame
                 (Tbl       => Net_Ctx.UDP,
                  Cfg       => Net_Ctx.Config,
                  Dst_MAC   => Ev.Sender_MAC,
                  Dst_IP    => Ev.UDP_View.Src_IP,
                  Src_Port  => Echo_Port,
                  Dst_Port  => Ev.UDP_View.Src_Port,
                  Payload   => Rx_Frame (P_First .. P_First + P_Len - 1),
                  Out_Frame => Echo_Tx,
                  Out_Len   => Echo_Len,
                  Status    => St);

               if St = Status_OK and then Echo_Len > 0 then
                  NIC.Transmit (Echo_Tx, Echo_Len, St);
                  if Echoed < Word_64'Last then
                     Echoed := Echoed + 1;
                  end if;
               end if;

               if Quit then
                  Ser.Put_String ("UDP packets echoed: ");
                  Ser.Put_U64 (Echoed);
                  Ser.New_Line;
                  Ser.Put_Line ("NAKEDCORE_UDP_ECHO_OK");
                  NakedCore.Boot.Shutdown (Success => True);
               end if;
            end;
         end if;
      end if;
   end loop;
end UDP_Echo_Main;
