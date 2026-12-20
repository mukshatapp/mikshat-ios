enum RootSettingsSection: String, CaseIterable, Hashable {
  case profile
  case general
  case map
  case navigation
  case network
  case privacy
  case about
}

enum RootSettings: String, Hashable {
  case mikshatSubscription
  case mikshatTools
  case downloadMaps
  case profile
  case units
  case zoomButtons
  case buildings3D
  case autoDownload
  case showDownloadedRegions
  case mobileInternet
  case powerManagement
  case bookmarksTextPlacement
  case largeFont
  case transliteration
  case appearance
  case iCloud
  case mapTiles
  case logging
  case perspectiveView
  case autoZoom
  case voiceInstructions
  case routingOptions
  case searchHistory
  case mikshatAbout
  case weatherStrip
  case offlineImagery
  case offlineWeather
  case offlineObservations
}

extension RootSettingsSection {
  var title: String? {
    switch self {
    case .profile, .about: nil
    case .general: L("general_settings")
    case .map: L("map")
    case .navigation: L("prefs_group_route")
    case .network: L("prefs_group_network")
    case .privacy: L("privacy")
    }
  }

  var footer: String? {
    switch self {
    case .profile, .map, .navigation, .network, .privacy, .about: nil
    case .general: nil
    }
  }
}

extension RootSettings {
  var title: String {
    switch self {
    case .mikshatSubscription: return MikshatSubscriptionText.text(ar: "اشتراك مكشات", en: "Mikshat subscription")
    case .weatherStrip: return L("mikshat_show_weather_strip")
    case .offlineImagery: return L("mikshat_offline_google_maps")
    case .offlineWeather: return L("mikshat_offline_weather_title")
    case .offlineObservations: return L("mikshat_observation_offline_title")
    case .mikshatAbout: return L("mikshat_about_title")
    case .downloadMaps: return L("download_maps")
    case .mikshatTools: return L("mikshat_compass_settings")
    case .profile: return L("profile")
    case .units: return L("measurement_units")
    case .zoomButtons: return L("pref_zoom_title")
    case .buildings3D: return L("pref_map_3d_buildings_title")
    case .autoDownload: return L("autodownload")
    case .showDownloadedRegions: return L("show_downloaded_regions")
    case .mobileInternet: return L("mobile_data")
    case .powerManagement: return L("power_managment_title")
    case .bookmarksTextPlacement: return L("bookmarks_text_placement_title")
    case .largeFont: return L("big_font")
    case .transliteration: return L("transliteration_title")
    case .appearance: return L("pref_appearance_title")
    case .iCloud: return L("mikshat_icloud_sync_title")
    case .mapTiles: return L("pref_bg_tiles_title")
    case .logging: return L("enable_logging")
    case .perspectiveView: return L("pref_map_3d_title")
    case .autoZoom: return L("pref_map_auto_zoom")
    case .voiceInstructions: return L("pref_tts_enable_title")
    case .routingOptions: return L("driving_options_title")
    case .searchHistory: return L("search_history_title")
    }
  }
}

extension RootSettings {
  var screen: SettingsScreen? {
    switch self {
    case .mikshatSubscription, .mikshatAbout, .weatherStrip, .offlineImagery, .offlineWeather, .offlineObservations: return nil
    case .downloadMaps: return nil
    case .mikshatTools: return .mikshatTools
    case .profile: return .profile
    case .units: return .units
    case .mobileInternet: return .mobileInternet
    case .powerManagement: return .powerManagement
    case .bookmarksTextPlacement: return .bookmarksTextPlacement
    case .appearance: return .appearance
    case .voiceInstructions: return .voiceInstructions
    case .mapTiles: return .mapTiles
    case .routingOptions,
         .zoomButtons,
         .buildings3D,
         .autoDownload,
         .showDownloadedRegions,
         .largeFont,
         .transliteration,
         .iCloud,
         .logging,
         .perspectiveView,
         .autoZoom,
         .searchHistory:
      return nil
    }
  }
}

extension Placement {
  var title: String {
    switch self {
    case .none: return L("hide")
    case .right: return L("show_to_the_right")
    case .bottom: return L("show_at_the_bottom")
    @unknown default: return ""
    }
  }
}

extension MWMTheme {
  var title: String {
    switch self {
    case .vehicleDay, .day: return L("pref_appearance_light")
    case .vehicleNight, .night: return L("pref_appearance_dark")
    case .auto: return L("auto")
    @unknown default: return ""
    }
  }
}

extension Units {
  var title: String {
    switch self {
    case .metric: return L("kilometres")
    case .imperial: return L("miles")
    @unknown default: return ""
    }
  }
}

extension MWMSettingsPowerManagement {
  var title: String? {
    switch self {
    case .normal: return L("power_managment_setting_never")
    case .economyMaximum: return L("power_managment_setting_manual_max")
    case .auto: return L("power_managment_setting_auto")
    case .none, .economyMedium: return nil
    @unknown default: return nil
    }
  }
}

extension SettingsItemViewModel where Item == RootSettings {
  init(setting: RootSettings, detail: String? = nil, kind: SettingsItemKind) {
    item = setting
    title = setting.title
    self.detail = detail
    self.kind = kind
  }
}

extension SettingsSectionViewModel where Section == RootSettingsSection, Item == RootSettings {
  init(section: RootSettingsSection, items: [SettingsItemViewModel<RootSettings>]) {
    self.section = section
    header = section.title?.capitalized
    footer = section.footer
    self.items = items
  }
}

struct RootSettingsState {
  var weatherStripEnabled: Bool {
    UserDefaults.standard.object(forKey: "mikshat_show_weather_strip") == nil ||
      UserDefaults.standard.bool(forKey: "mikshat_show_weather_strip")
  }
  let osmUserName: String
  let measurementUnits: Units
  let zoomButtonsEnabled: Bool
  let buildings3DEnabled: Bool
  let buildings3DEditable: Bool
  let autoDownloadEnabled: Bool
  let showDownloadedRegions: Bool
  let mobileInternetPermission: MWMNetworkPolicyPermission
  let powerManagement: MWMSettingsPowerManagement
  let bookmarksTextPlacement: Placement
  let largeFontSize: Bool
  let transliteration: Bool
  let theme: MWMTheme
  let iCloudSynchronizationEnabled: Bool
  let iCloudSynchronizationState: SynchronizationManagerState?
  let map3DEnabled: Bool
  let autoZoomEnabled: Bool
  let ttsEnabled: Bool
  let fileLoggingEnabled: Bool
  let logFileSize: UInt64
  let searchHistoryEnabled: Bool
}

typealias RootSettingsViewController = SettingsViewController<RootSettingsSection, RootSettings>
typealias RootSettingsSectionViewModel = SettingsSectionViewModel<RootSettingsSection, RootSettings>
typealias RootSettingsItemViewModel = SettingsItemViewModel<RootSettings>
