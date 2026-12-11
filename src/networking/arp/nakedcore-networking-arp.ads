------------------------------------------------------------------------------
--  NakedCore RFC 826 ARP Parser, Serializer & Bounded ARP Cache            --
--  100% SPARK_Mode => On                                                   --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Networking.ARP
  with SPARK_Mode => On
is

   ARP_Op_Request : constant Word_16 := 1;
   ARP_Op_Reply   : constant Word_16 := 2;

   Max_ARP_Entries : constant := 16;
   subtype ARP_Slot is Positive range 1 .. Max_ARP_Entries;

   type ARP_Entry_State is (ARP_Empty, ARP_Resolved);

   type ARP_Cache_Entry is record
      State     : ARP_Entry_State := ARP_Empty;
      IP        : IPv4_Address    := Zero_IPv4;
      MAC       : MAC_Address     := Zero_MAC;
      Updated_T : Word_64         := 0;
   end record;

   type ARP_Entry_Array is array (ARP_Slot) of ARP_Cache_Entry;

   type ARP_Table is record
      Next_Evict : ARP_Slot        := 1;
      Entries    : ARP_Entry_Array := (others => <>);
   end record;

   procedure Initialize (Tbl : in out ARP_Table);

   procedure Learn_Mapping
     (Tbl    : in out ARP_Table;
      IP     : IPv4_Address;
      MAC    : MAC_Address;
      Now_Ms : Word_64);

   procedure Lookup_MAC
     (Tbl     : ARP_Table;
      IP      : IPv4_Address;
      MAC_Out : out MAC_Address;
      Found   : out Boolean);

   procedure Build_ARP_Frame
     (Out_Frame  : out Frame_Buffer;
      Out_Len    : out Frame_Length;
      Eth_Dst    : MAC_Address;
      Operation  : Word_16;
      Sender_MAC : MAC_Address;
      Sender_IP  : IPv4_Address;
      Target_MAC : MAC_Address;
      Target_IP  : IPv4_Address)
     with Post => Out_Len = ARP_Frame_Bytes;

   procedure Process_ARP_Frame
     (Tbl        : in out ARP_Table;
      Cfg        : Static_IPv4_Config;
      Frame      : Frame_Buffer;
      Frame_Len  : Frame_Length;
      Now_Ms     : Word_64;
      Out_Frame  : out Frame_Buffer;
      Out_Len    : out Frame_Length;
      Has_Reply  : out Boolean;
      Status     : out Status_Code)
     with Post => (if Has_Reply then Out_Len = ARP_Frame_Bytes else Out_Len = 0);

   procedure Resolve_Next_Hop
     (Tbl         : ARP_Table;
      Cfg         : Static_IPv4_Config;
      Dest_IP     : IPv4_Address;
      Dst_MAC_Out : out MAC_Address;
      ARP_Req_Out : out Frame_Buffer;
      ARP_Req_Len : out Frame_Length;
      Need_ARP    : out Boolean;
      Status      : out Status_Code)
     with Post =>
       (if Status = Status_OK then not Need_ARP
        elsif Need_ARP then ARP_Req_Len = ARP_Frame_Bytes);

end NakedCore.Networking.ARP;
