---------------------- MODULE ConcurrentRingAndOwnership ----------------------
EXTENDS Naturals, FiniteSets

CONSTANTS NumBuffers, RingCap, MaxEpoch

ASSUME NumBuffers \in 1..4 /\ RingCap \in 1..4 /\ MaxEpoch \in 1..3

Buffers   == 1..NumBuffers
RingSlots == 0..(RingCap - 1)
NullBuf   == 0

VARIABLES
    bufState,   \* [Buffers -> {"Free", "OwnedCore0", "InRing", "OwnedCore1"}]
    bufEpoch,   \* [Buffers -> 0..MaxEpoch]
    ringHead,   \* 0..(RingCap - 1)
    ringTail,   \* 0..(RingCap - 1)
    ringCount,  \* 0..RingCap
    ringSlots   \* [RingSlots -> Buffers \cup {NullBuf}]

vars == <<bufState, bufEpoch, ringHead, ringTail, ringCount, ringSlots>>

InWindow(head, cnt, idx) ==
    cnt > 0 /\ ((idx + RingCap - head) % RingCap) < cnt

TypeOK ==
    /\ bufState \in [Buffers -> {"Free", "OwnedCore0", "InRing", "OwnedCore1"}]
    /\ bufEpoch \in [Buffers -> 0..MaxEpoch]
    /\ ringHead \in RingSlots
    /\ ringTail \in RingSlots
    /\ ringCount \in 0..RingCap
    /\ ringSlots \in [RingSlots -> Buffers \cup {NullBuf}]

Init ==
    /\ bufState = [b \in Buffers |-> "Free"]
    /\ bufEpoch = [b \in Buffers |-> 0]
    /\ ringHead = 0
    /\ ringTail = 0
    /\ ringCount = 0
    /\ ringSlots = [s \in RingSlots |-> NullBuf]

Core0_Acquire(b) ==
    /\ bufState[b] = "Free"
    /\ bufState' = [bufState EXCEPT ![b] = "OwnedCore0"]
    /\ UNCHANGED <<bufEpoch, ringHead, ringTail, ringCount, ringSlots>>

Core0_EnqueueTransfer(b) ==
    /\ bufState[b] = "OwnedCore0"
    /\ ringCount < RingCap
    /\ bufState' = [bufState EXCEPT ![b] = "InRing"]
    /\ ringSlots' = [ringSlots EXCEPT ![ringTail] = b]
    /\ ringCount' = ringCount + 1
    /\ ringTail' = (ringTail + 1) % RingCap
    /\ UNCHANGED <<bufEpoch, ringHead>>

Core1_DequeueAcquire ==
    /\ ringCount > 0
    /\ LET b == ringSlots[ringHead] IN
        /\ b \in Buffers
        /\ bufState[b] = "InRing"
        /\ bufState' = [bufState EXCEPT ![b] = "OwnedCore1"]
        /\ ringSlots' = [ringSlots EXCEPT ![ringHead] = NullBuf]
        /\ ringHead' = (ringHead + 1) % RingCap
        /\ ringCount' = ringCount - 1
        /\ UNCHANGED <<bufEpoch, ringTail>>

Core1_ReleaseBuffer(b) ==
    /\ bufState[b] = "OwnedCore1"
    /\ bufState' = [bufState EXCEPT ![b] = "Free"]
    /\ bufEpoch' = [bufEpoch EXCEPT ![b] = (bufEpoch[b] + 1) % (MaxEpoch + 1)]
    /\ UNCHANGED <<ringHead, ringTail, ringCount, ringSlots>>

Core0_DirectRelease(b) ==
    /\ bufState[b] = "OwnedCore0"
    /\ bufState' = [bufState EXCEPT ![b] = "Free"]
    /\ bufEpoch' = [bufEpoch EXCEPT ![b] = (bufEpoch[b] + 1) % (MaxEpoch + 1)]
    /\ UNCHANGED <<ringHead, ringTail, ringCount, ringSlots>>

Next ==
    \/ \E b \in Buffers :
        \/ Core0_Acquire(b)
        \/ Core0_EnqueueTransfer(b)
        \/ Core1_ReleaseBuffer(b)
        \/ Core0_DirectRelease(b)
    \/ Core1_DequeueAcquire

Spec == Init /\ [][Next]_vars

\* Safety Invariants
RingPointersConsistent ==
    /\ ringTail = (ringHead + ringCount) % RingCap
    /\ \A s \in RingSlots :
        (ringSlots[s] /= NullBuf) <=> InWindow(ringHead, ringCount, s)

NoDuplicateBufferInRing ==
    \A s1, s2 \in RingSlots :
        (s1 /= s2 /\ ringSlots[s1] /= NullBuf) => (ringSlots[s1] /= ringSlots[s2])

UniqueOwnership ==
    \A b \in Buffers :
        (bufState[b] = "InRing") <=> (\E s \in RingSlots : ringSlots[s] = b)

BufferConservation ==
    Cardinality({b \in Buffers : bufState[b] = "Free"})
    + Cardinality({b \in Buffers : bufState[b] = "OwnedCore0"})
    + ringCount
    + Cardinality({b \in Buffers : bufState[b] = "OwnedCore1"})
    = NumBuffers

Safety ==
    /\ TypeOK
    /\ RingPointersConsistent
    /\ NoDuplicateBufferInRing
    /\ UniqueOwnership
    /\ BufferConservation

=============================================================================
