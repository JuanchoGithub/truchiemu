import Foundation

/// The keys of the metadata sources and the on/off state of each source.
///
/// The keys are stored with `AppSettings`. A key is never written into a log
/// file.
enum MetadataCredentials {

    // MARK: - Keys

    private enum Key {
        static let igdbClientID = "metadata_igdb_client_id"
        static let igdbClientSecret = "metadata_igdb_client_secret"
        static let theGamesDBKey = "metadata_thegamesdb_api_key"
        static let mobyGamesKey = "metadata_mobygames_api_key"
        static let screenScraperAccount = "metadata_screenscraper_account"
        static let screenScraperPassword = "metadata_screenscraper_password"
    }

    // MARK: - IGDB

    /// The Twitch client ID of the IGDB account.
    static var igdbClientID: String {
        get { AppSettings.getString(Key.igdbClientID, defaultValue: "") ?? "" }
        set { AppSettings.setString(Key.igdbClientID, value: newValue) }
    }

    /// The Twitch client secret of the IGDB account.
    static var igdbClientSecret: String {
        get { AppSettings.getString(Key.igdbClientSecret, defaultValue: "") ?? "" }
        set { AppSettings.setString(Key.igdbClientSecret, value: newValue) }
    }

    static var hasIGDBCredentials: Bool {
        !igdbClientID.trimmingCharacters(in: .whitespaces).isEmpty &&
        !igdbClientSecret.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - TheGamesDB

    /// The API key of TheGamesDB.
    static var theGamesDBKey: String {
        get { AppSettings.getString(Key.theGamesDBKey, defaultValue: "") ?? "" }
        set { AppSettings.setString(Key.theGamesDBKey, value: newValue) }
    }

    static var hasTheGamesDBCredentials: Bool {
        !theGamesDBKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - MobyGames

    /// The API key of MobyGames.
    static var mobyGamesKey: String {
        get { AppSettings.getString(Key.mobyGamesKey, defaultValue: "") ?? "" }
        set { AppSettings.setString(Key.mobyGamesKey, value: newValue) }
    }

    static var hasMobyGamesCredentials: Bool {
        !mobyGamesKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - ScreenScraper

    /// The name of the ScreenScraper account.
    ///
    /// The service has no key for a user. The user gives the name of the
    /// account and the password.
    static var screenScraperAccountName: String {
        get { AppSettings.getString(Key.screenScraperAccount, defaultValue: "") ?? "" }
        set { AppSettings.setString(Key.screenScraperAccount, value: newValue) }
    }

    /// The password of the ScreenScraper account.
    static var screenScraperAccountPassword: String {
        get { AppSettings.getString(Key.screenScraperPassword, defaultValue: "") ?? "" }
        set { AppSettings.setString(Key.screenScraperPassword, value: newValue) }
    }

    /// True when the user gave the app a ScreenScraper account.
    @MainActor
    static var hasScreenScraperCredentials: Bool {
        screenScraperAccount != nil
    }

    /// The account of ScreenScraper.
    ///
    /// The method uses the account of the metadata page. The method falls back
    /// to the account of the Box Art service.
    @MainActor
    static var screenScraperAccount: (username: String, password: String)? {
        let name = screenScraperAccountName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            guard !screenScraperAccountPassword.isEmpty else { return nil }
            return (name, screenScraperAccountPassword)
        }

        let credentials = BoxArtService.shared.credentials
        guard let credentials,
              !credentials.username.isEmpty,
              !credentials.password.isEmpty else { return nil }
        return (credentials.username, credentials.password)
    }
}
