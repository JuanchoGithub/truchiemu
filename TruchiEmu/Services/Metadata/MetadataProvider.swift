import Foundation

/// One source of game metadata.
///
/// A provider sends requests to at most one service. The provider must use
/// `MetadataRateLimiter.shared` before every request. The provider must not
/// write into the library. It returns a patch, and the merge service writes
/// the patch into the game record.
@MainActor
protocol MetadataProvider: AnyObject {
    /// The name of the source. The value is stored beside each written value.
    var id: MetadataSourceID { get }

    /// True when the provider has everything it needs to work. A provider
    /// without a key must return false.
    var isConfigured: Bool { get }

    /// Reads the metadata of one game.
    ///
    /// The method returns nil when the source has no data for the game. The
    /// method must not change the library.
    func fetch(for rom: ROM) async -> MetadataPatch?
}
