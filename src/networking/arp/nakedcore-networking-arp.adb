pragma SPARK_Mode (On);

with NakedCore.Networking.Ethernet;

package body NakedCore.Networking.ARP
  with SPARK_Mode => On
is

   function Same_Subnet
     (A, B, Mask : IPv4_Address) return Boolean
   is
     ((A (1) and Mask (1)) = (B (1) and Mask (1))
      and then (A (2) and Mask (2)) = (B (2) and Mask (2))
      and then (A (3) and Mask (3)) = (B (3) and Mask (3))
      and then (A (4) and Mask (4)) = (B (4) and Mask (4)));

   function Is_Valid_Unicast_MAC (M : MAC_Address) return Boolean is
     (M /= Zero_MAC and then (M (1) and 16#01#) = 0);

   procedure Initialize (Tbl : in out ARP_Table) is
   begin
      Tbl.Next_Evict := 1;
      Tbl.Entries    := (others => <>);
   end Initialize;

   procedure Learn_Mapping
     (Tbl    : in out ARP_Table;
      IP     : IPv4_Address;
      MAC    : MAC_Address;
      Now_Ms : Word_64)
   is
   begin
      if IP = Zero_IPv4 or else not Is_Valid_Unicast_MAC (MAC) then
         return;
      end if;

      --  1. Update existing entry if IP already cached
      for S in ARP_Slot loop
         if Tbl.Entries (S).State = ARP_Resolved
           and then Tbl.Entries (S).IP = IP
         then
            Tbl.Entries (S).MAC       := MAC;
            Tbl.Entries (S).Updated_T := Now_Ms;
            return;
         end if;
      end loop;

      --  2. Fill first empty slot
      for S in ARP_Slot loop
         if Tbl.Entries (S).State = ARP_Empty then
            Tbl.Entries (S) :=
              (State     => ARP_Resolved,
               IP        => IP,
               MAC       => MAC,
               Updated_T => Now_Ms);
            return;
         end if;
      end loop;

      --  3. Bounded round-robin eviction
      Tbl.Entries (Tbl.Next_Evict) :=
        (State     => ARP_Resolved,
         IP        => IP,
         MAC       => MAC,
         Updated_T => Now_Ms);
      if Tbl.Next_Evict = Max_ARP_Entries then
         Tbl.Next_Evict := 1;
      else
         Tbl.Next_Evict := Tbl.Next_Evict + 1;
      end if;
   end Learn_Mapping;

   procedure Lookup_MAC
     (Tbl     : ARP_Table;
      IP      : IPv4_Address;
      MAC_Out : out MAC_Address;
      Found   : out Boolean)
   is
   begin
      MAC_Out := Zero_MAC;
      Found   := False;

      if IP = (255, 255, 255, 255) then
         MAC_Out := Broadcast_MAC;
         Found   := True;
         return;
      end if;

      for S in ARP_Slot loop
         if Tbl.Entries (S).State = ARP_Resolved
           and then Tbl.Entries (S).IP = IP
         then
            MAC_Out := Tbl.Entries (S).MAC;
            Found   := True;
            return;
         end if;
      end loop;
   end Lookup_MAC;

   procedure Build_ARP_Frame
     (Out_Frame  : out Frame_Buffer;
      Out_Len    : out Frame_Length;
      Eth_Dst    : MAC_Address;
      Operation  : Word_16;
      Sender_MAC : MAC_Address;
      Sender_IP  : IPv4_Address;
      Target_MAC : MAC_Address;
      Target_IP  : IPv4_Address)
   is
      P : constant Positive := Ethernet_Header_Bytes + 1;
   begin
      Out_Frame := (others => 0);
      Ethernet.Write_Header (Out_Frame, Eth_Dst, Sender_MAC, EtherType_ARP);

      Write_BE16 (Out_Frame, P + 0, 1);           --  HTYPE = Ethernet (1)
      Write_BE16 (Out_Frame, P + 2, 16#0800#);    --  PTYPE = IPv4
      Out_Frame (P + 4) := 6;                     --  HLEN  = 6
      Out_Frame (P + 5) := 4;                     --  PLEN  = 4
      Write_BE16 (Out_Frame, P + 6, Operation);

      for I in 0 .. 5 loop
         Out_Frame (P + 8 + I)  := Sender_MAC (1 + I);
         Out_Frame (P + 18 + I) := Target_MAC (1 + I);
      end loop;

      for I in 0 .. 3 loop
         Out_Frame (P + 14 + I) := Sender_IP (1 + I);
         Out_Frame (P + 24 + I) := Target_IP (1 + I);
      end loop;

      Out_Len := ARP_Frame_Bytes;
   end Build_ARP_Frame;

   procedure Process_ARP_Frame
     (Tbl       : in out ARP_Table;
      Cfg       : Static_IPv4_Config;
      Frame     : Frame_Buffer;
      Frame_Len : Frame_Length;
      Now_Ms    : Word_64;
      Out_Frame : out Frame_Buffer;
      Out_Len   : out Frame_Length;
      Has_Reply : out Boolean;
      Status    : out Status_Code)
   is
      P          : constant Positive := Ethernet_Header_Bytes + 1;
      HType      : Word_16;
      PType      : Word_16;
      HLen       : Byte;
      PLen       : Byte;
      Op         : Word_16;
      Sender_MAC : MAC_Address  := Zero_MAC;
      Sender_IP  : IPv4_Address := Zero_IPv4;
      Target_IP  : IPv4_Address := Zero_IPv4;
   begin
      Out_Frame := (others => 0);
      Out_Len   := 0;
      Has_Reply := False;

      if Frame_Len < ARP_Frame_Bytes then
         Status := Status_Malformed_Input;
         return;
      end if;

      HType := Read_BE16 (Frame, P + 0);
      PType := Read_BE16 (Frame, P + 2);
      HLen  := Frame (P + 4);
      PLen  := Frame (P + 5);
      Op    := Read_BE16 (Frame, P + 6);

      if HType /= 1 or else PType /= 16#0800#
        or else HLen /= 6 or else PLen /= 4
        or else (Op /= ARP_Op_Request and then Op /= ARP_Op_Reply)
      then
         Status := Status_Malformed_Input;
         return;
      end if;

      for I in 0 .. 5 loop
         Sender_MAC (1 + I) := Frame (P + 8 + I);
      end loop;
      for I in 0 .. 3 loop
         Sender_IP (1 + I) := Frame (P + 14 + I);
         Target_IP (1 + I) := Frame (P + 24 + I);
      end loop;

      Learn_Mapping (Tbl, Sender_IP, Sender_MAC, Now_Ms);

      if Op = ARP_Op_Request and then Target_IP = Cfg.Local_IP then
         Build_ARP_Frame
           (Out_Frame  => Out_Frame,
            Out_Len    => Out_Len,
            Eth_Dst    => Sender_MAC,
            Operation  => ARP_Op_Reply,
            Sender_MAC => Cfg.Local_MAC,
            Sender_IP  => Cfg.Local_IP,
            Target_MAC => Sender_MAC,
            Target_IP  => Sender_IP);
         Has_Reply := True;
      end if;

      Status := Status_OK;
   end Process_ARP_Frame;

   procedure Resolve_Next_Hop
     (Tbl         : ARP_Table;
      Cfg         : Static_IPv4_Config;
      Dest_IP     : IPv4_Address;
      Dst_MAC_Out : out MAC_Address;
      ARP_Req_Out : out Frame_Buffer;
      ARP_Req_Len : out Frame_Length;
      Need_ARP    : out Boolean;
      Status      : out Status_Code)
   is
      Next_Hop : constant IPv4_Address :=
        (if Same_Subnet (Dest_IP, Cfg.Local_IP, Cfg.Subnet_Mask)
         then Dest_IP
         else Cfg.Gateway_IP);
      Found    : Boolean;
   begin
      ARP_Req_Out := (others => 0);
      ARP_Req_Len := 0;
      Need_ARP    := False;

      Lookup_MAC (Tbl, Next_Hop, Dst_MAC_Out, Found);
      if Found then
         Status := Status_OK;
         return;
      end if;

      Build_ARP_Frame
        (Out_Frame  => ARP_Req_Out,
         Out_Len    => ARP_Req_Len,
         Eth_Dst    => Broadcast_MAC,
         Operation  => ARP_Op_Request,
         Sender_MAC => Cfg.Local_MAC,
         Sender_IP  => Cfg.Local_IP,
         Target_MAC => Zero_MAC,
         Target_IP  => Next_Hop);
      Need_ARP := True;
      Status   := Status_Would_Block;
   end Resolve_Next_Hop;

end NakedCore.Networking.ARP;
