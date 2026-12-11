pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package body NakedCore.Observability
  with SPARK_Mode => On
is

   procedure Initialize
     (Store   : in out Telemetry_Store;
      Enabled : Boolean)
   is
   begin
      Store.Enabled           := Enabled;
      Store.Write_Head        := 0;
      Store.Stored_Events     := 0;
      Store.Total_Events      := 0;
      Store.Mem_Free_Pages    := 0;
      Store.Active_Conns      := 0;
      Store.Packets_Processed := 0;
      Store.Errors_Observed   := 0;
      Store.Ring              := (others => <>);
   end Initialize;

   procedure Record_Event
     (Store        : in out Telemetry_Store;
      Timestamp_Us : Word_64;
      Core         : Core_ID;
      Severity     : Severity_Level;
      Event_Code   : Word_32;
      Metric_Value : Word_64)
   is
   begin
      if not Store.Enabled then
         return;
      end if;

      Store.Ring (Store.Write_Head) :=
        (Valid        => True,
         Timestamp_Us => Timestamp_Us,
         Core         => Core,
         Severity     => Severity,
         Event_Code   => Event_Code,
         Metric_Value => Metric_Value);

      Store.Write_Head := (Store.Write_Head + 1) mod Max_Structured_Events;
      if Store.Stored_Events < Max_Structured_Events then
         Store.Stored_Events := Store.Stored_Events + 1;
      end if;
      if Store.Total_Events < Word_64'Last then
         Store.Total_Events := Store.Total_Events + 1;
      end if;
      if Severity in Sev_Error | Sev_Critical
        and then Store.Errors_Observed < Word_64'Last
      then
         Store.Errors_Observed := Store.Errors_Observed + 1;
      end if;
   end Record_Event;

   procedure Update_Gauges
     (Store          : in out Telemetry_Store;
      Mem_Free_Pages : Natural;
      Active_Conns   : Natural;
      Add_Packets    : Word_64)
   is
   begin
      if not Store.Enabled then
         return;
      end if;
      Store.Mem_Free_Pages := Mem_Free_Pages;
      Store.Active_Conns   := Active_Conns;
      if Store.Packets_Processed <= Word_64'Last - Add_Packets then
         Store.Packets_Processed := Store.Packets_Processed + Add_Packets;
      else
         Store.Packets_Processed := Word_64'Last;
      end if;
   end Update_Gauges;

   function Evaluate_Health
     (Store          : Telemetry_Store;
      Min_Free_Pages : Natural;
      Max_Safe_Conns : Natural) return Health_State
   is
   begin
      if Store.Mem_Free_Pages < Min_Free_Pages then
         return Health_Unhealthy;
      elsif Store.Active_Conns > Max_Safe_Conns
        or else Store.Errors_Observed > 0
      then
         return Health_Degraded;
      else
         return Health_Healthy;
      end if;
   end Evaluate_Health;

end NakedCore.Observability;
