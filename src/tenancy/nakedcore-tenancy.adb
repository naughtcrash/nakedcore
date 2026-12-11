pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package body NakedCore.Tenancy
  with SPARK_Mode => On
is

   procedure Lemma_Zero_Quotas
     (T    : Tenant_Table;
      Upto : Tenant_ID)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all K in 1 .. Upto => T (K).Pages_Quota = 0),
          Post => Sum_Page_Quotas_Up_To (T, Upto) = 0
   is
   begin
      if Upto > 1 then
         Lemma_Zero_Quotas (T, Upto - 1);
      end if;
   end Lemma_Zero_Quotas;

   procedure Lemma_Quota_Update
     (T_Old : Tenant_Table;
      T_New : Tenant_Table;
      Idx   : Tenant_ID;
      Upto  : Tenant_ID)
     with Ghost,
          Subprogram_Variant => (Decreases => Upto),
          Pre  => (for all K in Tenant_ID =>
                     (if K /= Idx then T_New (K).Pages_Quota = T_Old (K).Pages_Quota)),
          Post =>
            (if Upto < Idx then
                Sum_Page_Quotas_Up_To (T_New, Upto) =
                Sum_Page_Quotas_Up_To (T_Old, Upto)
             else
                Sum_Page_Quotas_Up_To (T_New, Upto) + T_Old (Idx).Pages_Quota =
                Sum_Page_Quotas_Up_To (T_Old, Upto) + T_New (Idx).Pages_Quota)
   is
   begin
      if Upto > 1 then
         Lemma_Quota_Update (T_Old, T_New, Idx, Upto - 1);
      end if;
   end Lemma_Quota_Update;

   procedure Initialize
     (Mgr                  : in out Tenant_Manager;
      Profile              : Isolation_Profile;
      System_Page_Capacity : Page_Quota)
   is
   begin
      Mgr.Profile              := Profile;
      Mgr.System_Page_Capacity := System_Page_Capacity;
      Mgr.Reserved_Pages_Total := 0;
      for ID in Tenant_ID loop
         pragma Loop_Invariant
           (for all K in 1 .. ID - 1 =>
              Mgr.Tenants (K).State = Tenant_Unallocated
              and then Mgr.Tenants (K).Pages_Quota = 0
              and then Mgr.Tenants (K).Pages_Used = 0
              and then Mgr.Tenants (K).Conns_Quota = 0
              and then Mgr.Tenants (K).Conns_Used = 0
              and then Mgr.Tenants (K).Blocks_Quota = 0
              and then Mgr.Tenants (K).Blocks_Used = 0
              and then Mgr.Tenants (K).CPU_Remaining <= Mgr.Tenants (K).CPU_Budget
              and then Mgr.Tenants (K).Net_Remaining <= Mgr.Tenants (K).Net_Bytes_Budget);
         Mgr.Tenants (ID) := (others => <>);
      end loop;
      Lemma_Zero_Quotas (Mgr.Tenants, Tenant_ID'Last);
   end Initialize;

   procedure Provision_Tenant
     (Mgr          : in out Tenant_Manager;
      ID           : Tenant_ID;
      Pages_Limit  : Page_Quota;
      Conns_Limit  : Conn_Quota;
      Blocks_Limit : Block_Quota;
      CPU_Limit    : Budget_Count;
      Net_Limit    : Budget_Count;
      Status       : out Status_Code)
   is
   begin
      if Mgr.Tenants (ID).State /= Tenant_Unallocated then
         Status := Status_Already_Exists;
         return;
      end if;

      if Pages_Limit > Mgr.System_Page_Capacity - Mgr.Reserved_Pages_Total then
         Status := Status_Quota_Exceeded;
         return;
      end if;

      declare
         Old_T   : constant Tenant_Table := Mgr.Tenants with Ghost;
         Next_Ep : constant Word_32      := Mgr.Tenants (ID).Epoch + 1;
      begin
         Mgr.Tenants (ID) :=
           (State            => Tenant_Active,
            Epoch            => Next_Ep,
            Pages_Quota      => Pages_Limit,
            Pages_Used       => 0,
            Conns_Quota      => Conns_Limit,
            Conns_Used       => 0,
            Blocks_Quota     => Blocks_Limit,
            Blocks_Used      => 0,
            CPU_Budget       => CPU_Limit,
            CPU_Remaining    => CPU_Limit,
            Net_Bytes_Budget => Net_Limit,
            Net_Remaining    => Net_Limit);
         Lemma_Quota_Update (Old_T, Mgr.Tenants, ID, Tenant_ID'Last);
         Mgr.Reserved_Pages_Total := Mgr.Reserved_Pages_Total + Pages_Limit;
         Status := Status_OK;
      end;
   end Provision_Tenant;

   procedure Authorize_Resource
     (Mgr            : Tenant_Manager;
      Requesting_ID  : Tenant_ID;
      Resource_Owner : Tenant_ID;
      Status         : out Status_Code)
   is
   begin
      if Requesting_ID = Resource_Owner
        and then Mgr.Tenants (Requesting_ID).State = Tenant_Active
      then
         Status := Status_OK;
      else
         Status := Status_Unauthorized;
      end if;
   end Authorize_Resource;

   procedure Charge_Resources
     (Mgr        : in out Tenant_Manager;
      ID         : Tenant_ID;
      Add_Pages  : Page_Quota;
      Add_Conns  : Conn_Quota;
      Add_Blocks : Block_Quota;
      CPU_Cost   : Budget_Count;
      Net_Bytes  : Budget_Count;
      Status     : out Status_Code)
   is
   begin
      if Mgr.Tenants (ID).State /= Tenant_Active then
         Status := Status_Unauthorized;
         return;
      end if;

      if Add_Pages > Mgr.Tenants (ID).Pages_Quota - Mgr.Tenants (ID).Pages_Used
        or else Add_Conns > Mgr.Tenants (ID).Conns_Quota - Mgr.Tenants (ID).Conns_Used
        or else Add_Blocks > Mgr.Tenants (ID).Blocks_Quota - Mgr.Tenants (ID).Blocks_Used
        or else CPU_Cost > Mgr.Tenants (ID).CPU_Remaining
        or else Net_Bytes > Mgr.Tenants (ID).Net_Remaining
      then
         Status := Status_Quota_Exceeded;
         return;
      end if;

      declare
         Old_T : constant Tenant_Table := Mgr.Tenants with Ghost;
      begin
         Mgr.Tenants (ID).Pages_Used    := Mgr.Tenants (ID).Pages_Used + Add_Pages;
         Mgr.Tenants (ID).Conns_Used    := Mgr.Tenants (ID).Conns_Used + Add_Conns;
         Mgr.Tenants (ID).Blocks_Used   := Mgr.Tenants (ID).Blocks_Used + Add_Blocks;
         Mgr.Tenants (ID).CPU_Remaining := Mgr.Tenants (ID).CPU_Remaining - CPU_Cost;
         Mgr.Tenants (ID).Net_Remaining := Mgr.Tenants (ID).Net_Remaining - Net_Bytes;
         Lemma_Quota_Update (Old_T, Mgr.Tenants, ID, Tenant_ID'Last);
         Status := Status_OK;
      end;
   end Charge_Resources;

   procedure Release_Resources
     (Mgr        : in out Tenant_Manager;
      ID         : Tenant_ID;
      Rel_Pages  : Page_Quota;
      Rel_Conns  : Conn_Quota;
      Rel_Blocks : Block_Quota;
      Status     : out Status_Code)
   is
   begin
      if Mgr.Tenants (ID).State = Tenant_Unallocated
        or else Rel_Pages > Mgr.Tenants (ID).Pages_Used
        or else Rel_Conns > Mgr.Tenants (ID).Conns_Used
        or else Rel_Blocks > Mgr.Tenants (ID).Blocks_Used
      then
         Status := Status_Invalid_Argument;
         return;
      end if;

      declare
         Old_T : constant Tenant_Table := Mgr.Tenants with Ghost;
      begin
         Mgr.Tenants (ID).Pages_Used  := Mgr.Tenants (ID).Pages_Used - Rel_Pages;
         Mgr.Tenants (ID).Conns_Used  := Mgr.Tenants (ID).Conns_Used - Rel_Conns;
         Mgr.Tenants (ID).Blocks_Used := Mgr.Tenants (ID).Blocks_Used - Rel_Blocks;
         Lemma_Quota_Update (Old_T, Mgr.Tenants, ID, Tenant_ID'Last);
         Status := Status_OK;
      end;
   end Release_Resources;

   procedure Refill_Budgets (Mgr : in out Tenant_Manager) is
      Orig_Reserved : constant Page_Quota := Mgr.Reserved_Pages_Total with Ghost;
   begin
      for ID in Tenant_ID loop
         pragma Loop_Invariant (Tenancy_Invariant (Mgr));
         pragma Loop_Invariant (Mgr.Reserved_Pages_Total = Orig_Reserved);
         if Mgr.Tenants (ID).State = Tenant_Active then
            declare
               Old_T : constant Tenant_Table := Mgr.Tenants with Ghost;
            begin
               Mgr.Tenants (ID).CPU_Remaining := Mgr.Tenants (ID).CPU_Budget;
               Mgr.Tenants (ID).Net_Remaining := Mgr.Tenants (ID).Net_Bytes_Budget;
               Lemma_Quota_Update (Old_T, Mgr.Tenants, ID, Tenant_ID'Last);
            end;
         end if;
      end loop;
   end Refill_Budgets;

   procedure Teardown_And_Cleanup
     (Mgr    : in out Tenant_Manager;
      ID     : Tenant_ID;
      Status : out Status_Code)
   is
   begin
      if Mgr.Tenants (ID).State = Tenant_Unallocated then
         Status := Status_Invalid_State;
         return;
      end if;

      declare
         Old_T      : constant Tenant_Table := Mgr.Tenants with Ghost;
         Reclaimed  : constant Page_Quota   := Mgr.Tenants (ID).Pages_Quota;
         Next_Epoch : constant Word_32      := Mgr.Tenants (ID).Epoch + 1;
      begin
         Mgr.Tenants (ID) :=
           (State            => Tenant_Unallocated,
            Epoch            => Next_Epoch,
            Pages_Quota      => 0,
            Pages_Used       => 0,
            Conns_Quota      => 0,
            Conns_Used       => 0,
            Blocks_Quota     => 0,
            Blocks_Used      => 0,
            CPU_Budget       => 0,
            CPU_Remaining    => 0,
            Net_Bytes_Budget => 0,
            Net_Remaining    => 0);
         Lemma_Quota_Update (Old_T, Mgr.Tenants, ID, Tenant_ID'Last);
         Mgr.Reserved_Pages_Total := Mgr.Reserved_Pages_Total - Reclaimed;
         Status := Status_OK;
      end;
   end Teardown_And_Cleanup;

end NakedCore.Tenancy;
