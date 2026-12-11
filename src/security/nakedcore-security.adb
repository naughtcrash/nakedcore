pragma SPARK_Mode (On);

package body NakedCore.Security
  with SPARK_Mode => On
is

   function Constant_Time_Equal
     (A : Byte_Array;
      B : Byte_Array) return Boolean
   is
      Diff : Byte := 0;
   begin
      if A'Length /= B'Length then
         return False;
      end if;

      if A'Length = 0 then
         return True;
      end if;

      for Off in 0 .. A'Length - 1 loop
         pragma Loop_Invariant
           ((Diff = 0) =
              (for all K in 0 .. Off - 1 =>
                 A (A'First + K) = B (B'First + K)));
         Diff := Diff or (A (A'First + Off) xor B (B'First + Off));
      end loop;

      return Diff = 0;
   end Constant_Time_Equal;

end NakedCore.Security;
