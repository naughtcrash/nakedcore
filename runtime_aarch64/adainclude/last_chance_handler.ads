------------------------------------------------------------------------------
--  NakedCore Bare-Metal AArch64 Last Chance Handler (PL011 UART + PSCI)    --
------------------------------------------------------------------------------
with System;

package Last_Chance_Handler is
   pragma Preelaborate;

   procedure Last_Chance_Handler
     (Msg  : System.Address;
      Line : Integer)
     with Export,
          Convention    => C,
          External_Name => "__gnat_last_chance_handler",
          No_Return;

end Last_Chance_Handler;
