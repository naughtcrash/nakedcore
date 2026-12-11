pragma SPARK_Mode (On);

package body NakedCore.Storage
  with SPARK_Mode => On
is

   procedure Lemma_All_Free
     (R    : Request_Table;
      Upto : Request_Slot)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all S in 1 .. Upto => R (S).State = Req_Free),
          Post => Count_Submitted_Up_To (R, Upto) = 0
   is
   begin
      if Upto > 1 then
         Lemma_All_Free (R, Upto - 1);
      end if;
   end Lemma_All_Free;

   procedure Lemma_Req_Update
     (R_Old : Request_Table;
      R_New : Request_Table;
      Idx   : Request_Slot;
      Upto  : Request_Slot)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all S in Request_Slot =>
                     (if S /= Idx then R_New (S) = R_Old (S))),
          Post =>
            (if Upto < Idx then
                Count_Submitted_Up_To (R_New, Upto) =
                Count_Submitted_Up_To (R_Old, Upto)
             else
                Integer (Count_Submitted_Up_To (R_New, Upto)) -
                Integer (Count_Submitted_Up_To (R_Old, Upto)) =
                  (if R_New (Idx).State = Req_Submitted then 1 else 0) -
                  (if R_Old (Idx).State = Req_Submitted then 1 else 0))
   is
   begin
      if Upto > 1 then
         Lemma_Req_Update (R_Old, R_New, Idx, Upto - 1);
      end if;
   end Lemma_Req_Update;

   procedure Initialize
     (Q             : in out Block_Device_Queue;
      Total_Sectors : Word_64;
      Read_Only     : Boolean)
   is
   begin
      Q.Device_Ready  := (Total_Sectors > 0);
      Q.Total_Sectors := Total_Sectors;
      Q.Read_Only     := Read_Only;
      Q.Inflight      := 0;
      Q.Flushes_Done  := 0;
      Q.IO_Errors     := 0;
      for S in Request_Slot loop
         pragma Loop_Invariant
           (for all K in 1 .. S - 1 => Q.Requests (K).State = Req_Free);
         Q.Requests (S) := (others => <>);
      end loop;
      Lemma_All_Free (Q.Requests, Request_Slot'Last);
   end Initialize;

   procedure Submit_IO
     (Q            : in out Block_Device_Queue;
      Op           : IO_Operation;
      Start_LBA    : Word_64;
      Sector_Count : Sector_Span;
      DMA_Slot_ID  : Natural;
      Tenant_ID    : Natural;
      Slot_Out     : out Request_Slot;
      Status       : out Status_Code)
   is
   begin
      Slot_Out := 1;

      if not Q.Device_Ready then
         Status := Status_Not_Initialized;
         return;
      end if;

      if (Op = IO_Write or else Op = IO_Flush) and then Q.Read_Only then
         Status := Status_Unauthorized;
         return;
      end if;

      if Op in IO_Read | IO_Write then
         if Sector_Count = 0
           or else Word_64 (Sector_Count) > Q.Total_Sectors
           or else Start_LBA > Q.Total_Sectors - Word_64 (Sector_Count)
         then
            Status := Status_Invalid_Argument;
            return;
         end if;
      elsif Sector_Count /= 0 then
         Status := Status_Invalid_Argument;
         return;
      end if;

      if Q.Inflight = Max_Async_Requests then
         Status := Status_Capacity_Reached;
         return;
      end if;

      for S in Request_Slot loop
         if Q.Requests (S).State = Req_Free then
            declare
               Old_R : constant Request_Table := Q.Requests with Ghost;
            begin
               Q.Requests (S) :=
                 (State        => Req_Submitted,
                  Op           => Op,
                  Start_LBA    => Start_LBA,
                  Sector_Count => Sector_Count,
                  DMA_Slot_ID  => DMA_Slot_ID,
                  Tenant_ID    => Tenant_ID,
                  Error_Detail => Status_OK);
               Lemma_Req_Update (Old_R, Q.Requests, S, Request_Slot'Last);
               Q.Inflight := Q.Inflight + 1;
               Slot_Out   := S;
               Status     := Status_OK;
               return;
            end;
         end if;
      end loop;

      Status := Status_Capacity_Reached;
   end Submit_IO;

   procedure Complete_IO
     (Q         : in out Block_Device_Queue;
      Slot      : Request_Slot;
      Succeeded : Boolean;
      Status    : out Status_Code)
   is
   begin
      if Q.Requests (Slot).State /= Req_Submitted then
         Status := Status_Invalid_State;
         return;
      end if;

      declare
         Old_R : constant Request_Table := Q.Requests with Ghost;
      begin
         if Succeeded then
            Q.Requests (Slot).State        := Req_Completed;
            Q.Requests (Slot).Error_Detail := Status_OK;
            if Q.Requests (Slot).Op = IO_Flush
              and then Q.Flushes_Done < Word_64'Last
            then
               Q.Flushes_Done := Q.Flushes_Done + 1;
            end if;
         else
            Q.Requests (Slot).State        := Req_Failed;
            Q.Requests (Slot).Error_Detail := Status_Device_Error;
            if Q.IO_Errors < Word_64'Last then
               Q.IO_Errors := Q.IO_Errors + 1;
            end if;
         end if;

         Lemma_Req_Update (Old_R, Q.Requests, Slot, Request_Slot'Last);
         Q.Inflight := Q.Inflight - 1;
         Status     := Status_OK;
      end;
   end Complete_IO;

   procedure Reclaim_Request
     (Q      : in out Block_Device_Queue;
      Slot   : Request_Slot;
      Status : out Status_Code)
   is
   begin
      if Q.Requests (Slot).State not in Req_Completed | Req_Failed then
         Status := Status_Invalid_State;
         return;
      end if;

      declare
         Old_R : constant Request_Table := Q.Requests with Ghost;
      begin
         Q.Requests (Slot) := (others => <>);
         Lemma_Req_Update (Old_R, Q.Requests, Slot, Request_Slot'Last);
         Status := Status_OK;
      end;
   end Reclaim_Request;

end NakedCore.Storage;
