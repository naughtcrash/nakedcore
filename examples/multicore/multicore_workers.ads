------------------------------------------------------------------------------
--  Milestone 3 Bare-Metal Multicore Worker Coordinator                     --
--  Exercises real SMP AP execution, cache-line-isolated per-core rings,    --
--  and Local APIC Interprocessor Interrupts (IPIs).                        --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with NakedCore; use NakedCore;

package Multicore_Workers is

   procedure Initialize_Queues;

   procedure Submit_Job_To_Core
     (Target : Core_ID;
      Val    : Word_64;
      Status : out Status_Code);

   procedure AP_Worker_Step (Core : Core_ID);

   function Completed_On_Core (Core : Core_ID) return Word_64;
   function Accumulator_On_Core (Core : Core_ID) return Word_64;

end Multicore_Workers;
