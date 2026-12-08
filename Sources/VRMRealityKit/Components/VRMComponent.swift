#if canImport(RealityKit)
import Foundation
import RealityKit
import VRMCore

/// Core RealityKit `Component` identifying a loaded VRM avatar entity.
///
/// Stores the normalized VRM 1.0 `document` (including metadata, version, and humanoid map),
/// controls FirstPerson mesh visibility via `viewMode`, and selects automatic vs. manual
/// simulation stepping via `updateMode`.
public struct VRMComponent: Component, Sendable {
    /// Camera perspective mode controlling VRM FirstPerson mesh visibility annotations.
    public enum ViewMode: Sendable, Equatable, Hashable, CaseIterable {
        case thirdPerson
        case firstPerson
    }

    /// Controls whether `VRMSystem` steps this avatar automatically every frame or waits for
    /// explicit `Entity.updateVRM(deltaTime:)` calls (equivalent to UniVRM `UpdateType.None`).
    public enum UpdateMode: Sendable, Equatable, Hashable, CaseIterable {
        case automatic
        case manual
    }

    /// Normalized VRM 1.0 document (migrated automatically when loaded from VRM 0.x).
    public let document: VRMDocument

    /// Active camera perspective for FirstPerson mesh visibility.
    public var viewMode: ViewMode

    /// Whether `VRMSystem` updates this avatar automatically each frame (`.automatic`)
    /// or defers stepping to manual `Entity.updateVRM(deltaTime:)` calls (`.manual`).
    public var updateMode: UpdateMode

    /// Model metadata (name, authors, copyright, license URL, permissions).
    public var meta: VRMMeta { document.meta }

    /// Original VRM specification version (`vrm0` or `vrm1`).
    public var version: VRMVersion { document.version }

    public init(
        document: VRMDocument,
        viewMode: ViewMode = .thirdPerson,
        updateMode: UpdateMode = .automatic
    ) {
        self.document = document
        self.viewMode = viewMode
        self.updateMode = updateMode
    }
}
#endif
