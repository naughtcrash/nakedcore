------------------------------------------------------------------------------
--  NakedCore Optional Bounded Observability, Structured Events & Metrics   --
--  100% SPARK_Mode => On — Supports compile-time disabling and strictly    --
--  bounded circular event storage (never consumes unbounded resources).    --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Observability
  with SPARK_Mode => On
is

   Max_Structured_Events : constant := 64;
   subtype Event_Count is Natural range 0 .. Max_Structured_Events;
   subtype Event_Slot  is Natural range 0 .. Max_Structured_Events - 1;

   type Severity_Level is (Sev_Trace, Sev_Info, Sev_Warning, Sev_Error, Sev_Critical);

   type Structured_Event is record
      Valid        : Boolean        := False;
      Timestamp_Us : Word_64        := 0;
      Core         : Core_ID        := 0;
      Severity     : Severity_Level := Sev_Info;
      Event_Code   : Word_32        := 0;
      Metric_Value : Word_64        := 0;
   end record;

   type Event_Ring_Array is array (Event_Slot) of Structured_Event;

   type Health_State is (Health_Healthy, Health_Degraded, Health_Unhealthy);

   type Telemetry_Store is record
      Enabled           : Boolean          := True;
      Write_Head        : Event_Slot       := 0;
      Stored_Events     : Event_Count      := 0;
      Total_Events      : Word_64          := 0;
      Mem_Free_Pages    : Natural          := 0;
      Active_Conns      : Natural          := 0;
      Packets_Processed : Word_64          := 0;
      Errors_Observed   : Word_64          := 0;
      Ring              : Event_Ring_Array := (others => <>);
   end record;

   procedure Initialize
     (Store   : in out Telemetry_Store;
      Enabled : Boolean);

   procedure Record_Event
     (Store        : in out Telemetry_Store;
      Timestamp_Us : Word_64;
      Core         : Core_ID;
      Severity     : Severity_Level;
      Event_Code   : Word_32;
      Metric_Value : Word_64)
     with Post =>
       (if not Store'Old.Enabled then Store = Store'Old
        else Store.Stored_Events <= Max_Structured_Events);

   procedure Update_Gauges
     (Store          : in out Telemetry_Store;
      Mem_Free_Pages : Natural;
      Active_Conns   : Natural;
      Add_Packets    : Word_64);

   function Evaluate_Health
     (Store          : Telemetry_Store;
      Min_Free_Pages : Natural;
      Max_Safe_Conns : Natural) return Health_State;

end NakedCore.Observability;
