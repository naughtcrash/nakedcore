------------------------ MODULE SchedulerAndTenancy ------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS NumCores, NumTasks, SystemCap

ASSUME NumCores \in 1..3 /\ NumTasks \in 1..3 /\ SystemCap \in 2..6

Cores   == 0..(NumCores - 1)
Tasks   == 1..NumTasks
Tenants == 1..2
NoTask  == 0

Quota(t) == SystemCap \div 2

VARIABLES
    taskState,   \* [Tasks -> {"Unused", "Ready", "Running", "Blocked", "Completed"}]
    taskCore,    \* [Tasks -> Cores]
    taskTenant,  \* [Tasks -> Tenants]
    runningOn,   \* [Cores -> Tasks \cup {NoTask}]
    tenantState, \* [Tenants -> {"Active", "Suspended"}]
    tenantAlloc, \* [Tenants -> 0..SystemCap]
    lockHeldBy   \* 0 (unlocked) or c + 1 for core c holding shared resource lock

vars == <<taskState, taskCore, taskTenant, runningOn, tenantState, tenantAlloc, lockHeldBy>>

SumTenantAlloc ==
    tenantAlloc[1] + tenantAlloc[2]

TypeOK ==
    /\ taskState \in [Tasks -> {"Unused", "Ready", "Running", "Blocked", "Completed"}]
    /\ taskCore \in [Tasks -> Cores]
    /\ taskTenant \in [Tasks -> Tenants]
    /\ runningOn \in [Cores -> Tasks \cup {NoTask}]
    /\ tenantState \in [Tenants -> {"Active", "Suspended"}]
    /\ tenantAlloc \in [Tenants -> 0..SystemCap]
    /\ lockHeldBy \in 0..NumCores

Init ==
    /\ taskState = [k \in Tasks |-> "Unused"]
    /\ taskCore = [k \in Tasks |-> 0]
    /\ taskTenant = [k \in Tasks |-> 1]
    /\ runningOn = [c \in Cores |-> NoTask]
    /\ tenantState = [t \in Tenants |-> "Active"]
    /\ tenantAlloc = [t \in Tenants |-> 0]
    /\ lockHeldBy = 0

SpawnTask(k, c, t) ==
    /\ taskState[k] = "Unused"
    /\ tenantState[t] = "Active"
    /\ tenantAlloc[t] < Quota(t)
    /\ SumTenantAlloc < SystemCap
    /\ taskState' = [taskState EXCEPT ![k] = "Ready"]
    /\ taskCore' = [taskCore EXCEPT ![k] = c]
    /\ taskTenant' = [taskTenant EXCEPT ![k] = t]
    /\ tenantAlloc' = [tenantAlloc EXCEPT ![t] = tenantAlloc[t] + 1]
    /\ UNCHANGED <<runningOn, tenantState, lockHeldBy>>

ScheduleTask(k, c) ==
    /\ runningOn[c] = NoTask
    /\ taskState[k] = "Ready"
    /\ taskCore[k] = c
    /\ taskState' = [taskState EXCEPT ![k] = "Running"]
    /\ runningOn' = [runningOn EXCEPT ![c] = k]
    /\ UNCHANGED <<taskCore, taskTenant, tenantState, tenantAlloc, lockHeldBy>>

YieldTask(c) ==
    /\ runningOn[c] /= NoTask
    /\ lockHeldBy /= c + 1
    /\ LET k == runningOn[c] IN
        /\ taskState' = [taskState EXCEPT ![k] = "Ready"]
        /\ runningOn' = [runningOn EXCEPT ![c] = NoTask]
        /\ UNCHANGED <<taskCore, taskTenant, tenantState, tenantAlloc, lockHeldBy>>

BlockTask(c) ==
    /\ runningOn[c] /= NoTask
    /\ lockHeldBy /= c + 1
    /\ LET k == runningOn[c] IN
        /\ taskState' = [taskState EXCEPT ![k] = "Blocked"]
        /\ runningOn' = [runningOn EXCEPT ![c] = NoTask]
        /\ UNCHANGED <<taskCore, taskTenant, tenantState, tenantAlloc, lockHeldBy>>

InterruptWakeTask(k) ==
    /\ taskState[k] = "Blocked"
    /\ taskState' = [taskState EXCEPT ![k] = "Ready"]
    /\ UNCHANGED <<taskCore, taskTenant, runningOn, tenantState, tenantAlloc, lockHeldBy>>

MigrateReadyTask(k, dstCore) ==
    /\ taskState[k] = "Ready"
    /\ taskCore[k] /= dstCore
    /\ taskCore' = [taskCore EXCEPT ![k] = dstCore]
    /\ UNCHANGED <<taskState, taskTenant, runningOn, tenantState, tenantAlloc, lockHeldBy>>

AcquireSharedLock(c) ==
    /\ runningOn[c] /= NoTask
    /\ lockHeldBy = 0
    /\ lockHeldBy' = c + 1
    /\ UNCHANGED <<taskState, taskCore, taskTenant, runningOn, tenantState, tenantAlloc>>

ReleaseSharedLock(c) ==
    /\ lockHeldBy = c + 1
    /\ lockHeldBy' = 0
    /\ UNCHANGED <<taskState, taskCore, taskTenant, runningOn, tenantState, tenantAlloc>>

CompleteAndReclaimTask(c) ==
    /\ runningOn[c] /= NoTask
    /\ lockHeldBy /= c + 1
    /\ LET k == runningOn[c]
           t == taskTenant[k] IN
        /\ taskState' = [taskState EXCEPT ![k] = "Completed"]
        /\ runningOn' = [runningOn EXCEPT ![c] = NoTask]
        /\ tenantAlloc' = [tenantAlloc EXCEPT ![t] = tenantAlloc[t] - 1]
        /\ UNCHANGED <<taskCore, taskTenant, tenantState, lockHeldBy>>

RecycleCompletedSlot(k) ==
    /\ taskState[k] = "Completed"
    /\ taskState' = [taskState EXCEPT ![k] = "Unused"]
    /\ UNCHANGED <<taskCore, taskTenant, runningOn, tenantState, tenantAlloc, lockHeldBy>>

SuspendIdleTenant(t) ==
    /\ tenantState[t] = "Active"
    /\ tenantAlloc[t] = 0
    /\ tenantState' = [tenantState EXCEPT ![t] = "Suspended"]
    /\ UNCHANGED <<taskState, taskCore, taskTenant, runningOn, tenantAlloc, lockHeldBy>>

ResumeTenant(t) ==
    /\ tenantState[t] = "Suspended"
    /\ tenantState' = [tenantState EXCEPT ![t] = "Active"]
    /\ UNCHANGED <<taskState, taskCore, taskTenant, runningOn, tenantAlloc, lockHeldBy>>

Next ==
    \/ \E k \in Tasks, c \in Cores, t \in Tenants : SpawnTask(k, c, t)
    \/ \E k \in Tasks, c \in Cores :
        \/ ScheduleTask(k, c)
        \/ MigrateReadyTask(k, c)
    \/ \E c \in Cores :
        \/ YieldTask(c)
        \/ BlockTask(c)
        \/ AcquireSharedLock(c)
        \/ ReleaseSharedLock(c)
        \/ CompleteAndReclaimTask(c)
    \/ \E k \in Tasks :
        \/ InterruptWakeTask(k)
        \/ RecycleCompletedSlot(k)
    \/ \E t \in Tenants :
        \/ SuspendIdleTenant(t)
        \/ ResumeTenant(t)

Spec == Init /\ [][Next]_vars

\* Safety Invariants
AtMostOneRunningPerCore ==
    /\ \A c \in Cores :
        runningOn[c] /= NoTask =>
            (taskState[runningOn[c]] = "Running" /\ taskCore[runningOn[c]] = c)
    /\ \A k \in Tasks :
        taskState[k] = "Running" => runningOn[taskCore[k]] = k

QuotaAndCapacityEnforced ==
    /\ \A t \in Tenants : tenantAlloc[t] <= Quota(t)
    /\ SumTenantAlloc <= SystemCap
    /\ \A t \in Tenants :
        tenantAlloc[t] = Cardinality({k \in Tasks :
            taskTenant[k] = t /\ taskState[k] \in {"Ready", "Running", "Blocked"}})

LockMutualExclusion ==
    lockHeldBy /= 0 => runningOn[lockHeldBy - 1] /= NoTask

Safety ==
    /\ TypeOK
    /\ AtMostOneRunningPerCore
    /\ QuotaAndCapacityEnforced
    /\ LockMutualExclusion

=============================================================================
