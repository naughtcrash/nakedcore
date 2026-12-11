------------------------------------------------------------------------------
--  NakedCore — Formally Verifiable Bare-Metal Infrastructure Framework     --
--  Root Core Types & Constants (100% SPARK_Mode => On)                     --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces;

package NakedCore
  with Pure, SPARK_Mode => On
is
   Version_Major : constant := 0;
   Version_Minor : constant := 1;
   Version_Patch : constant := 0;
   Version_Str   : constant String := "0.1.0";

   subtype Byte    is Interfaces.Unsigned_8;
   subtype Word_16 is Interfaces.Unsigned_16;
   subtype Word_32 is Interfaces.Unsigned_32;
   subtype Word_64 is Interfaces.Unsigned_64;

   subtype Phys_Addr is Interfaces.Unsigned_64;
   subtype Virt_Addr is Interfaces.Unsigned_64;

   Page_Size_Bytes : constant := 4_096;
   Cache_Line_Size : constant := 64;

   subtype Buffer_Index is Positive range 1 .. 65_536;
   type Byte_Array is array (Positive range <>) of Byte;

   Max_Supported_Cores : constant := 16;
   subtype Core_Count is Natural range 0 .. Max_Supported_Cores;
   subtype Core_ID    is Natural range 0 .. Max_Supported_Cores - 1;

   type Architecture_Kind is (Arch_X86_64, Arch_AArch64, Arch_RISCV64);

   type Status_Code is
     (Status_OK,
      Status_Not_Initialized,
      Status_Invalid_Argument,
      Status_Out_Of_Memory,
      Status_Quota_Exceeded,
      Status_Capacity_Reached,
      Status_Would_Block,
      Status_Not_Found,
      Status_Already_Exists,
      Status_Invalid_State,
      Status_Malformed_Input,
      Status_Checksum_Error,
      Status_Device_Error,
      Status_Timeout,
      Status_Unauthorized);

end NakedCore;
