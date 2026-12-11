pragma SPARK_Mode (On);

with NakedCore;                  use NakedCore;
with NakedCore.Memory.Pages;     use NakedCore.Memory.Pages;
with NakedCore.Networking;       use NakedCore.Networking;
with NakedCore.Networking.Stack; use NakedCore.Networking.Stack;
with NakedCore.Observability;    use NakedCore.Observability;

package HTTP_Server_State
  with SPARK_Mode => On
is
   Pages     : Page_Allocator;
   Telemetry : Telemetry_Store;
   Net_Ctx   : Network_Context;
   Rx_Frame  : Frame_Buffer := (others => 0);
   Tx_Frame  : Frame_Buffer := (others => 0);
   App_Tx    : Frame_Buffer := (others => 0);
   Req_Buf   : Byte_Array (1 .. Max_TCP_MSS) := (others => 0);
   Resp_Buf  : Byte_Array (1 .. Max_TCP_MSS) := (others => 0);
end HTTP_Server_State;
