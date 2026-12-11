pragma SPARK_Mode (On);

package NakedCore.Config
  with Pure, SPARK_Mode => On
is
   Profile_Name         : constant String  := "minimal";
   Enable_Multicore     : constant Boolean := False;
   Enable_Networking    : constant Boolean := False;
   Enable_TCP           : constant Boolean := False;
   Enable_Storage       : constant Boolean := False;
   Enable_Tenancy       : constant Boolean := False;
   Enable_Observability : constant Boolean := False;
   Debug_Assertions     : constant Boolean := False;

   Configured_Max_Cores : constant Core_Count := 1;
   Max_Managed_Pages    : constant Positive   := 4_096;
   Default_Pool_Buffers : constant Positive   := 32;
   Max_TCP_Connections  : constant Positive   := 4;
   Max_Tenants          : constant Positive   := 1;
end NakedCore.Config;
