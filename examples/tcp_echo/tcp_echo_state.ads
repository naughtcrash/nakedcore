pragma SPARK_Mode (On);

with NakedCore;                  use NakedCore;
with NakedCore.Networking;       use NakedCore.Networking;
with NakedCore.Networking.Stack; use NakedCore.Networking.Stack;

package TCP_Echo_State
  with SPARK_Mode => On
is
   Net_Ctx  : Network_Context;
   Rx_Frame : Frame_Buffer := (others => 0);
   Tx_Frame : Frame_Buffer := (others => 0);
   App_Tx   : Frame_Buffer := (others => 0);
   App_Buf  : Byte_Array (1 .. Max_TCP_MSS) := (others => 0);
end TCP_Echo_State;
