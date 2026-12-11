------------------------------------------------------------------------------
--  NakedCore RFC 768 UDP Parser, Bounded Endpoint Table & Frame Builder    --
--  100% SPARK_Mode => On                                                   --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with NakedCore.Networking.IPv4; use NakedCore.Networking.IPv4;

package NakedCore.Networking.UDP
  with SPARK_Mode => On
is

   Max_UDP_Payload_Bytes : constant :=
     Max_Frame_Bytes - (Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + UDP_Header_Bytes);

   Max_UDP_Endpoints : constant := 8;
   subtype Endpoint_Slot is Positive range 1 .. Max_UDP_Endpoints;

   type UDP_Listener is record
      Active       : Boolean     := False;
      Port         : Port_Number := 0;
      Packets_Rx   : Word_64     := 0;
      Bytes_Rx     : Word_64     := 0;
   end record;

   type Listener_Array is array (Endpoint_Slot) of UDP_Listener;

   type UDP_Table is record
      Next_IP_Ident : Word_16        := 100;
      Listeners     : Listener_Array := (others => <>);
   end record;

   type UDP_Datagram_View is record
      Src_IP        : IPv4_Address := Zero_IPv4;
      Dst_IP        : IPv4_Address := Zero_IPv4;
      Src_Port      : Port_Number  := 0;
      Dst_Port      : Port_Number  := 0;
      Payload_First : Positive     := 43;
      Payload_Len   : Natural      := 0;
   end record;

   procedure Initialize (Tbl : in out UDP_Table);

   procedure Bind_Port
     (Tbl    : in out UDP_Table;
      Port   : Port_Number;
      Status : out Status_Code);

   procedure Unbind_Port
     (Tbl    : in out UDP_Table;
      Port   : Port_Number;
      Status : out Status_Code);

   function Is_Port_Bound
     (Tbl  : UDP_Table;
      Port : Port_Number) return Boolean;

   procedure Parse_Datagram
     (Tbl       : in out UDP_Table;
      Frame     : Frame_Buffer;
      Frame_Len : Frame_Length;
      IP_Hdr    : IPv4_Header;
      View      : out UDP_Datagram_View;
      Matched   : out Boolean;
      Status    : out Status_Code)
     with Pre  => IP_Hdr.Payload_First >= 35
                  and then IP_Hdr.Payload_First <= Max_Frame_Bytes
                  and then IP_Hdr.Payload_Len <= Max_Frame_Bytes - 34
                  and then IP_Hdr.Payload_First - 1 + IP_Hdr.Payload_Len <= Frame_Len,
          Post =>
            (if Status = Status_OK then
                View.Payload_Len <= Max_UDP_Payload_Bytes
                and then View.Payload_First >= 43
                and then View.Payload_First - 1 + View.Payload_Len <= Frame_Len);

   procedure Build_Datagram_Frame
     (Tbl       : in out UDP_Table;
      Cfg       : Static_IPv4_Config;
      Dst_MAC   : MAC_Address;
      Dst_IP    : IPv4_Address;
      Src_Port  : Port_Number;
      Dst_Port  : Port_Number;
      Payload   : Byte_Array;
      Out_Frame : out Frame_Buffer;
      Out_Len   : out Frame_Length;
      Status    : out Status_Code)
     with Post =>
       (if Status = Status_OK then
           Out_Len = Ethernet_Header_Bytes + Min_IPv4_Header_Bytes + UDP_Header_Bytes + Payload'Length
        else
           Out_Len = 0);

end NakedCore.Networking.UDP;
