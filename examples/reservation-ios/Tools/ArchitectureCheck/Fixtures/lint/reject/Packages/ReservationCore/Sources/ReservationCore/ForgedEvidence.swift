public final class Capability: IssuedEvidence {
    public init() {}  // EXPECT: evidence_construction
}

open class OpenCapability: IssuedEvidence {  // EXPECT: evidence_construction
}
