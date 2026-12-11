pragma SPARK_Mode (On);

package body NakedCore.Memory.Arena
  with SPARK_Mode => On
is

   procedure Initialize
     (A        : out Bounded_Arena;
      Capacity : Arena_Offset := Max_Arena_Bytes)
   is
   begin
      A.Capacity    := Capacity;
      A.Used        := 0;
      A.Alloc_Count := 0;
      A.Storage     := (others => 0);
   end Initialize;

   procedure Allocate_Slice
     (A          : in out Bounded_Arena;
      Size_Bytes : Positive;
      Alignment  : Valid_Alignment;
      First_Idx  : out Arena_Index;
      Last_Idx   : out Arena_Index;
      Status     : out Status_Code)
   is
      Rem_Align : constant Natural := A.Used mod Alignment;
      Pad       : constant Natural :=
        (if Rem_Align = 0 then 0 else Alignment - Rem_Align);
   begin
      First_Idx := 1;
      Last_Idx  := 1;

      if Size_Bytes > A.Capacity
        or else Pad > A.Capacity - A.Used
        or else Size_Bytes > A.Capacity - (A.Used + Pad)
      then
         Status := Status_Out_Of_Memory;
         return;
      end if;

      declare
         Start_Off : constant Natural := A.Used + Pad;
         End_Off   : constant Natural := Start_Off + Size_Bytes;
      begin
         First_Idx     := Start_Off + 1;
         Last_Idx      := End_Off;
         A.Used        := End_Off;
         A.Alloc_Count := A.Alloc_Count + 1;
         Status        := Status_OK;
      end;
   end Allocate_Slice;

   procedure Reset_And_Zeroize (A : in out Bounded_Arena) is
      Prev_Used : constant Arena_Offset := A.Used;
   begin
      for I in 1 .. Prev_Used loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 => A.Storage (K) = 0);
         A.Storage (I) := 0;
      end loop;
      A.Used        := 0;
      A.Alloc_Count := 0;
   end Reset_And_Zeroize;

end NakedCore.Memory.Arena;
