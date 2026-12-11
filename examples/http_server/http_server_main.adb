------------------------------------------------------------------------------
--  Milestone 5 Bare-Metal Application: Minimal HTTP/1.1 Server (:8080)     --
--  100% SPARK_Mode => On — Exercises Boot, Memory, Multicore, Networking,  --
--  and Observability modules; interoperable with curl and Python HTTP.     --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces;                  use Interfaces;
with NakedCore;                   use NakedCore;
with NakedCore.Boot;
with NakedCore.Boot.Memory;
with NakedCore.CPU;
with NakedCore.Drivers.Serial;
with NakedCore.Drivers.Virtio.Net;
with NakedCore.Networking;        use NakedCore.Networking;
with NakedCore.Networking.TCP;    use NakedCore.Networking.TCP;
with NakedCore.Networking.Stack;  use NakedCore.Networking.Stack;
with NakedCore.Observability;     use NakedCore.Observability;
with HTTP_Server_State;           use HTTP_Server_State;

procedure HTTP_Server_Main
  with SPARK_Mode => On
is
   package Ser renames NakedCore.Drivers.Serial;
   package NIC renames NakedCore.Drivers.Virtio.Net;

   HTTP_Port        : constant Port_Number := 8_080;
   Local_MAC        : MAC_Address := Zero_MAC;
   Online_CPUs      : Core_Count := 1;
   St               : Status_Code;
   Rx_Len           : Natural;
   Tx_Len           : Frame_Length;
   App_Tx_Len       : Frame_Length;
   Got_Frame        : Boolean;
   Has_Tx           : Boolean;
   Has_App_Tx       : Boolean;
   Ev               : Network_Event;
   Bytes_Read       : Natural;
   EOF_Seen         : Boolean;
   Now_Ms           : Word_64;
   Last_Sweep_Ms    : Word_64 := 0;
   Requests_Served  : Word_64 := 0;
   Shutdown_Pending : Boolean := False;
   Shutdown_At_Ms   : Word_64 := 0;

   CRLF : constant String := ASCII.CR & ASCII.LF;

   Resp_Root : constant String :=
     "HTTP/1.1 200 OK" & CRLF &
     "Server: NakedCore/0.1.0" & CRLF &
     "Content-Type: text/plain" & CRLF &
     "Content-Length: 27" & CRLF &
     "Connection: close" & CRLF & CRLF &
     "NakedCore Bare-Metal HTTP" & CRLF;

   Resp_Health : constant String :=
     "HTTP/1.1 200 OK" & CRLF &
     "Server: NakedCore/0.1.0" & CRLF &
     "Content-Type: application/json" & CRLF &
     "Content-Length: 34" & CRLF &
     "Connection: close" & CRLF & CRLF &
     "{""status"":""healthy"",""os"":""none""}" & CRLF;

   Resp_Quit : constant String :=
     "HTTP/1.1 200 OK" & CRLF &
     "Server: NakedCore/0.1.0" & CRLF &
     "Content-Type: text/plain" & CRLF &
     "Content-Length: 12" & CRLF &
     "Connection: close" & CRLF & CRLF &
     "SHUTTING_OK" & ASCII.LF;

   Resp_404 : constant String :=
     "HTTP/1.1 404 Not Found" & CRLF &
     "Server: NakedCore/0.1.0" & CRLF &
     "Content-Type: text/plain" & CRLF &
     "Content-Length: 10" & CRLF &
     "Connection: close" & CRLF & CRLF &
     "Not Found" & ASCII.LF;

   function Starts_With
     (Buf    : Byte_Array;
      Len    : Natural;
      Prefix : String) return Boolean
   is
   begin
      if Prefix'Length = 0 or else Len < Prefix'Length or else Buf'Length < Prefix'Length then
         return False;
      end if;
      for I in 0 .. Prefix'Length - 1 loop
         if Buf (Buf'First + I) /= Byte (Character'Pos (Prefix (Prefix'First + I))) then
            return False;
         end if;
      end loop;
      return True;
   end Starts_With;

   procedure Stage_ASCII
     (Text    : String;
      Out_Buf : out Byte_Array;
      Out_Len : out Positive)
     with Pre  => Text'Length >= 1 and then Text'Length <= Out_Buf'Length,
          Post => Out_Len = Text'Length
   is
   begin
      Out_Buf := (others => 0);
      for I in 0 .. Text'Length - 1 loop
         Out_Buf (Out_Buf'First + I) := Byte (Character'Pos (Text (Text'First + I)));
      end loop;
      Out_Len := Text'Length;
   end Stage_ASCII;

begin
   NakedCore.Boot.Initialize (Emit_Banner => True);
   NakedCore.Boot.Memory.Initialize_System_Pages (Pages);
   NakedCore.CPU.Initialize_Multicore (4, Online_CPUs);
   Initialize (Telemetry, Enabled => True);

   NIC.Discover_And_Initialize (Local_MAC, St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("VirtIO-Net initialization failed");
   end if;

   Initialize (Net_Ctx, Local_MAC => Local_MAC);
   Listen (Net_Ctx.TCP, HTTP_Port, St);
   if St /= Status_OK then
      NakedCore.Boot.Panic ("HTTP TCP listen failed");
   end if;

   Update_Gauges (Telemetry, Pages.Free_Count, 0, 0);
   Record_Event (Telemetry, 0, 0, Sev_Info, 100, Word_64 (Online_CPUs));

   Ser.Put_String ("HTTP Server online (CPUs=");
   Ser.Put_U64 (Word_64 (Online_CPUs));
   Ser.Put_Line (", Endpoint=10.0.2.15:8080)");
   Ser.Put_Line ("NAKEDCORE_HTTP_READY");
   Ser.Put_Line ("NAKEDCORE_BOOT_OK");

   loop
      Now_Ms := NakedCore.Boot.Clock_Microseconds / 1_000;

      if Shutdown_Pending and then Now_Ms >= Shutdown_At_Ms then
         Ser.Put_String ("HTTP requests served: ");
         Ser.Put_U64 (Requests_Served);
         Ser.New_Line;
         Ser.Put_Line ("NAKEDCORE_HTTP_OK");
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

         if Ev.Kind = Event_TCP_Activity
           and then Ev.TCP_Conn /= No_Connection
         then
            declare
               CID      : constant Connection_ID := Ev.TCP_Conn;
               Resp_Len : Positive := 1;
            begin
               Receive (Net_Ctx.TCP, CID, Req_Buf, Bytes_Read, EOF_Seen, St);
               if St = Status_OK and then Bytes_Read > 0 then
                  if Starts_With (Req_Buf, Bytes_Read, "GET / ") then
                     Stage_ASCII (Resp_Root, Resp_Buf, Resp_Len);
                  elsif Starts_With (Req_Buf, Bytes_Read, "GET /health ") then
                     Stage_ASCII (Resp_Health, Resp_Buf, Resp_Len);
                  elsif Starts_With (Req_Buf, Bytes_Read, "POST /shutdown ")
                    or else Starts_With (Req_Buf, Bytes_Read, "GET /shutdown ")
                  then
                     Stage_ASCII (Resp_Quit, Resp_Buf, Resp_Len);
                     Shutdown_Pending := True;
                     Shutdown_At_Ms   :=
                       (if Now_Ms <= Word_64'Last - 150 then Now_Ms + 150 else Now_Ms);
                  else
                     Stage_ASCII (Resp_404, Resp_Buf, Resp_Len);
                  end if;

                  Send
                    (Eng       => Net_Ctx.TCP,
                     Cfg       => Net_Ctx.Config,
                     Conn      => CID,
                     Payload   => Resp_Buf (1 .. Resp_Len),
                     Now_Ms    => Now_Ms,
                     Out_Frame => App_Tx,
                     Out_Len   => App_Tx_Len,
                     Has_Frame => Has_App_Tx,
                     Status    => St);
                  if St = Status_OK and then Has_App_Tx and then App_Tx_Len > 0 then
                     NIC.Transmit (App_Tx, App_Tx_Len, St);
                  end if;

                  Close (Net_Ctx.TCP, Net_Ctx.Config, CID, Now_Ms,
                         App_Tx, App_Tx_Len, Has_App_Tx, St);
                  if Has_App_Tx and then App_Tx_Len > 0 then
                     NIC.Transmit (App_Tx, App_Tx_Len, St);
                  end if;

                  if Requests_Served < Word_64'Last then
                     Requests_Served := Requests_Served + 1;
                  end if;
                  Record_Event (Telemetry, Now_Ms * 1_000, 0, Sev_Info, 200, Requests_Served);
               elsif EOF_Seen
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
end HTTP_Server_Main;
