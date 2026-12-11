------------------------------------------------------------------------------
--  NakedCore Minimal Application Template                                  --
--  Copy this directory and adjust nakedcore.gpr scenario switches to build --
--  a custom independently bootable bare-metal server image.                --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with NakedCore.Boot;
with NakedCore.Drivers.Serial;

procedure App_Main
  with SPARK_Mode => On
is
begin
   NakedCore.Boot.Initialize (Emit_Banner => True);
   NakedCore.Drivers.Serial.Put_Line ("Application template initialized");
   NakedCore.Drivers.Serial.Put_Line ("NAKEDCORE_BOOT_OK");
   NakedCore.Boot.Shutdown (Success => True);
end App_Main;
