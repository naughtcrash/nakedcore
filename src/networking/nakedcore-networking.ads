------------------------------------------------------------------------------
--  NakedCore Networking Root Types, Byte-Order Helpers & RFC 1071 Checksum --
--  100% SPARK_Mode => On                                                   --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package NakedCore.Networking
  with Pure, SPARK_Mode => On
is

   Max_Frame_Bytes       : constant := 1_514;
   Ethernet_Header_Bytes : constant := 14;
   ARP_Payload_Bytes     : constant := 28;
   ARP_Frame_Bytes       : constant := Ethernet_Header_Bytes + ARP_Payload_Bytes;
   Min_IPv4_Header_Bytes : constant := 20;
   Max_IPv4_Header_Bytes : constant := 60;
   ICMP_Min_Bytes        : constant := 8;
   UDP_Header_Bytes      : constant := 8;
   Min_TCP_Header_Bytes  : constant := 20;
   Max_TCP_MSS           : constant := 1_400;

   subtype Frame_Buffer is Byte_Array (1 .. Max_Frame_Bytes);
   subtype Frame_Length is Natural range 0 .. Max_Frame_Bytes;

   subtype MAC_Address  is Byte_Array (1 .. 6);
   subtype IPv4_Address is Byte_Array (1 .. 4);
   subtype Port_Number  is Word_16;

   Broadcast_MAC : constant MAC_Address  := (others => 16#FF#);
   Zero_MAC      : constant MAC_Address  := (others => 0);
   Zero_IPv4     : constant IPv4_Address := (others => 0);

   EtherType_IPv4 : constant Word_16 := 16#0800#;
   EtherType_ARP  : constant Word_16 := 16#0806#;
   EtherType_IPv6 : constant Word_16 := 16#86DD#;

   IP_Proto_ICMP  : constant Byte := 1;
   IP_Proto_TCP   : constant Byte := 6;
   IP_Proto_UDP   : constant Byte := 17;

   type Static_IPv4_Config is record
      Local_MAC   : MAC_Address  := Zero_MAC;
      Local_IP    : IPv4_Address := (10, 0, 2, 15);
      Subnet_Mask : IPv4_Address := (255, 255, 255, 0);
      Gateway_IP  : IPv4_Address := (10, 0, 2, 2);
   end record;

   function Read_BE16 (Buf : Byte_Array; Pos : Positive) return Word_16 is
     (Shift_Left (Word_16 (Buf (Pos)), 8) or Word_16 (Buf (Pos + 1)))
     with Pre => Buf'Last >= 1
                 and then Pos >= Buf'First
                 and then Pos <= Buf'Last - 1;

   function Read_BE32 (Buf : Byte_Array; Pos : Positive) return Word_32
     with Pre => Buf'Last >= 3
                 and then Pos >= Buf'First
                 and then Pos <= Buf'Last - 3;

   procedure Write_BE16
     (Buf : in out Byte_Array;
      Pos : Positive;
      Val : Word_16)
     with Pre  => Buf'Last >= 1
                  and then Pos >= Buf'First
                  and then Pos <= Buf'Last - 1,
          Post => Read_BE16 (Buf, Pos) = Val
                  and then
                    (for all K in Buf'Range =>
                       (if K < Pos or else K > Pos + 1 then Buf (K) = Buf'Old (K)));

   procedure Write_BE32
     (Buf : in out Byte_Array;
      Pos : Positive;
      Val : Word_32)
     with Pre  => Buf'Last >= 3
                  and then Pos >= Buf'First
                  and then Pos <= Buf'Last - 3,
          Post =>
            (for all K in Buf'Range =>
               (if K < Pos or else K > Pos + 3 then Buf (K) = Buf'Old (K)));

   function Internet_Checksum
     (Buf        : Byte_Array;
      First_Byte : Positive;
      Byte_Count : Natural) return Word_16
     with Pre => Byte_Count <= Max_Frame_Bytes
                 and then Buf'Last >= Byte_Count
                 and then First_Byte >= Buf'First
                 and then (if Byte_Count > 0 then
                              First_Byte - 1 <= Buf'Last - Byte_Count);

   function Transport_Checksum
     (Src_IP     : IPv4_Address;
      Dst_IP     : IPv4_Address;
      Protocol   : Byte;
      Buf        : Byte_Array;
      First_Byte : Positive;
      Seg_Length : Positive) return Word_16
     with Pre => Seg_Length <= Max_Frame_Bytes
                 and then Buf'Last >= Seg_Length
                 and then First_Byte >= Buf'First
                 and then First_Byte - 1 <= Buf'Last - Seg_Length;

end NakedCore.Networking;
