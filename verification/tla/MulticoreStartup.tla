--------------------------- MODULE MulticoreStartup ---------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS NumAPs

ASSUME NumAPs \in 1..4

Cores == 0..NumAPs
APs   == 1..NumAPs

VARIABLES
    coreState,       \* [Cores -> {"Halted", "Trampoline", "LongMode", "Online"}]
    trampolinePerm,  \* "RWX" or "RO_NX"
    activeTarget,    \* 0 (none) or c \in APs currently booting via mailbox
    mboxReady,       \* BOOLEAN: mailbox handshake flag at 0x7F18
    startupDone      \* BOOLEAN: BSP completed SMP bringup & W^X lockdown

vars == <<coreState, trampolinePerm, activeTarget, mboxReady, startupDone>>

TypeOK ==
    /\ coreState \in [Cores -> {"Halted", "Trampoline", "LongMode", "Online"}]
    /\ trampolinePerm \in {"RWX", "RO_NX"}
    /\ activeTarget \in 0..NumAPs
    /\ mboxReady \in BOOLEAN
    /\ startupDone \in BOOLEAN

Init ==
    /\ coreState = [c \in Cores |-> IF c = 0 THEN "Online" ELSE "Halted"]
    /\ trampolinePerm = "RWX"
    /\ activeTarget = 0
    /\ mboxReady = FALSE
    /\ startupDone = FALSE

BSP_SendInitSipi(c) ==
    /\ ~startupDone
    /\ trampolinePerm = "RWX"
    /\ activeTarget = 0
    /\ coreState[c] = "Halted"
    /\ activeTarget' = c
    /\ mboxReady' = FALSE
    /\ coreState' = [coreState EXCEPT ![c] = "Trampoline"]
    /\ UNCHANGED <<trampolinePerm, startupDone>>

AP_TransitionToLongMode(c) ==
    /\ activeTarget = c
    /\ trampolinePerm = "RWX"
    /\ coreState[c] = "Trampoline"
    /\ coreState' = [coreState EXCEPT ![c] = "LongMode"]
    /\ mboxReady' = TRUE
    /\ UNCHANGED <<trampolinePerm, activeTarget, startupDone>>

AP_CompleteInitOnline(c) ==
    /\ activeTarget = c
    /\ mboxReady = TRUE
    /\ coreState[c] = "LongMode"
    /\ coreState' = [coreState EXCEPT ![c] = "Online"]
    /\ activeTarget' = 0
    /\ mboxReady' = FALSE
    /\ UNCHANGED <<trampolinePerm, startupDone>>

BSP_LockTrampolineWX ==
    /\ ~startupDone
    /\ activeTarget = 0
    /\ \A c \in APs : coreState[c] = "Online"
    /\ trampolinePerm' = "RO_NX"
    /\ startupDone' = TRUE
    /\ UNCHANGED <<coreState, activeTarget, mboxReady>>

SteadyStateStep ==
    /\ startupDone
    /\ UNCHANGED vars

Next ==
    \/ \E c \in APs :
        \/ BSP_SendInitSipi(c)
        \/ AP_TransitionToLongMode(c)
        \/ AP_CompleteInitOnline(c)
    \/ BSP_LockTrampolineWX
    \/ SteadyStateStep

Spec == Init /\ [][Next]_vars /\ WF_vars(Next)

\* Safety Invariants
NoTrampolineExecAfterLockdown ==
    trampolinePerm = "RO_NX" => \A c \in Cores : coreState[c] /= "Trampoline"

AtMostOneAPInTrampoline ==
    Cardinality({c \in APs : coreState[c] \in {"Trampoline", "LongMode"}}) <= 1

WXEnforcedWhenDone ==
    startupDone => (trampolinePerm = "RO_NX" /\ \A c \in Cores : coreState[c] = "Online")

Safety ==
    /\ TypeOK
    /\ NoTrampolineExecAfterLockdown
    /\ AtMostOneAPInTrampoline
    /\ WXEnforcedWhenDone

\* Liveness: Every AP eventually comes online and trampoline is locked RO+NX
EventuallyAllOnlineAndLocked ==
    <>(startupDone /\ trampolinePerm = "RO_NX")

=============================================================================
