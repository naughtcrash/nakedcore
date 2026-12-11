------------------------------------------------------------------------------
--  NakedCore Security Profiles & Constant-Time Verification Primitives     --
--  100% SPARK_Mode => On                                                   --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package NakedCore.Security
  with Pure, SPARK_Mode => On
is

   --  Distinguishes logical SPARK/Ada tenant isolation from hardware-enforced
   --  address-space / IOMMU / hypervisor isolation (Section 10).
   type Isolation_Profile is
     (Profile_Trusted_Single_Service,
      Profile_Logical_Multi_Tenant,
      Profile_Hardware_Isolated_Multi_Tenant);

   function Supports_Untrusted_Native_Code
     (Profile : Isolation_Profile) return Boolean
   is
     (Profile = Profile_Hardware_Isolated_Multi_Tenant);

   function Constant_Time_Equal
     (A : Byte_Array;
      B : Byte_Array) return Boolean
     with Post => Constant_Time_Equal'Result = (A'Length = B'Length
                   and then (for all I in 0 .. A'Length - 1 =>
                               A (A'First + I) = B (B'First + I)));

end NakedCore.Security;
