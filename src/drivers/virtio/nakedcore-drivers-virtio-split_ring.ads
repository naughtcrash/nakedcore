------------------------------------------------------------------------------
--  NakedCore Formally Verified VirtIO Split-Virtqueue DMA Lifecycle        --
--  100% SPARK_Mode => On (Corresponds to DMADescriptorLifecycle.tla):      --
--    1. Tracks descriptor ownership: Driver_Free -> Driver_Prepared ->     --
--       Device_Owned -> Driver_Free.                                       --
--    2. Prevents double-submission or out-of-range descriptor indices.     --
--    3. Rejects spurious/malformed device Used-Ring completions (fault     --
--       injection resilient).                                              --
--    4. Proves conservation: Free + Prepared + Inflight = Active_Size.     --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package NakedCore.Drivers.Virtio.Split_Ring
  with SPARK_Mode => On
is

   Max_Queue_Descriptors : constant := 32;
   subtype Desc_Count is Natural range 0 .. Max_Queue_Descriptors;
   subtype Desc_Index is Natural range 0 .. Max_Queue_Descriptors - 1;
   subtype Active_Queue_Size is Positive range 1 .. Max_Queue_Descriptors;

   type Descriptor_Ownership is
     (Desc_Unconfigured,
      Desc_Driver_Free,
      Desc_Driver_Prepared,
      Desc_Device_Owned);

   type Ownership_Array is array (Desc_Index) of Descriptor_Ownership;

   type Split_Ring_Tracker is record
      Active_Size     : Active_Queue_Size := Max_Queue_Descriptors;
      Hardware_Q_Size : Positive          := 256;
      Free_Count      : Desc_Count        := 0;
      Prepared_Count  : Desc_Count        := 0;
      Inflight_Count  : Desc_Count        := 0;
      Avail_Idx       : Word_16           := 0;
      Last_Used_Idx   : Word_16           := 0;
      Fault_Rejects   : Word_64           := 0;
      States          : Ownership_Array   := (others => Desc_Unconfigured);
   end record;

   function Count_State_Up_To
     (S     : Ownership_Array;
      Match : Descriptor_Ownership;
      Last  : Desc_Index) return Desc_Count
   is
     ((if Last = 0 then 0 else Count_State_Up_To (S, Match, Last - 1))
      + (if S (Last) = Match then 1 else 0))
     with Ghost,
          Subprogram_Variant => (Decreases => Last),
          Post => Count_State_Up_To'Result <= Last + 1;

   function Ring_Tracker_Invariant (T : Split_Ring_Tracker) return Boolean is
     (T.Hardware_Q_Size >= T.Active_Size
      and then T.Hardware_Q_Size <= 4096
      and then T.Free_Count =
        Count_State_Up_To (T.States, Desc_Driver_Free, T.Active_Size - 1)
      and then T.Prepared_Count =
        Count_State_Up_To (T.States, Desc_Driver_Prepared, T.Active_Size - 1)
      and then T.Inflight_Count =
        Count_State_Up_To (T.States, Desc_Device_Owned, T.Active_Size - 1)
      and then T.Free_Count + T.Prepared_Count + T.Inflight_Count = T.Active_Size
      and then
        (for all D in Desc_Index =>
           (if D < T.Active_Size then
               T.States (D) in Desc_Driver_Free | Desc_Driver_Prepared | Desc_Device_Owned
            else
               T.States (D) = Desc_Unconfigured)))
     with Ghost;

   procedure Initialize
     (T               : in out Split_Ring_Tracker;
      Active_Size     : Active_Queue_Size;
      Hardware_Q_Size : Positive)
     with Pre  => Hardware_Q_Size >= Active_Size and then Hardware_Q_Size <= 4096,
          Post => Ring_Tracker_Invariant (T)
                  and then T.Active_Size = Active_Size
                  and then T.Hardware_Q_Size = Hardware_Q_Size
                  and then T.Free_Count = Active_Size
                  and then T.Prepared_Count = 0
                  and then T.Inflight_Count = 0;

   procedure Acquire_Free_Descriptor
     (T        : in out Split_Ring_Tracker;
      Desc_Out : out Desc_Index;
      Status   : out Status_Code)
     with Pre  => Ring_Tracker_Invariant (T),
          Post => Ring_Tracker_Invariant (T)
                  and then T.Active_Size = T'Old.Active_Size
                  and then T.Hardware_Q_Size = T'Old.Hardware_Q_Size
                  and then
                    (if T'Old.Free_Count = 0 then
                        Status = Status_Capacity_Reached and then T = T'Old
                     else
                        Status = Status_OK
                        and then Desc_Out < T.Active_Size
                        and then T'Old.States (Desc_Out) = Desc_Driver_Free
                        and then T.States (Desc_Out) = Desc_Driver_Prepared
                        and then T.Free_Count = T'Old.Free_Count - 1
                        and then T.Prepared_Count = T'Old.Prepared_Count + 1
                        and then T.Inflight_Count = T'Old.Inflight_Count);

   procedure Submit_To_Device
     (T          : in out Split_Ring_Tracker;
      Desc       : Desc_Index;
      Avail_Slot : out Natural;
      New_Avail  : out Word_16;
      Status     : out Status_Code)
     with Pre  => Ring_Tracker_Invariant (T),
          Post => Ring_Tracker_Invariant (T)
                  and then T.Active_Size = T'Old.Active_Size
                  and then T.Hardware_Q_Size = T'Old.Hardware_Q_Size
                  and then
                    (if Desc >= T'Old.Active_Size
                       or else T'Old.States (Desc) /= Desc_Driver_Prepared
                     then
                        Status = Status_Invalid_State and then T = T'Old
                     else
                        Status = Status_OK
                        and then Avail_Slot < T.Hardware_Q_Size
                        and then T.States (Desc) = Desc_Device_Owned
                        and then T.Prepared_Count = T'Old.Prepared_Count - 1
                        and then T.Inflight_Count = T'Old.Inflight_Count + 1
                        and then T.Free_Count = T'Old.Free_Count);

   procedure Complete_From_Device
     (T             : in out Split_Ring_Tracker;
      Raw_Used_Desc : Word_32;
      Valid_Desc    : out Desc_Index;
      Status        : out Status_Code)
     with Pre  => Ring_Tracker_Invariant (T),
          Post => Ring_Tracker_Invariant (T)
                  and then T.Active_Size = T'Old.Active_Size
                  and then T.Hardware_Q_Size = T'Old.Hardware_Q_Size
                  and then
                    (if Raw_Used_Desc >= Word_32 (T'Old.Active_Size)
                       or else T'Old.States (Desc_Index (Raw_Used_Desc)) /= Desc_Device_Owned
                     then
                        Status = Status_Device_Error
                        and then T.Free_Count = T'Old.Free_Count
                        and then T.Inflight_Count = T'Old.Inflight_Count
                     else
                        Status = Status_OK
                        and then Valid_Desc = Desc_Index (Raw_Used_Desc)
                        and then T.States (Valid_Desc) = Desc_Driver_Free
                        and then T.Inflight_Count = T'Old.Inflight_Count - 1
                        and then T.Free_Count = T'Old.Free_Count + 1);

end NakedCore.Drivers.Virtio.Split_Ring;
