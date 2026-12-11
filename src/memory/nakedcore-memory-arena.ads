------------------------------------------------------------------------------
--  NakedCore Bounded Arena / Bump Allocator                                --
--  Formally Verified (SPARK_Mode => On):                                   --
--    1. Monotonic non-overlapping allocations within bounded static buffer --
--    2. Exact alignment (1, 2, 4, 8, 16, 64, 4096) without overflow        --
--    3. Controlled exhaustion (Status_Out_Of_Memory, state unchanged)      --
--    4. Full reclamation and zeroization on Reset                          --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Memory.Arena
  with SPARK_Mode => On
is

   Max_Arena_Bytes : constant := 65_536;
   subtype Arena_Offset is Natural range 0 .. Max_Arena_Bytes;
   subtype Arena_Index  is Positive range 1 .. Max_Arena_Bytes;
   subtype Valid_Alignment is Positive
     with Static_Predicate => Valid_Alignment in 1 | 2 | 4 | 8 | 16 | 64 | 4096;

   subtype Arena_Storage is Byte_Array (Arena_Index);

   type Bounded_Arena is record
      Capacity    : Arena_Offset  := Max_Arena_Bytes;
      Used        : Arena_Offset  := 0;
      Alloc_Count : Natural       := 0;
      Storage     : Arena_Storage := (others => 0);
   end record;

   function Arena_Invariant (A : Bounded_Arena) return Boolean is
     (A.Used <= A.Capacity
      and then A.Alloc_Count <= A.Used);

   function Available_Bytes (A : Bounded_Arena) return Arena_Offset is
     (A.Capacity - A.Used)
     with Pre => Arena_Invariant (A);

   procedure Initialize
     (A        : out Bounded_Arena;
      Capacity : Arena_Offset := Max_Arena_Bytes)
     with Pre  => Capacity <= Max_Arena_Bytes,
          Post => Arena_Invariant (A)
                  and then A.Capacity = Capacity
                  and then A.Used = 0
                  and then A.Alloc_Count = 0
                  and then (for all I in Arena_Index => A.Storage (I) = 0);

   procedure Allocate_Slice
     (A           : in out Bounded_Arena;
      Size_Bytes  : Positive;
      Alignment   : Valid_Alignment;
      First_Idx   : out Arena_Index;
      Last_Idx    : out Arena_Index;
      Status      : out Status_Code)
     with Pre  => Arena_Invariant (A),
          Post => Arena_Invariant (A)
                  and then A.Capacity = A'Old.Capacity
                  and then
                    (if Status = Status_OK then
                        First_Idx >= A'Old.Used + 1
                        and then ((First_Idx - 1) mod Alignment) = 0
                        and then Last_Idx - First_Idx + 1 = Size_Bytes
                        and then Last_Idx <= A.Capacity
                        and then A.Used = Last_Idx
                        and then A.Alloc_Count = A'Old.Alloc_Count + 1
                     else
                        Status = Status_Out_Of_Memory
                        and then A = A'Old);

   procedure Reset_And_Zeroize (A : in out Bounded_Arena)
     with Pre  => Arena_Invariant (A),
          Post => Arena_Invariant (A)
                  and then A.Capacity = A'Old.Capacity
                  and then A.Used = 0
                  and then A.Alloc_Count = 0
                  and then Available_Bytes (A) = A.Capacity
                  and then (for all I in 1 .. A'Old.Used => A.Storage (I) = 0);

end NakedCore.Memory.Arena;
