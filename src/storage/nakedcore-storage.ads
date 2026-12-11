------------------------------------------------------------------------------
--  NakedCore Optional Block-Device & Bounded Async I/O Subsystem           --
--  100% SPARK_Mode => On                                                   --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package NakedCore.Storage
  with SPARK_Mode => On
is

   Sector_Byte_Size   : constant := 512;
   Max_Async_Requests : constant := 16;
   Max_Transfer_Sectors : constant := 8;

   subtype Request_Count is Natural  range 0 .. Max_Async_Requests;
   subtype Request_Slot  is Positive range 1 .. Max_Async_Requests;
   subtype Sector_Span   is Natural  range 0 .. Max_Transfer_Sectors;

   type IO_Operation is (IO_Read, IO_Write, IO_Flush);
   type Request_State is (Req_Free, Req_Submitted, Req_Completed, Req_Failed);

   type Block_Request is record
      State         : Request_State := Req_Free;
      Op            : IO_Operation  := IO_Read;
      Start_LBA     : Word_64       := 0;
      Sector_Count  : Sector_Span   := 0;
      DMA_Slot_ID   : Natural       := 0;
      Tenant_ID     : Natural       := 0;
      Error_Detail  : Status_Code   := Status_OK;
   end record;

   type Request_Table is array (Request_Slot) of Block_Request;

   type Block_Device_Queue is record
      Device_Ready  : Boolean       := False;
      Total_Sectors : Word_64       := 0;
      Read_Only     : Boolean       := False;
      Inflight      : Request_Count := 0;
      Flushes_Done  : Word_64       := 0;
      IO_Errors     : Word_64       := 0;
      Requests      : Request_Table := (others => <>);
   end record;

   function Count_Submitted_Up_To
     (R : Request_Table; Last : Request_Slot) return Request_Count
   is
     ((if Last = 1 then 0 else Count_Submitted_Up_To (R, Last - 1))
      + (if R (Last).State = Req_Submitted then 1 else 0))
     with Ghost,
          Subprogram_Variant => (Decreases => Last),
          Post => Count_Submitted_Up_To'Result <= Last;

   function Storage_Invariant (Q : Block_Device_Queue) return Boolean is
     (Q.Inflight = Count_Submitted_Up_To (Q.Requests, Request_Slot'Last)
      and then
        (for all S in Request_Slot =>
           (if Q.Requests (S).State = Req_Submitted then
               Q.Device_Ready
               and then (if Q.Requests (S).Op in IO_Read | IO_Write then
                            Q.Requests (S).Sector_Count >= 1
                            and then Word_64 (Q.Requests (S).Sector_Count) <= Q.Total_Sectors
                            and then Q.Requests (S).Start_LBA <=
                              Q.Total_Sectors - Word_64 (Q.Requests (S).Sector_Count)))))
     with Ghost;

   procedure Initialize
     (Q             : in out Block_Device_Queue;
      Total_Sectors : Word_64;
      Read_Only     : Boolean)
     with Post => Storage_Invariant (Q)
                  and then Q.Inflight = 0
                  and then Q.Total_Sectors = Total_Sectors
                  and then Q.Device_Ready = (Total_Sectors > 0);

   procedure Submit_IO
     (Q            : in out Block_Device_Queue;
      Op           : IO_Operation;
      Start_LBA    : Word_64;
      Sector_Count : Sector_Span;
      DMA_Slot_ID  : Natural;
      Tenant_ID    : Natural;
      Slot_Out     : out Request_Slot;
      Status       : out Status_Code)
     with Pre  => Storage_Invariant (Q),
          Post => Storage_Invariant (Q)
                  and then Q.Total_Sectors = Q'Old.Total_Sectors
                  and then
                    (if Status = Status_OK then
                        Q'Old.Requests (Slot_Out).State = Req_Free
                        and then Q.Requests (Slot_Out).State = Req_Submitted
                        and then Q.Inflight = Q'Old.Inflight + 1
                     else
                        Q = Q'Old);

   procedure Complete_IO
     (Q         : in out Block_Device_Queue;
      Slot      : Request_Slot;
      Succeeded : Boolean;
      Status    : out Status_Code)
     with Pre  => Storage_Invariant (Q),
          Post => Storage_Invariant (Q)
                  and then
                    (if Q'Old.Requests (Slot).State /= Req_Submitted then
                        Status = Status_Invalid_State and then Q = Q'Old
                     else
                        Status = Status_OK
                        and then Q.Inflight = Q'Old.Inflight - 1
                        and then Q.Requests (Slot).State =
                                   (if Succeeded then Req_Completed else Req_Failed));

   procedure Reclaim_Request
     (Q      : in out Block_Device_Queue;
      Slot   : Request_Slot;
      Status : out Status_Code)
     with Pre  => Storage_Invariant (Q),
          Post => Storage_Invariant (Q)
                  and then
                    (if Q'Old.Requests (Slot).State in Req_Completed | Req_Failed then
                        Status = Status_OK
                        and then Q.Requests (Slot).State = Req_Free
                     else
                        Status = Status_Invalid_State and then Q = Q'Old);

end NakedCore.Storage;
