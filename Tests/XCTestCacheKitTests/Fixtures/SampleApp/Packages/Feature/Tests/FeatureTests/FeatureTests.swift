import Testing
import TestSupport
@testable import Feature
@Test func greeting() { #expect(!Feature.greeting.isEmpty && !fixture().isEmpty) }
