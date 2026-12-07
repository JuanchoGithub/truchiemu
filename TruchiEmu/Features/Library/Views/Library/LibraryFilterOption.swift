import SwiftUI

// MARK: - Game Filter Options

// Filter chips for refining the game library view
enum GameFilterOption: String, CaseIterable, Identifiable {
    case noBoxArt = "noBoxArt"
    case neverPlayed = "neverPlayed"
    case unscanned = "unscanned"
    case multiplayer = "multiplayer"
    case hasMoveList = "hasMoveList"
    case hasMoveListFacing = "hasMoveListFacing"
    case adventureGuide = "adventureGuide"
    case retroAchievementsMatched = "retroAchievementsMatched"
    case retroAchievementsMismatch = "retroAchievementsMismatch"
    case playedThisMonth = "playedThisMonth"
    case missingMetadata = "missingMetadata"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .noBoxArt: return "photo"
        case .neverPlayed: return "play.slash"
        case .unscanned: return "qrcode.viewfinder"
        case .multiplayer: return "person.2.fill"
        case .hasMoveList: return "figure.martial.arts"
        case .hasMoveListFacing: return "arrow.left.arrow.right"
        case .adventureGuide: return "book"
        case .retroAchievementsMatched: return "trophy.fill"
        case .retroAchievementsMismatch: return "exclamationmark.triangle"
        case .playedThisMonth: return "calendar.badge.clock"
        case .missingMetadata: return "questionmark.circle"
        }
    }

    var label: String {
        switch self {
        case .noBoxArt: return LocalizationManager.shared.localized("filter.noBoxArt")
        case .neverPlayed: return LocalizationManager.shared.localized("filter.neverPlayed")
        case .unscanned: return LocalizationManager.shared.localized("filter.unidentified")
        case .multiplayer: return LocalizationManager.shared.localized("filter.multiplayer")
        case .hasMoveList: return LocalizationManager.shared.localized("filter.moveList")
        case .hasMoveListFacing: return LocalizationManager.shared.localized("filter.moveListFacing")
        case .adventureGuide: return LocalizationManager.shared.localized("filter.adventureGuide")
        case .retroAchievementsMatched: return LocalizationManager.shared.localized("filter.raMatched")
        case .retroAchievementsMismatch: return LocalizationManager.shared.localized("filter.raMismatch")
        case .playedThisMonth: return LocalizationManager.shared.localized("filter.playedThisMonth")
        case .missingMetadata: return LocalizationManager.shared.localized("filter.missingMetadata")
        }
    }

    var tooltip: String {
        switch self {
        case .noBoxArt: return LocalizationManager.shared.localized("filter.noBoxArtTooltip")
        case .neverPlayed: return LocalizationManager.shared.localized("filter.neverPlayedTooltip")
        case .unscanned: return LocalizationManager.shared.localized("filter.unidentifiedTooltip")
        case .multiplayer: return LocalizationManager.shared.localized("filter.multiplayerTooltip")
        case .hasMoveList: return LocalizationManager.shared.localized("filter.moveListTooltip")
        case .hasMoveListFacing: return LocalizationManager.shared.localized("filter.moveListFacingTooltip")
        case .adventureGuide: return LocalizationManager.shared.localized("filter.adventureGuideTooltip")
        case .retroAchievementsMatched: return LocalizationManager.shared.localized("filter.raMatchedTooltip")
        case .retroAchievementsMismatch: return LocalizationManager.shared.localized("filter.raMismatchTooltip")
        case .playedThisMonth: return LocalizationManager.shared.localized("filter.playedThisMonthTooltip")
        case .missingMetadata: return LocalizationManager.shared.localized("filter.missingMetadataTooltip")
        }
    }

    func matches(_ rom: ROM) -> Bool {
        switch self {
        case .noBoxArt:
            return !rom.hasBoxArt
        case .neverPlayed:
            return rom.lastPlayed == nil
        case .unscanned:
            return rom.crc32 == nil && rom.thumbnailLookupSystemID == nil
        case .multiplayer:
            return (rom.metadata?.players ?? 0) >= 2
        case .hasMoveList:
            return LibraryAvailabilityIndex.shared.hasMoveList(rom)
        case .hasMoveListFacing:
            return LibraryAvailabilityIndex.shared.hasMoveList(rom)
                && LibraryAvailabilityIndex.shared.hasFacingRule(rom)
        case .adventureGuide:
            return LibraryAvailabilityIndex.shared.hasAdventureGuide(rom)
        case .retroAchievementsMatched:
            return rom.raMatchStatus == "matched"
        case .retroAchievementsMismatch:
            return rom.raMatchStatus == "mismatch"
        case .playedThisMonth:
            guard let lastPlayed = rom.lastPlayed else { return false }
            return Calendar.current.isDate(lastPlayed, equalTo: Date(), toGranularity: .month)
        case .missingMetadata:
            guard let metadata = rom.metadata else { return true }
            return isEmpty(metadata.year) && isEmpty(metadata.genre)
                && isEmpty(metadata.developer) && isEmpty(metadata.publisher)
        }
    }

    private func isEmpty(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }

    var activeColor: Color {
        return AppColors.brandAccent
    }

}