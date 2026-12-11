pragma SPARK_Mode (On);

package body NakedCore.Networking
  with SPARK_Mode => On
is

   function Read_BE32 (Buf : Byte_Array; Pos : Positive) return Word_32 is
   begin
      return Shift_Left (Word_32 (Buf (Pos)), 24)
        or Shift_Left (Word_32 (Buf (Pos + 1)), 16)
        or Shift_Left (Word_32 (Buf (Pos + 2)), 8)
        or Word_32 (Buf (Pos + 3));
   end Read_BE32;

   procedure Write_BE16
     (Buf : in out Byte_Array;
      Pos : Positive;
      Val : Word_16)
   is
   begin
      Buf (Pos)     := Byte (Shift_Right (Val, 8) and 16#FF#);
      Buf (Pos + 1) := Byte (Val and 16#FF#);
   end Write_BE16;

   procedure Write_BE32
     (Buf : in out Byte_Array;
      Pos : Positive;
      Val : Word_32)
   is
   begin
      Buf (Pos)     := Byte (Shift_Right (Val, 24) and 16#FF#);
      Buf (Pos + 1) := Byte (Shift_Right (Val, 16) and 16#FF#);
      Buf (Pos + 2) := Byte (Shift_Right (Val, 8) and 16#FF#);
      Buf (Pos + 3) := Byte (Val and 16#FF#);
   end Write_BE32;

   function Fold_Sum (Acc_In : Word_32) return Word_16 is
      Acc : Word_32 := Acc_In;
   begin
      Acc := (Acc and 16#FFFF#) + Shift_Right (Acc, 16);
      Acc := (Acc and 16#FFFF#) + Shift_Right (Acc, 16);
      return not Word_16 (Acc and 16#FFFF#);
   end Fold_Sum;

   function Internet_Checksum
     (Buf        : Byte_Array;
      First_Byte : Positive;
      Byte_Count : Natural) return Word_16
   is
      Sum   : Word_32 := 0;
      Pairs : constant Natural := Byte_Count / 2;
   begin
      if Byte_Count = 0 then
         return 16#FFFF#;
      end if;

      for P in 0 .. Pairs - 1 loop
         pragma Loop_Invariant (Sum <= Word_32 (P) * 16#FFFF#);
         declare
            Idx : constant Positive := First_Byte + P * 2;
         begin
            Sum := Sum + Word_32 (Read_BE16 (Buf, Idx));
         end;
      end loop;

      if (Byte_Count mod 2) = 1 then
         Sum := Sum + Shift_Left (Word_32 (Buf ((First_Byte - 1) + Byte_Count)), 8);
      end if;

      return Fold_Sum (Sum);
   end Internet_Checksum;

   function Transport_Checksum
     (Src_IP     : IPv4_Address;
      Dst_IP     : IPv4_Address;
      Protocol   : Byte;
      Buf        : Byte_Array;
      First_Byte : Positive;
      Seg_Length : Positive) return Word_16
   is
      Sum   : Word_32 := 0;
      Pairs : constant Natural := Seg_Length / 2;
   begin
      --  IPv4 12-byte Pseudo-Header
      Sum := Sum + Word_32 (Read_BE16 (Src_IP, 1));
      Sum := Sum + Word_32 (Read_BE16 (Src_IP, 3));
      Sum := Sum + Word_32 (Read_BE16 (Dst_IP, 1));
      Sum := Sum + Word_32 (Read_BE16 (Dst_IP, 3));
      Sum := Sum + Word_32 (Protocol);
      Sum := Sum + Word_32 (Seg_Length);

      for P in 0 .. Pairs - 1 loop
         pragma Loop_Invariant (Sum <= Word_32 (6 + P) * 16#FFFF#);
         declare
            Idx : constant Positive := First_Byte + P * 2;
         begin
            Sum := Sum + Word_32 (Read_BE16 (Buf, Idx));
         end;
      end loop;

      if (Seg_Length mod 2) = 1 then
         Sum := Sum + Shift_Left (Word_32 (Buf ((First_Byte - 1) + Seg_Length)), 8);
      end if;

      return Fold_Sum (Sum);
   end Transport_Checksum;

end NakedCore.Networking;
