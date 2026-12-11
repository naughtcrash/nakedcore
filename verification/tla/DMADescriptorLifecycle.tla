----------------------- MODULE DMADescriptorLifecycle -----------------------
EXTENDS Naturals, FiniteSets, Sequences

CONSTANTS NumDescs

ASSUME NumDescs \in 1..4

Descs == 0..(NumDescs - 1)

VARIABLES
    descState,    \* [Descs -> {"DriverFree", "DriverPrepared", "DeviceOwned"}]
    availQueue,   \* Sequence of descriptor IDs submitted to device
    usedQueue,    \* Sequence of descriptor IDs completed by device
    inflightCount,\* 0..NumDescs
    irqPending,   \* BOOLEAN: device asserted completion interrupt
    rejectedFaults\* 0..2: bounded counter of rejected faulty device completions

vars == <<descState, availQueue, usedQueue, inflightCount, irqPending, rejectedFaults>>

SeqContains(seq, val) ==
    \E i \in 1..Len(seq) : seq[i] = val

TypeOK ==
    /\ descState \in [Descs -> {"DriverFree", "DriverPrepared", "DeviceOwned"}]
    /\ inflightCount \in 0..NumDescs
    /\ irqPending \in BOOLEAN
    /\ rejectedFaults \in 0..2

Init ==
    /\ descState = [d \in Descs |-> "DriverFree"]
    /\ availQueue = <<>>
    /\ usedQueue = <<>>
    /\ inflightCount = 0
    /\ irqPending = FALSE
    /\ rejectedFaults = 0

Driver_Prepare(d) ==
    /\ descState[d] = "DriverFree"
    /\ descState' = [descState EXCEPT ![d] = "DriverPrepared"]
    /\ UNCHANGED <<availQueue, usedQueue, inflightCount, irqPending, rejectedFaults>>

Driver_SubmitDMA(d) ==
    /\ descState[d] = "DriverPrepared"
    /\ inflightCount < NumDescs
    /\ descState' = [descState EXCEPT ![d] = "DeviceOwned"]
    /\ availQueue' = Append(availQueue, d)
    /\ inflightCount' = inflightCount + 1
    /\ UNCHANGED <<usedQueue, irqPending, rejectedFaults>>

Device_CompleteDMA ==
    /\ Len(availQueue) > 0
    /\ LET d == Head(availQueue) IN
        /\ availQueue' = Tail(availQueue)
        /\ usedQueue' = Append(usedQueue, d)
        /\ irqPending' = TRUE
        /\ UNCHANGED <<descState, inflightCount, rejectedFaults>>

\* Fault injection: faulty device writes an unsubmitted descriptor ID to Used ring
FaultyDevice_InjectSpuriousUsed(d) ==
    /\ rejectedFaults < 2
    /\ Len(usedQueue) < NumDescs + 2
    /\ descState[d] /= "DeviceOwned"
    /\ usedQueue' = Append(usedQueue, d)
    /\ irqPending' = TRUE
    /\ UNCHANGED <<descState, availQueue, inflightCount, rejectedFaults>>

Driver_PollOrHandleIRQ ==
    /\ Len(usedQueue) > 0
    /\ LET d == Head(usedQueue) IN
        /\ usedQueue' = Tail(usedQueue)
        /\ irqPending' = (Len(Tail(usedQueue)) > 0)
        /\ IF descState[d] = "DeviceOwned" /\ ~SeqContains(availQueue, d)
           THEN /\ descState' = [descState EXCEPT ![d] = "DriverFree"]
                /\ inflightCount' = inflightCount - 1
                /\ UNCHANGED rejectedFaults
           ELSE /\ rejectedFaults' = IF rejectedFaults < 2 THEN rejectedFaults + 1 ELSE 2
                /\ UNCHANGED <<descState, inflightCount>>
        /\ UNCHANGED availQueue

Next ==
    \/ \E d \in Descs :
        \/ Driver_Prepare(d)
        \/ Driver_SubmitDMA(d)
        \/ FaultyDevice_InjectSpuriousUsed(d)
    \/ Device_CompleteDMA
    \/ Driver_PollOrHandleIRQ

Spec == Init /\ [][Next]_vars

\* Safety Invariants
NoDuplicateAvail ==
    \A i, j \in 1..Len(availQueue) :
        i /= j => availQueue[i] /= availQueue[j]

AvailEntriesAreDeviceOwned ==
    \A i \in 1..Len(availQueue) :
        descState[availQueue[i]] = "DeviceOwned"

InflightMatchesDeviceOwned ==
    inflightCount = Cardinality({d \in Descs : descState[d] = "DeviceOwned"})

DescriptorConservation ==
    Cardinality({d \in Descs : descState[d] = "DriverFree"})
    + Cardinality({d \in Descs : descState[d] = "DriverPrepared"})
    + inflightCount
    = NumDescs

Safety ==
    /\ TypeOK
    /\ NoDuplicateAvail
    /\ AvailEntriesAreDeviceOwned
    /\ InflightMatchesDeviceOwned
    /\ DescriptorConservation

=============================================================================
