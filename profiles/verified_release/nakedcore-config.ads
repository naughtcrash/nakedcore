pragma SPARK_Mode (On);

package NakedCore.Config
  with Pure, SPARK_Mode => On
is
   Profile_Name         : constant String  := "verified_release";
   Enable_Multicore     : constant Boolean := True;
   Enable_Networking    : constant Boolean := True;
   Enable_TCP           : constant Boolean := True;
   Enable_Storage       : constant Boolean := True;
   Enable_Tenancy       : constant Boolean := True;
   Enable_Observability : constant Boolean := True;
   Debug_Assertions     : constant Boolean := False;

   Configured_Max_Cores : constant Core_Count := 16;
   Max_Managed_Pages    : constant Positive   := 32_768;
   Default_Pool_Buffers : constant Positive   := 64;
   Max_TCP_Connections  : constant Positive   := 32;
   Max_Tenants          : constant Positive   := 16;
end NakedCore.Config;
