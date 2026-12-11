------------------------------------------------------------------------------
--  NakedCore Host-Based Unit Test Suite                                    --
--  Tests hardware-independent SPARK packages natively with -gnata checks.  --
------------------------------------------------------------------------------
with Ada.Text_IO;                      use Ada.Text_IO;
with Interfaces;                       use Interfaces;
with NakedCore;                        use NakedCore;
with NakedCore.Memory;                 use NakedCore.Memory;
with NakedCore.Memory.Pages;           use NakedCore.Memory.Pages;
with NakedCore.Memory.Page_Tables;     use NakedCore.Memory.Page_Tables;
with NakedCore.Memory.Arena;           use NakedCore.Memory.Arena;
with NakedCore.Memory.Pools;           use NakedCore.Memory.Pools;
with NakedCore.Synchronization.Rings;  use NakedCore.Synchronization.Rings;
with NakedCore.Scheduling;             use NakedCore.Scheduling;
with NakedCore.Drivers.Virtio.Split_Ring; use NakedCore.Drivers.Virtio.Split_Ring;
with NakedCore.Networking;             use NakedCore.Networking;
with NakedCore.Networking.ARP;         use NakedCore.Networking.ARP;
with NakedCore.Networking.IPv4;        use NakedCore.Networking.IPv4;
with NakedCore.Networking.UDP;         use NakedCore.Networking.UDP;
with NakedCore.Networking.TCP;         use NakedCore.Networking.TCP;
with NakedCore.Networking.Stack;       use NakedCore.Networking.Stack;
with NakedCore.Storage;                use NakedCore.Storage;
with NakedCore.Security;               use NakedCore.Security;
with NakedCore.Tenancy;                use NakedCore.Tenancy;
with NakedCore.Observability;          use NakedCore.Observability;

procedure Test_Unit_Suite is

   Tests_Run : Natural := 0;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      Tests_Run := Tests_Run + 1;
      if not Cond then
         Put_Line ("[UNIT FAIL] " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

   procedure Test_Memory_Subsystems is
      Pages        : Page_Allocator;
      F1, F2, FDMA : Frame_Index;
      P1, P2, PDMA : Phys_Addr;
      St           : Status_Code;
      Map          : Address_Space_Map;
      Raw_PTE      : Word_64;
      Arena        : Bounded_Arena;
      AF, AL       : Arena_Index;
      Pool         : Buffer_Pool;
      H1, H2, OldH : Buffer_Handle;
   begin
      --  Pages
      Initialize (Pages, Base_Phys => 0, Reserved_Until => 16#0020_0000#);
      Register_Usable_Region (Pages, 16#0010_0000#, 16#0040_0000#);
      Check (Pages.Free_Count = 768, "Pages usable registration above reserved");

      Allocate_Page (Pages, 7, False, F1, P1, St);
      Check (St = Status_OK and then P1 >= 16#0020_0000#, "Pages alloc 1");
      Allocate_Page (Pages, 7, False, F2, P2, St);
      Check (St = Status_OK and then P1 /= P2, "Pages alloc 2 non-overlap");

      Allocate_Contiguous_DMA (Pages, 8, 7, FDMA, PDMA, St);
      Check (St = Status_OK and then Is_Page_Aligned (PDMA), "Pages contiguous DMA");

      Free_Page (Pages, F1, Expected_Owner => 99, Status => St);
      Check (St = Status_Unauthorized, "Pages cross-owner free rejected");
      Free_Page (Pages, F1, Expected_Owner => 7, Status => St);
      Check (St = Status_OK, "Pages owner free");
      Free_Page (Pages, F1, Expected_Owner => 7, Status => St);
      Check (St = Status_Invalid_State, "Pages double-free rejected");

      --  Page Tables & W^X
      Build_4K_PTE
        (16#0020_0000#,
         (Readable => True, Writable => True, Executable => True, Uncached => False),
         Raw_PTE, St);
      Check (St = Status_Invalid_Argument and then Raw_PTE = 0, "W^X rejects RWX PTE");

      Build_4K_PTE
        (16#0020_0000#,
         (Readable => True, Writable => False, Executable => True, Uncached => False),
         Raw_PTE, St);
      Check (St = Status_OK and then Entry_Is_WX_Safe (Raw_PTE), "RO+Exec PTE valid");

      Init_Address_Space (Map);
      Add_Verified_Region
        (Map, 16#0010_0000#, 16#0010_0000#,
         (Readable => True, Writable => False, Executable => True, Uncached => False), St);
      Check (St = Status_OK, "Add RX region");
      Add_Verified_Region
        (Map, 16#0018_0000#, 16#0010_0000#,
         (Readable => True, Writable => True, Executable => False, Uncached => False), St);
      Check (St = Status_Already_Exists, "Overlapping address region rejected");

      --  Arena
      Initialize (Arena, Capacity => 512);
      Allocate_Slice (Arena, 100, 64, AF, AL, St);
      Check (St = Status_OK and then AF = 1 and then AL = 100, "Arena slice 1");
      Allocate_Slice (Arena, 100, 64, AF, AL, St);
      Check (St = Status_OK and then AF = 129 and then AL = 228, "Arena 64B aligned slice 2");
      Reset_And_Zeroize (Arena);
      Check (Available_Bytes (Arena) = 512, "Arena reset restores capacity");

      --  Buffer Pool
      Initialize (Pool);
      Acquire (Pool, 0, 1, H1, St);
      Acquire (Pool, 0, 1, H2, St);
      Check (St = Status_OK and then H1.Index /= H2.Index, "Pool unique handles");
      Transfer_Ownership (Pool, H1, From_Core => 0, To_Core => 3, Status => St);
      Check (St = Status_OK and then Pool.Slots (H1.Index).Owner_Core = 3, "Pool core transfer");
      OldH := H1;
      Release (Pool, H1, St);
      Check (St = Status_OK and then not H1.Valid, "Pool release");
      Release (Pool, OldH, St);
      Check (St = Status_Invalid_State, "Pool stale epoch handle rejected");
      Release (Pool, H2, St);
      Check (Pool.Free_Slots = Pool_Capacity, "Pool full reclamation");
   end Test_Memory_Subsystems;

   procedure Test_Rings_Scheduler_And_Virtio is
      Rings  : Core_Ring_Set;
      Item   : Work_Item;
      Out_It : Work_Item;
      Sched  : Scheduler_Context;
      T1, T2 : Task_ID;
      Sel    : Optional_Task_ID;
      VRing  : Split_Ring_Tracker;
      D0     : Desc_Index;
      ASlot  : Natural;
      NAvail : Word_16;
      St     : Status_Code;
   begin
      Initialize_Ring_Set (Rings);
      Item := (Valid => True, Op_Code => 42, Payload_Arg => 999,
               Buffer_Slot => 3, Tenant_ID => 1, Source_Core => 0);
      Enqueue (Rings (1), Item, St);
      Check (St = Status_OK and then Rings (1).Count = 1, "Ring enqueue");
      Try_Steal_Work (Rings, Thief_Core => 2, Victim_Core => 1, Item => Out_It, Status => St);
      Check (St = Status_OK and then Out_It.Payload_Arg = 999 and then Rings (1).Count = 0,
             "Work-stealing conservation");

      Initialize (Sched, Model_Cooperative_Tasks, Active_Cores => 2);
      Spawn_Task (Sched, Pinned_Core => 0, Tenant_ID => 1, Work_Quantum => 1,
                  New_ID => T1, Status => St);
      Check (St = Status_OK, "Spawn T1");
      Spawn_Task (Sched, Pinned_Core => 5, Tenant_ID => 1, Work_Quantum => 1,
                  New_ID => T2, Status => St);
      Check (St = Status_Invalid_Argument, "Out-of-range core affinity rejected");

      Schedule_Next_On_Core (Sched, 0, Sel, St);
      Check (St = Status_OK and then Sel = T1, "Schedule T1 on core 0");
      Block_Current_On_Core (Sched, 0, St);
      Check (St = Status_OK and then Sched.Tasks (T1).State = Task_Blocked, "Block T1");
      Wake_Blocked_Task (Sched, T1, St);
      Check (St = Status_OK and then Sched.Tasks (T1).State = Task_Ready, "Wake T1");
      Schedule_Next_On_Core (Sched, 0, Sel, St);
      Complete_Current_On_Core (Sched, 0, St);
      Check (St = Status_OK and then Sched.Tasks (T1).State = Task_Completed, "Complete T1");

      Initialize (VRing, Active_Size => 8, Hardware_Q_Size => 16);
      Acquire_Free_Descriptor (VRing, D0, St);
      Check (St = Status_OK, "VirtIO desc acquire");
      Submit_To_Device (VRing, D0, ASlot, NAvail, St);
      Check (St = Status_OK and then VRing.Inflight_Count = 1, "VirtIO desc submit");
      Complete_From_Device (VRing, Raw_Used_Desc => 7, Valid_Desc => D0, Status => St);
      Check (St = Status_Device_Error, "VirtIO rejects unsubmitted descriptor completion");
      Complete_From_Device (VRing, Raw_Used_Desc => 0, Valid_Desc => D0, Status => St);
      Check (St = Status_OK and then VRing.Free_Count = 8, "VirtIO valid completion");
   end Test_Rings_Scheduler_And_Virtio;

   procedure Test_Networking_Protocols_And_Full_TCP is
      Server_Cfg : constant Static_IPv4_Config :=
        (Local_MAC   => (16#52#, 16#54#, 16#00#, 16#12#, 16#34#, 16#56#),
         Local_IP    => (10, 0, 2, 15),
         Subnet_Mask => (255, 255, 255, 0),
         Gateway_IP  => (10, 0, 2, 2));
      Client_Cfg : constant Static_IPv4_Config :=
        (Local_MAC   => (16#52#, 16#54#, 16#00#, 16#AA#, 16#BB#, 16#CC#),
         Local_IP    => (10, 0, 2, 2),
         Subnet_Mask => (255, 255, 255, 0),
         Gateway_IP  => (10, 0, 2, 1));

      Srv_Stack  : Network_Context;
      Cli_TCP    : TCP_Engine;
      Cli_Conn   : Connection_ID;
      Srv_Conn   : Optional_Conn;
      Wire_A     : Frame_Buffer;
      Len_A      : Frame_Length;
      Wire_B     : Frame_Buffer;
      Len_B      : Frame_Length;
      Has_Out    : Boolean;
      Ev         : Network_Event;
      IP_H       : IPv4_Header;
      Next_MAC   : MAC_Address;
      Need_ARP   : Boolean;
      Read_Buf   : Byte_Array (1 .. 64);
      Read_Len   : Natural;
      EOF_Flag   : Boolean;
      St         : Status_Code;
   begin
      Initialize (Srv_Stack, Server_Cfg.Local_MAC, Server_Cfg.Local_IP);
      Initialize (Cli_TCP);

      --  1. Outbound ARP next-hop resolution (miss -> ARP Request, learn -> hit)
      Resolve_Next_Hop (Srv_Stack.ARP, Srv_Stack.Config, (8, 8, 8, 8),
                        Next_MAC, Wire_A, Len_A, Need_ARP, St);
      Check (St = Status_Would_Block and then Need_ARP and then Len_A = ARP_Frame_Bytes,
             "Off-subnet outbound triggers ARP request for gateway");

      Build_ARP_Frame (Wire_A, Len_A, Broadcast_MAC, ARP_Op_Request,
                       Client_Cfg.Local_MAC, Client_Cfg.Local_IP,
                       Zero_MAC, Server_Cfg.Local_IP);
      Process_Inbound_Frame (Srv_Stack, Wire_A, Len_A, 10, Wire_B, Len_B, Has_Out, Ev);
      Check (Ev.Kind = Event_ARP_Handled and then Has_Out and then Len_B = ARP_Frame_Bytes,
             "Inbound ARP request produces ARP reply");

      Resolve_Next_Hop (Srv_Stack.ARP, Srv_Stack.Config, (8, 8, 8, 8),
                        Next_MAC, Wire_A, Len_A, Need_ARP, St);
      Check (St = Status_OK and then Next_MAC = Client_Cfg.Local_MAC,
             "Gateway MAC learned in ARP cache");

      --  2. UDP end-to-end build + checksum + parse
      Bind_Port (Srv_Stack.UDP, 5353, St);
      Build_Datagram_Frame
        (Tbl       => Srv_Stack.UDP,
         Cfg       => Client_Cfg,
         Dst_MAC   => Server_Cfg.Local_MAC,
         Dst_IP    => Server_Cfg.Local_IP,
         Src_Port  => 44_000,
         Dst_Port  => 5353,
         Payload   => (1 => 16#DE#, 2 => 16#AD#, 3 => 16#BE#, 4 => 16#EF#),
         Out_Frame => Wire_A,
         Out_Len   => Len_A,
         Status    => St);
      Check (St = Status_OK, "Build UDP datagram");
      Process_Inbound_Frame (Srv_Stack, Wire_A, Len_A, 20, Wire_B, Len_B, Has_Out, Ev);
      Check (Ev.Kind = Event_UDP_Datagram and then Ev.UDP_View.Payload_Len = 4,
             "UDP datagram parsed and dispatched");

      --  3. Full RFC 9293 Two-Peer TCP Handshake, Data Transfer & 4-Way Close:
      --     Client: Closed -> Syn_Sent -> Established -> Fin_Wait_1 -> Fin_Wait_2 -> Time_Wait -> Closed
      --     Server: Listen -> Syn_Received -> Established -> Close_Wait -> Last_Ack -> Closed
      Listen (Srv_Stack.TCP, 8080, St);
      Check (St = Status_OK, "Server TCP Listen");

      Connect (Cli_TCP, Client_Cfg, Server_Cfg.Local_MAC, Server_Cfg.Local_IP,
               50_000, 8080, 100, Cli_Conn, Wire_A, Len_A, Has_Out, St);
      Check (St = Status_OK and then Cli_TCP.Conns (Cli_Conn).State = TCP_Syn_Sent,
             "Client active Connect -> SYN_SENT");

      --  Server receives SYN -> enters SYN_RECEIVED (NOT Established!) and replies SYN|ACK
      Process_Inbound_Frame (Srv_Stack, Wire_A, Len_A, 105, Wire_B, Len_B, Has_Out, Ev);
      Srv_Conn := Ev.TCP_Conn;
      Check (Srv_Conn /= No_Connection
             and then Has_Out
             and then Srv_Stack.TCP.Conns (Srv_Conn).State = TCP_Syn_Received,
             "Server enters SYN_RECEIVED on SYN");

      --  Client receives SYN|ACK -> enters ESTABLISHED and sends ACK
      Parse_IPv4_Packet (Wire_B, Len_B, IP_H, St);
      Check (St = Status_OK, "Parse server SYN|ACK IPv4");
      declare
         Act_C : Optional_Conn;
      begin
         Process_Segment (Cli_TCP, Client_Cfg, Wire_B, Len_B, Server_Cfg.Local_MAC,
                          IP_H, 110, Act_C, Wire_A, Len_A, Has_Out, St);
         Check (St = Status_OK and then Has_Out
                and then Cli_TCP.Conns (Cli_Conn).State = TCP_Established,
                "Client transitions SYN_SENT -> ESTABLISHED");
      end;

      --  Server receives third-leg ACK -> transitions SYN_RECEIVED -> ESTABLISHED
      Process_Inbound_Frame (Srv_Stack, Wire_A, Len_A, 115, Wire_B, Len_B, Has_Out, Ev);
      Check (Srv_Stack.TCP.Conns (Srv_Conn).State = TCP_Established,
             "Server transitions SYN_RECEIVED -> ESTABLISHED");

      --  Client sends payload
      Send (Cli_TCP, Client_Cfg, Cli_Conn, (1 => 65, 2 => 66, 3 => 67),
            120, Wire_A, Len_A, Has_Out, St);
      Check (St = Status_OK and then Has_Out, "Client TCP Send");

      Process_Inbound_Frame (Srv_Stack, Wire_A, Len_A, 125, Wire_B, Len_B, Has_Out, Ev);
      Check (Has_Out, "Server ACKs TCP payload");
      Receive (Srv_Stack.TCP, Srv_Conn, Read_Buf, Read_Len, EOF_Flag, St);
      Check (St = Status_OK and then Read_Len = 3 and then Read_Buf (1) = 65,
             "Server receives exact TCP payload");

      --  Deliver server ACK to client
      Parse_IPv4_Packet (Wire_B, Len_B, IP_H, St);
      declare
         Act_C : Optional_Conn;
      begin
         Process_Segment (Cli_TCP, Client_Cfg, Wire_B, Len_B, Server_Cfg.Local_MAC,
                          IP_H, 130, Act_C, Wire_A, Len_A, Has_Out, St);
      end;

      --  Client initiates active Close (ESTABLISHED -> FIN_WAIT_1)
      Close (Cli_TCP, Client_Cfg, Cli_Conn, 140, Wire_A, Len_A, Has_Out, St);
      Check (St = Status_OK and then Cli_TCP.Conns (Cli_Conn).State = TCP_Fin_Wait_1,
             "Client active Close -> FIN_WAIT_1");

      --  Server receives FIN -> enters CLOSE_WAIT and sends ACK
      Process_Inbound_Frame (Srv_Stack, Wire_A, Len_A, 145, Wire_B, Len_B, Has_Out, Ev);
      Check (Has_Out and then Srv_Stack.TCP.Conns (Srv_Conn).State = TCP_Close_Wait,
             "Server transitions ESTABLISHED -> CLOSE_WAIT");

      --  Client receives ACK of FIN -> transitions FIN_WAIT_1 -> FIN_WAIT_2
      Parse_IPv4_Packet (Wire_B, Len_B, IP_H, St);
      declare
         Act_C : Optional_Conn;
      begin
         Process_Segment (Cli_TCP, Client_Cfg, Wire_B, Len_B, Server_Cfg.Local_MAC,
                          IP_H, 150, Act_C, Wire_A, Len_A, Has_Out, St);
         Check (Cli_TCP.Conns (Cli_Conn).State = TCP_Fin_Wait_2,
                "Client transitions FIN_WAIT_1 -> FIN_WAIT_2");
      end;

      --  Server closes its half -> transitions CLOSE_WAIT -> LAST_ACK
      Close (Srv_Stack.TCP, Srv_Stack.Config, Srv_Conn, 155, Wire_B, Len_B, Has_Out, St);
      Check (Has_Out and then Srv_Stack.TCP.Conns (Srv_Conn).State = TCP_Last_Ack,
             "Server transitions CLOSE_WAIT -> LAST_ACK");

      --  Client receives Server FIN -> transitions FIN_WAIT_2 -> TIME_WAIT and sends final ACK
      Parse_IPv4_Packet (Wire_B, Len_B, IP_H, St);
      declare
         Act_C : Optional_Conn;
      begin
         Process_Segment (Cli_TCP, Client_Cfg, Wire_B, Len_B, Server_Cfg.Local_MAC,
                          IP_H, 160, Act_C, Wire_A, Len_A, Has_Out, St);
         Check (Has_Out and then Cli_TCP.Conns (Cli_Conn).State = TCP_Time_Wait,
                "Client transitions FIN_WAIT_2 -> TIME_WAIT");
      end;

      --  Server receives final ACK -> transitions LAST_ACK -> CLOSED
      Process_Inbound_Frame (Srv_Stack, Wire_A, Len_A, 165, Wire_B, Len_B, Has_Out, Ev);
      Check (Srv_Stack.TCP.Conns (Srv_Conn).State = TCP_Closed,
             "Server transitions LAST_ACK -> CLOSED");

      --  Client TIME_WAIT timer expires -> transitions TIME_WAIT -> CLOSED
      Sweep_Timers (Cli_TCP, Client_Cfg, 5_000, Wire_A, Len_A, Has_Out);
      Check (Cli_TCP.Conns (Cli_Conn).State = TCP_Closed,
             "Client TIME_WAIT expiry -> CLOSED");
   end Test_Networking_Protocols_And_Full_TCP;

   procedure Test_Storage_Security_Tenancy_Observability is
      Blk  : Block_Device_Queue;
      Slot : Request_Slot;
      Ten  : Tenant_Manager;
      Obs  : Telemetry_Store;
      St   : Status_Code;
   begin
      Initialize (Blk, Total_Sectors => 1_024, Read_Only => False);
      Submit_IO (Blk, IO_Write, Start_LBA => 1_020, Sector_Count => 8,
                 DMA_Slot_ID => 1, Tenant_ID => 1, Slot_Out => Slot, Status => St);
      Check (St = Status_Invalid_Argument, "Storage LBA boundary overflow rejected");
      Submit_IO (Blk, IO_Read, Start_LBA => 100, Sector_Count => 4,
                 DMA_Slot_ID => 1, Tenant_ID => 1, Slot_Out => Slot, Status => St);
      Check (St = Status_OK and then Blk.Inflight = 1, "Storage valid async read");
      Complete_IO (Blk, Slot, Succeeded => True, Status => St);
      Reclaim_Request (Blk, Slot, St);
      Check (St = Status_OK and then Blk.Inflight = 0, "Storage complete & reclaim");

      Check (Constant_Time_Equal ((1, 2, 3, 4), (1, 2, 3, 4)), "Constant-time equal match");
      Check (not Constant_Time_Equal ((1, 2, 3, 4), (1, 2, 3, 5)), "Constant-time equal diff");
      Check (not Supports_Untrusted_Native_Code (Profile_Logical_Multi_Tenant),
             "Logical tenancy does not claim untrusted native code safety");

      Initialize (Ten, Profile_Logical_Multi_Tenant, System_Page_Capacity => 100);
      Provision_Tenant (Ten, 1, Pages_Limit => 60, Conns_Limit => 10,
                        Blocks_Limit => 100, CPU_Limit => 500, Net_Limit => 10_000, Status => St);
      Check (St = Status_OK, "Provision tenant 1");
      Provision_Tenant (Ten, 2, Pages_Limit => 50, Conns_Limit => 10,
                        Blocks_Limit => 100, CPU_Limit => 500, Net_Limit => 10_000, Status => St);
      Check (St = Status_Quota_Exceeded, "System over-commit rejected");
      Authorize_Resource (Ten, Requesting_ID => 2, Resource_Owner => 1, Status => St);
      Check (St = Status_Unauthorized, "Cross-tenant access rejected");
      Charge_Resources (Ten, 1, 20, 2, 10, 100, 1_000, St);
      Check (St = Status_OK, "Tenant resource charge");
      Teardown_And_Cleanup (Ten, 1, St);
      Check (St = Status_OK and then Ten.Reserved_Pages_Total = 0,
             "Tenant teardown reclaims 100% quota");

      Initialize (Obs, Enabled => False);
      Record_Event (Obs, 100, 0, Sev_Info, 1, 42);
      Check (Obs.Stored_Events = 0, "Disabled observability consumes zero events");
      Initialize (Obs, Enabled => True);
      for E in 1 .. 100 loop
         Record_Event (Obs, Word_64 (E), 0, Sev_Info, 1, Word_64 (E));
      end loop;
      Check (Obs.Stored_Events = Max_Structured_Events,
             "Observability ring strictly bounded under flood");
   end Test_Storage_Security_Tenancy_Observability;

begin
   Test_Memory_Subsystems;
   Test_Rings_Scheduler_And_Virtio;
   Test_Networking_Protocols_And_Full_TCP;
   Test_Storage_Security_Tenancy_Observability;
   Put_Line ("[UNIT PASS] All" & Natural'Image (Tests_Run) & " deterministic unit assertions passed.");
end Test_Unit_Suite;
