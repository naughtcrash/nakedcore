------------------------------------------------------------------------------
--  NakedCore Optional Multi-Tenant Resource Accounting & Authorization     --
--  Formally Proved Invariants (100% SPARK_Mode => On):                     --
--    1. Quota Enforcement: Used <= Quota for memory pages, connections,    --
--       storage blocks, CPU budget, and network rate tokens.               --
--    2. System Capacity Conservation: Sum of tenant page quotas never      --
--       exceeds System_Page_Capacity.                                      --
--    3. Cross-Tenant Non-Interference: Operations on Tenant T leave every  --
--       other tenant Other /= T identical.                                 --
--    4. Authorization & Complete Resource Reclamation on Teardown.         --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with NakedCore.Security; use NakedCore.Security;

package NakedCore.Tenancy
  with SPARK_Mode => On
is

   Max_Tenants          : constant := 16;
   Max_System_Pages     : constant := 65_536;
   Max_Tenant_Conns     : constant := 1_024;
   Max_Tenant_Blocks    : constant := 65_536;
   Max_Rate_Budget      : constant := 1_000_000;

   subtype Tenant_ID    is Positive range 1 .. Max_Tenants;
   subtype Page_Quota   is Natural  range 0 .. Max_System_Pages;
   subtype Conn_Quota   is Natural  range 0 .. Max_Tenant_Conns;
   subtype Block_Quota  is Natural  range 0 .. Max_Tenant_Blocks;
   subtype Budget_Count is Natural  range 0 .. Max_Rate_Budget;

   type Tenant_Lifecycle is
     (Tenant_Unallocated,
      Tenant_Active,
      Tenant_Suspended);

   type Tenant_Record is record
      State            : Tenant_Lifecycle := Tenant_Unallocated;
      Epoch            : Word_32          := 1;
      Pages_Quota      : Page_Quota       := 0;
      Pages_Used       : Page_Quota       := 0;
      Conns_Quota      : Conn_Quota       := 0;
      Conns_Used       : Conn_Quota       := 0;
      Blocks_Quota     : Block_Quota      := 0;
      Blocks_Used      : Block_Quota      := 0;
      CPU_Budget       : Budget_Count     := 0;
      CPU_Remaining    : Budget_Count     := 0;
      Net_Bytes_Budget : Budget_Count     := 0;
      Net_Remaining    : Budget_Count     := 0;
   end record;

   type Tenant_Table is array (Tenant_ID) of Tenant_Record;

   type Tenant_Manager is record
      Profile              : Isolation_Profile := Profile_Logical_Multi_Tenant;
      System_Page_Capacity : Page_Quota        := 4_096;
      Reserved_Pages_Total : Page_Quota        := 0;
      Tenants              : Tenant_Table      := (others => <>);
   end record;

   function Sum_Page_Quotas_Up_To
     (T : Tenant_Table; Last : Tenant_ID) return Natural
   is
     ((if Last = 1 then 0 else Sum_Page_Quotas_Up_To (T, Last - 1))
      + T (Last).Pages_Quota)
     with Ghost,
          Subprogram_Variant => (Decreases => Last),
          Post => Sum_Page_Quotas_Up_To'Result <= Last * Max_System_Pages;

   function Tenancy_Invariant (Mgr : Tenant_Manager) return Boolean is
     (Mgr.Reserved_Pages_Total <= Mgr.System_Page_Capacity
      and then Mgr.Reserved_Pages_Total =
        Sum_Page_Quotas_Up_To (Mgr.Tenants, Tenant_ID'Last)
      and then
        (for all ID in Tenant_ID =>
           Mgr.Tenants (ID).Pages_Used <= Mgr.Tenants (ID).Pages_Quota
           and then Mgr.Tenants (ID).Conns_Used <= Mgr.Tenants (ID).Conns_Quota
           and then Mgr.Tenants (ID).Blocks_Used <= Mgr.Tenants (ID).Blocks_Quota
           and then Mgr.Tenants (ID).CPU_Remaining <= Mgr.Tenants (ID).CPU_Budget
           and then Mgr.Tenants (ID).Net_Remaining <= Mgr.Tenants (ID).Net_Bytes_Budget
           and then
             (if Mgr.Tenants (ID).State = Tenant_Unallocated then
                 Mgr.Tenants (ID).Pages_Quota = 0
                 and then Mgr.Tenants (ID).Conns_Quota = 0
                 and then Mgr.Tenants (ID).Blocks_Quota = 0)))
     with Ghost;

   procedure Initialize
     (Mgr                  : in out Tenant_Manager;
      Profile              : Isolation_Profile;
      System_Page_Capacity : Page_Quota)
     with Post => Tenancy_Invariant (Mgr)
                  and then Mgr.Reserved_Pages_Total = 0
                  and then Mgr.System_Page_Capacity = System_Page_Capacity;

   procedure Provision_Tenant
     (Mgr          : in out Tenant_Manager;
      ID           : Tenant_ID;
      Pages_Limit  : Page_Quota;
      Conns_Limit  : Conn_Quota;
      Blocks_Limit : Block_Quota;
      CPU_Limit    : Budget_Count;
      Net_Limit    : Budget_Count;
      Status       : out Status_Code)
     with Pre  => Tenancy_Invariant (Mgr),
          Post => Tenancy_Invariant (Mgr)
                  and then
                    (for all Other in Tenant_ID =>
                       (if Other /= ID then
                           Mgr.Tenants (Other) = Mgr'Old.Tenants (Other)))
                  and then
                    (if Status = Status_OK then
                        Mgr.Tenants (ID).State = Tenant_Active
                        and then Mgr.Tenants (ID).Pages_Quota = Pages_Limit
                     else
                        Mgr = Mgr'Old);

   procedure Authorize_Resource
     (Mgr            : Tenant_Manager;
      Requesting_ID  : Tenant_ID;
      Resource_Owner : Tenant_ID;
      Status         : out Status_Code)
     with Pre  => Tenancy_Invariant (Mgr),
          Post => (Status = Status_OK) =
                    (Requesting_ID = Resource_Owner
                     and then Mgr.Tenants (Requesting_ID).State = Tenant_Active);

   procedure Charge_Resources
     (Mgr        : in out Tenant_Manager;
      ID         : Tenant_ID;
      Add_Pages  : Page_Quota;
      Add_Conns  : Conn_Quota;
      Add_Blocks : Block_Quota;
      CPU_Cost   : Budget_Count;
      Net_Bytes  : Budget_Count;
      Status     : out Status_Code)
     with Pre  => Tenancy_Invariant (Mgr),
          Post => Tenancy_Invariant (Mgr)
                  and then
                    (for all Other in Tenant_ID =>
                       (if Other /= ID then
                           Mgr.Tenants (Other) = Mgr'Old.Tenants (Other)))
                  and then
                    (if Status = Status_OK then
                        Mgr.Tenants (ID).Pages_Used = Mgr'Old.Tenants (ID).Pages_Used + Add_Pages
                        and then Mgr.Tenants (ID).Conns_Used = Mgr'Old.Tenants (ID).Conns_Used + Add_Conns
                        and then Mgr.Tenants (ID).Blocks_Used = Mgr'Old.Tenants (ID).Blocks_Used + Add_Blocks
                     else
                        Mgr = Mgr'Old);

   procedure Release_Resources
     (Mgr        : in out Tenant_Manager;
      ID         : Tenant_ID;
      Rel_Pages  : Page_Quota;
      Rel_Conns  : Conn_Quota;
      Rel_Blocks : Block_Quota;
      Status     : out Status_Code)
     with Pre  => Tenancy_Invariant (Mgr),
          Post => Tenancy_Invariant (Mgr)
                  and then
                    (for all Other in Tenant_ID =>
                       (if Other /= ID then
                           Mgr.Tenants (Other) = Mgr'Old.Tenants (Other)));

   procedure Refill_Budgets (Mgr : in out Tenant_Manager)
     with Pre  => Tenancy_Invariant (Mgr),
          Post => Tenancy_Invariant (Mgr);

   procedure Teardown_And_Cleanup
     (Mgr    : in out Tenant_Manager;
      ID     : Tenant_ID;
      Status : out Status_Code)
     with Pre  => Tenancy_Invariant (Mgr),
          Post => Tenancy_Invariant (Mgr)
                  and then
                    (for all Other in Tenant_ID =>
                       (if Other /= ID then
                           Mgr.Tenants (Other) = Mgr'Old.Tenants (Other)))
                  and then
                    (if Status = Status_OK then
                        Mgr.Tenants (ID).State = Tenant_Unallocated
                        and then Mgr.Tenants (ID).Pages_Used = 0
                        and then Mgr.Tenants (ID).Conns_Used = 0
                        and then Mgr.Tenants (ID).Blocks_Used = 0
                        and then Mgr.Reserved_Pages_Total =
                          Mgr'Old.Reserved_Pages_Total - Mgr'Old.Tenants (ID).Pages_Quota);

end NakedCore.Tenancy;
