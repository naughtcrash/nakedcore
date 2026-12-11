------------------------------------------------------------------------------
--  Milestone 1 & 5 Minimal Bootable Application: Hello NakedCore           --
--  Selects ONLY foundation Boot + Serial modules (Minimal profile).        --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with NakedCore.Boot;
with NakedCore.Drivers.Serial;

procedure Hello_Main
  with SPARK_Mode => On
is
begin
   NakedCore.Boot.Initialize (Emit_Banner => True);
   NakedCore.Drivers.Serial.Put_Line ("NAKEDCORE_BOOT_OK");
   NakedCore.Boot.Shutdown (Success => True);
end Hello_Main;
