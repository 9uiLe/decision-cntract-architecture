package example.reservation.conformance.violations

import example.kernel.BoundAction

@BoundAction
data class BoundOnlyByConstructor(val endpoint: Any, val capability: Any)

@BoundAction
class NotComparedByComponents(val endpoint: Any, val capability: Any) // EXPECT: BoundActionEquality

@BoundAction
data class ReassignableCapability(val endpoint: Any, var capability: Any) // EXPECT: BoundActionEquality

@BoundAction
data class IgnoresCapabilityInEquals(val endpoint: Any, val capability: Any) {
    override fun equals(other: Any?): Boolean = other is IgnoresCapabilityInEquals && other.endpoint === endpoint // EXPECT: BoundActionEquality

    override fun hashCode(): Int = endpoint.hashCode() // EXPECT: BoundActionEquality
}

@BoundAction
data class KeepsStateOutside(val endpoint: Any, val capability: Any) {
    var held: Any? = null // EXPECT: BoundActionEquality
}
