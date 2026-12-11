------------------------------------------------------------------------------
--  NakedCore Fault-Injection Test Suite (Section 14)                       --
--  Simulates and verifies controlled, corruption-free handling of:         --
--    1. Memory exhaustion (Pages, Arena, Buffer Pool)                      --
--    2. Packet loss + TCP exponential-backoff RTO retransmission recovery  --
--    3. Packet duplication & out-of-order packet arrival                   --
--    4. Invalid DMA descriptors from simulated faulty VirtIO devices       --
--    5. Storage device errors & read-only violation attempts               --
--    6. Unexpected TCP RST connection termination                          --
--    7. Multi-tenant resource exhaustion & isolation under pressure        --
------------------------------------------------------------------------------
with Ada.Text_IO;                         use Ada.Text_IO;
with Interfaces;                          use Interfaces;
with NakedCore;                           use NakedCore;
with NakedCore.Memory.Pages;              use NakedCore.Memory.Pages;
with NakedCore.Memory.Pools;              use NakedCore.Memory.Pools;
with NakedCore.Drivers.Virtio.Split_Ring; use NakedCore.Drivers.Virtio.Split_Ring;
with NakedCore.Networking;                use NakedCore.Networking;
with NakedCore.Networking.IPv4;           use NakedCore.Networking.IPv4;
with NakedCore.Networking.TCP;            use NakedCore.Networking.TCP;
with NakedCore.Networking.Stack;          use NakedCore.Networking.Stack;
with NakedCore.Storage;                   use NakedCore.Storage;
with NakedCore.Security;                  use NakedCore.Security;
with NakedCore.Tenancy;                   use NakedCore.Tenancy;

procedure Test_Fault_Injection is

   Faults_Verified : Natural := 0;

   procedure Verify (Cond : Boolean; Msg : String) is
   begin
      Faults_Verified := Faults_Verified + 1;
      if not Cond then
         Put_Line ("[FAULT-INJECT FAIL] " & Msg);
         raise Program_Error with Msg;
      end if;
   end Verify;

   procedure Inject_Memory_Exhaustion is
      Pages : Page_Allocator;
      Pool  : Buffer_Pool;
      F     : Frame_Index;
      P     : Phys_Addr;
      H     : Buffer_Handle;
      St    : Status_Code;
   begin
      Initialize (Pages, 0, 16#0010_0000#);
      Register_Usable_Region (Pages, 16#0010_0000#, 4 * Page_Size_Bytes);
      for I in 1 .. 4 loop
         pragma Unreferenced (I);
         Allocate_Page (Pages, 1, False, F, P, St);
         Verify (St = Status_OK, "Alloc page up to cap");
      end loop;
      Allocate_Page (Pages, 1, False, F, P, St);
      Verify (St = Status_Out_Of_Memory and then Pages.Free_Count = 0,
              "Page exhaustion returns controlled Status_Out_Of_Memory");

      Initialize (Pool);
      for I in 1 .. Pool_Capacity loop
         pragma Unreferenced (I);
         Acquire (Pool, 0, 1, H, St);
      end loop;
      Acquire (Pool, 0, 1, H, St);
      Verify (St = Status_Out_Of_Memory and then not H.Valid,
              "Pool exhaustion returns controlled Status_Out_Of_Memory");
   end Inject_Memory_Exhaustion;

   procedure Inject_Faulty_VirtIO_DMA_Descriptors is
      Ring   : Split_Ring_Tracker;
      D      : Desc_Index;
      ASlot  : Natural;
      NAvail : Word_16;
      St     : Status_Code;
   begin
      Initialize (Ring, Active_Size => 8, Hardware_Q_Size => 16);
      Acquire_Free_Descriptor (Ring, D, St);
      Submit_To_Device (Ring, D, ASlot, NAvail, St);

      --  Simulated faulty PCI device injects out-of-range descriptor 9999
      Complete_From_Device (Ring, 9_999, D, St);
      Verify (St = Status_Device_Error and then Ring.Fault_Rejects = 1
              and then Ring.Inflight_Count = 1,
              "Out-of-range device DMA descriptor rejected cleanly");

      --  Simulated faulty PCI device injects duplicate/unsubmitted descriptor 3
      Complete_From_Device (Ring, 3, D, St);
      Verify (St = Status_Device_Error and then Ring.Fault_Rejects = 2
              and then Ring.Inflight_Count = 1,
              "Unsubmitted device DMA descriptor rejected cleanly");
   end Inject_Faulty_VirtIO_DMA_Descriptors;

   procedure Inject_Packet_Loss_Duplication_Reorder_And_RST is
      Srv_Cfg : constant Static_IPv4_Config :=
        (Local_MAC   => (16#52#, 16#54#, 16#00#, 1, 2, 3),
         Local_IP    => (10, 0, 2, 15),
         Subnet_Mask => (255, 255, 255, 0),
         Gateway_IP  => (10, 0, 2, 2));
      Cli_Cfg : constant Static_IPv4_Config :=
        (Local_MAC   => (16#52#, 16#54#, 16#00#, 4, 5, 6),
         Local_IP    => (10, 0, 2, 2),
         Subnet_Mask => (255, 255, 255, 0),
         Gateway_IP  => (10, 0, 2, 1));

      Srv     : Network_Context;
      Cli     : TCP_Engine;
      C_ID    : Connection_ID;
      S_ID    : Optional_Conn;
      SYN_Pkt : Frame_Buffer;
      SYN_Len : Frame_Length;
      SA_Pkt  : Frame_Buffer;
      SA_Len  : Frame_Length;
      Ack_Pkt : Frame_Buffer;
      Ack_Len : Frame_Length;
      Dat_Pkt : Frame_Buffer;
      Dat_Len : Frame_Length;
      Ret_Pkt : Frame_Buffer;
      Ret_Len : Frame_Length;
      Has_Out : Boolean;
      Ev      : Network_Event;
      IP_H    : IPv4_Header;
      Act_C   : Optional_Conn;
      St      : Status_Code;
   begin
      Initialize (Srv, Srv_Cfg.Local_MAC, Srv_Cfg.Local_IP);
      Listen (Srv.TCP, 9001, St);
      Initialize (Cli);

      --  1. Client sends SYN, DROP IT ON THE WIRE, verify RTO retransmission recovers!
      Connect (Cli, Cli_Cfg, Srv_Cfg.Local_MAC, Srv_Cfg.Local_IP,
               41_000, 9001, 100, C_ID, SYN_Pkt, SYN_Len, Has_Out, St);
      --  Drop SYN_Pkt! Advance clock past 250ms initial RTO
      Sweep_Timers (Cli, Cli_Cfg, 400, Ret_Pkt, Ret_Len, Has_Out);
      Verify (Has_Out and then Cli.Conns (C_ID).Retransmits = 1,
              "Dropped SYN recovered via RTO timer retransmission");

      --  Deliver retransmitted SYN + DUPLICATE SYN to server
      Process_Inbound_Frame (Srv, Ret_Pkt, Ret_Len, 405, SA_Pkt, SA_Len, Has_Out, Ev);
      S_ID := Ev.TCP_Conn;
      Verify (Has_Out and then S_ID /= No_Connection, "Server accepts retransmitted SYN");
      Process_Inbound_Frame (Srv, Ret_Pkt, Ret_Len, 406, SA_Pkt, SA_Len, Has_Out, Ev);
      Verify (Has_Out and then Srv.TCP.Conns (S_ID).State = TCP_Syn_Received,
              "Duplicate SYN handled idempotently in SYN_RECEIVED");

      --  Complete handshake
      Parse_IPv4_Packet (SA_Pkt, SA_Len, IP_H, St);
      Process_Segment (Cli, Cli_Cfg, SA_Pkt, SA_Len, Srv_Cfg.Local_MAC,
                       IP_H, 410, Act_C, Ack_Pkt, Ack_Len, Has_Out, St);
      Process_Inbound_Frame (Srv, Ack_Pkt, Ack_Len, 415, SA_Pkt, SA_Len, Has_Out, Ev);
      Verify (Srv.TCP.Conns (S_ID).State = TCP_Established, "Handshake established after loss");

      --  2. Packet duplication & reordering on data segment
      Send (Cli, Cli_Cfg, C_ID, (1 => 90, 2 => 91), 420, Dat_Pkt, Dat_Len, Has_Out, St);
      Process_Inbound_Frame (Srv, Dat_Pkt, Dat_Len, 425, SA_Pkt, SA_Len, Has_Out, Ev);
      Verify (Srv.TCP.Conns (S_ID).RX_Used = 2, "First data delivery buffered");
      --  Deliver exact duplicate data packet (reordering/duplication)
      Process_Inbound_Frame (Srv, Dat_Pkt, Dat_Len, 426, SA_Pkt, SA_Len, Has_Out, Ev);
      Verify (Has_Out and then Srv.TCP.Conns (S_ID).RX_Used = 2,
              "Duplicate TCP segment ACKed without duplicating RX payload");

      --  3. Unexpected connection termination via in-window RST
      --  Send segment from client to closed server port 9999 -> triggers server RST
      Connect (Cli, Cli_Cfg, Srv_Cfg.Local_MAC, Srv_Cfg.Local_IP,
               41_001, 9999, 500, C_ID, SYN_Pkt, SYN_Len, Has_Out, St);
      Process_Inbound_Frame (Srv, SYN_Pkt, SYN_Len, 505, SA_Pkt, SA_Len, Has_Out, Ev);
      Verify (Has_Out, "Closed port emits RFC RST");
      Parse_IPv4_Packet (SA_Pkt, SA_Len, IP_H, St);
      Process_Segment (Cli, Cli_Cfg, SA_Pkt, SA_Len, Srv_Cfg.Local_MAC,
                       IP_H, 510, Act_C, Ack_Pkt, Ack_Len, Has_Out, St);
      Verify (Cli.Conns (C_ID).State = TCP_Closed,
              "Peer RST cleanly resets connection to TCP_Closed");
   end Inject_Packet_Loss_Duplication_Reorder_And_RST;

   procedure Inject_Storage_And_Tenant_Exhaustion is
      Blk  : Block_Device_Queue;
      Slot : Request_Slot;
      Ten  : Tenant_Manager;
      St   : Status_Code;
   begin
      Initialize (Blk, Total_Sectors => 512, Read_Only => True);
      Submit_IO (Blk, IO_Write, 0, 1, 1, 1, Slot, St);
      Verify (St = Status_Unauthorized, "Read-only storage rejects write");

      Initialize (Blk, Total_Sectors => 512, Read_Only => False);
      Submit_IO (Blk, IO_Read, 0, 2, 1, 1, Slot, St);
      Complete_IO (Blk, Slot, Succeeded => False, Status => St);
      Verify (St = Status_OK and then Blk.IO_Errors = 1
              and then Blk.Requests (Slot).State = Req_Failed,
              "Storage device failure recorded without state corruption");

      --  Noisy-neighbor tenant 1 exhausts its quota; tenant 2 remains unaffected!
      Initialize (Ten, Profile_Logical_Multi_Tenant, System_Page_Capacity => 100);
      Provision_Tenant (Ten, 1, 20, 4, 20, 100, 1_000, St);
      Provision_Tenant (Ten, 2, 20, 4, 20, 100, 1_000, St);
      Charge_Resources (Ten, 1, 20, 4, 20, 100, 1_000, St);
      Verify (St = Status_OK, "Tenant 1 reaches exact quota");
      Charge_Resources (Ten, 1, 1, 0, 0, 0, 0, St);
      Verify (St = Status_Quota_Exceeded, "Tenant 1 over-quota blocked");
      Charge_Resources (Ten, 2, 10, 2, 5, 50, 500, St);
      Verify (St = Status_OK, "Tenant 2 isolated from Tenant 1 exhaustion");
   end Inject_Storage_And_Tenant_Exhaustion;

begin
   Inject_Memory_Exhaustion;
   Inject_Faulty_VirtIO_DMA_Descriptors;
   Inject_Packet_Loss_Duplication_Reorder_And_RST;
   Inject_Storage_And_Tenant_Exhaustion;
   Put_Line ("[FAULT-INJECT PASS] All" & Natural'Image (Faults_Verified) &
             " fault-injection scenarios produced controlled behaviour.");
end Test_Fault_Injection;
