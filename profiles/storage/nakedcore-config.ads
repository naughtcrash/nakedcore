pragma SPARK_Mode (On);

package NakedCore.Config
  with Pure, SPARK_Mode => On
is
   Profile_Name         : constant String  := "storage";
   Enable_Multicore     : constant Boolean := False;
   Enable_Networking    : constant Boolean := False;
   Enable_TCP           : constant Boolean := False;
   Enable_Storage       : constant Boolean := True;
   Enable_Tenancy       : constant Boolean := False;
   Enable_Observability : constant Boolean := True;
   Debug_Assertions     : constant Boolean := False;

   Configured_Max_Cores : constant Core_Count := 1;
   Max_Managed_Pages    : constant Positive   := 16_384;
   Default_Pool_Buffers : constant Positive   := 64;
   Max_TCP_Connections  : constant Positive   := 4;
   Max_Tenants          : constant Positive   := 1;
end NakedCore.Config;
