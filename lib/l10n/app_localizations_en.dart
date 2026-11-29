// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get settingsTitle => 'Settings';

  @override
  String get queueTab => 'QUEUE';

  @override
  String get lyricsTab => 'LYRICS';

  @override
  String get cancel => 'Cancel';

  @override
  String get close => 'Close';

  @override
  String get loading => 'Loading';

  @override
  String playbackFailed(String error) {
    return 'Playback failed: $error';
  }

  @override
  String get playbackAudioSessionUnavailable =>
      'Audio is busy right now. Try again in a moment.';

  @override
  String get searchHint => 'Search songs, artists or lyrics';

  @override
  String get searchIdleHint => 'Search songs, artists or lyrics';

  @override
  String get clearSearch => 'Clear search';

  @override
  String get searchClose => 'Close search';

  @override
  String searchResultsAnnouncement(int count) {
    return '$count results available';
  }

  @override
  String get searchSuggestionsLabel => 'Search suggestions';

  @override
  String searchSuggestionAction(String query) {
    return 'Search for “$query”';
  }

  @override
  String searchDidYouMean(String query) {
    return 'Did you mean “$query”?';
  }

  @override
  String copiedToClipboard(String type) {
    return 'Copied to clipboard';
  }

  @override
  String get delete => 'Delete';

  @override
  String get lyricsFetching => 'Fetching lyrics...';

  @override
  String get lyricsNotFoundForTrack => 'No lyrics found for this track.';

  @override
  String get lyricsFetchError => 'Couldn\'t fetch lyrics. Try another source.';

  @override
  String get lyricsTitle => 'Lyrics';

  @override
  String get lyricsLoading => 'Loading lyrics...';

  @override
  String get lyricsFailedToLoad => 'Failed to load lyrics.';

  @override
  String get lyricsCopyModeSnackbar =>
      'Copy mode: single repeat is on and auto-follow is paused; your settings return when you exit.';

  @override
  String get centerCurrentLine => 'Center Current Line';

  @override
  String get playlist => 'Playlist';

  @override
  String get operationFailed => 'Operation failed';

  @override
  String get settingsAppearanceTitle => 'Appearance';

  @override
  String get settingsNetworkSourcesTitle => 'Sources & online services';

  @override
  String get settingsLibraryStorageTitle => 'Library & storage';

  @override
  String get settingsDataBackupTitle => 'Data & backup';

  @override
  String get settingsGeneralTitle => 'General';

  @override
  String get settingsThemeMode => 'Theme mode';

  @override
  String get themeModeSystem => 'System';

  @override
  String get themeModeLight => 'Light';

  @override
  String get themeModeDark => 'Dark';

  @override
  String get settingsBaseColor => 'Base colors';

  @override
  String get settingsBaseColorWallpaper => 'System wallpaper';

  @override
  String get settingsBaseColorCustom => 'Custom color';

  @override
  String get settingsMonetUnavailable => 'Not supported on this platform';

  @override
  String get settingsBaseColorWallpaperActive => 'Source: system wallpaper';

  @override
  String get settingsBaseColorAccentActive => 'Source: system theme color';

  @override
  String get settingsPureBlack => 'Pure black background';

  @override
  String get settingsPureBlackSubtitle =>
      'Pure black background in dark mode — saves power on OLED';

  @override
  String get settingsSeedColor => 'Custom color';

  @override
  String get settingsFollowArtwork => 'Follow album art';

  @override
  String get settingsFollowArtworkSubtitle =>
      'Colors from the current artwork; base colors when none';

  @override
  String get coverTitle => 'Song cover';

  @override
  String get coverFollowSong => 'Song artwork';

  @override
  String get coverCustomized => 'Customized';

  @override
  String get coverChooseImage => 'Choose image';

  @override
  String get coverChangeImage => 'Change image';

  @override
  String get coverResetSong => 'Restore song artwork';

  @override
  String get coverResetToDefault => 'Use default cover';

  @override
  String get coverRestored => 'Cover restored';

  @override
  String get coverDefaultRestored => 'Molia mark restored';

  @override
  String get coverUpdated => 'Cover updated';

  @override
  String get coverUpdateFailed => 'Couldn’t update the cover. Try again';

  @override
  String get coverUnreadable => 'Couldn’t read this image. Choose another';

  @override
  String get coverDefaultTitle => 'Default cover';

  @override
  String get coverDefaultSubtitle => 'Shown when a song has no artwork';

  @override
  String get coverResetDefault => 'Restore the Molia mark';

  @override
  String get coverDefaultUpdated => 'Default cover updated';

  @override
  String get coverLabel => 'Cover';

  @override
  String get coverViewOriginal => 'View original';

  @override
  String get coverSaveOriginal => 'Save original';

  @override
  String get coverLoadFailed => 'Couldn’t load the cover. Try again';

  @override
  String get settingsAdvancedTitle => 'Advanced settings';

  @override
  String get settingsAdvancedSubtitle => 'Font, cover, window, updates';

  @override
  String get settingsDownloadsAndCacheTitle => 'Downloads & cache';

  @override
  String get settingsDownloadsAndCacheSubtitle =>
      'Save location, tasks and cleanup';

  @override
  String get settingsDataSaverQualitySubtitle =>
      'Applies while Data Saver is on';

  @override
  String get lyricsSystemMediaAdvancedTitle => 'System media lyrics advanced';

  @override
  String get lyricsSystemMediaAdvancedSubtitle =>
      'Target, format and pause behavior';

  @override
  String get lyricsDesktopAdvancedTitle => 'Desktop lyrics advanced';

  @override
  String get lyricsDesktopAdvancedSubtitle =>
      'Alignment, shadow and control bar';

  @override
  String get lyricsDesktopControlsSection => 'Control bar buttons';

  @override
  String get settingsAppFont => 'App font';

  @override
  String get fontSystemDefault => 'System default';

  @override
  String get fontPickerSearchHint => 'Search fonts';

  @override
  String get fontPickerEmpty => 'No available fonts found';

  @override
  String get posterFontLabel => 'Font';

  @override
  String get posterColorSource => 'Color source';

  @override
  String get posterColorSourceAppTheme => 'Follow app theme';

  @override
  String get posterColorSourceArtwork => 'Follow album art';

  @override
  String get posterColorSourceCustom => 'Custom color';

  @override
  String get posterColorCustomLabel => 'Custom color';

  @override
  String get posterColorUnavailable => 'No artwork for this track';

  @override
  String get posterFontFollowApp => 'Follow app font';

  @override
  String get colorBlue => 'Blue';

  @override
  String get colorPurple => 'Purple';

  @override
  String get colorGreen => 'Green';

  @override
  String get colorOrange => 'Orange';

  @override
  String get colorPink => 'Pink';

  @override
  String get colorTeal => 'Teal';

  @override
  String get settingsPlaybackTitle => 'Playback';

  @override
  String get settingsPlaybackDetailsTitle => 'Playback details';

  @override
  String get settingsFadeTitle => 'Fade in and out';

  @override
  String get settingsFadeSubtitle => 'Fade volume in and out on play and pause';

  @override
  String get settingsFadeOff => 'Off';

  @override
  String get settingsFade150 => '0.15 s';

  @override
  String get settingsFade200 => '0.2 s';

  @override
  String get settingsFade300 => '0.3 s';

  @override
  String get settingsSmartShuffleTitle => 'Fewer recent repeats';

  @override
  String get settingsSmartShuffleSubtitle => '';

  @override
  String get settingsReturnToPlayerLyricsTitle =>
      'Show lyrics when returning to the player';

  @override
  String get settingsReturnToPlayerLyricsSubtitle =>
      'Open on the lyrics tab when you enter the player from another page';

  @override
  String get settingsDefaultPlayMode => 'Default play mode';

  @override
  String get settingsDefaultPlayModeSubtitle =>
      'Used the next time playback starts; current playback is unaffected';

  @override
  String get settingsRestoreSessionTitle => 'Resume last playback';

  @override
  String get settingsRestoreSessionSubtitle =>
      'Remembers track, queue and position';

  @override
  String get settingsPlayWithOtherApps => 'Play with other apps';

  @override
  String get settingsPlayWithOtherAppsSubtitle =>
      'Navigation and voice prompts lower the music instead of stopping it';

  @override
  String get settingsLibraryAddPosition => 'Position of added songs';

  @override
  String get settingsLibraryAddPositionSubtitle => '';

  @override
  String get settingsLibraryAddPositionTop => 'Top';

  @override
  String get settingsLibraryAddPositionBottom => 'Bottom';

  @override
  String get settingsAutoSourceSwap => 'Auto source switch';

  @override
  String get settingsAutoSourceSwapSubtitle =>
      'Find another source when playback fails';

  @override
  String get settingsDataSaverTitle => 'Data saver';

  @override
  String get settingsDataSaverSubtitle =>
      'Lower audio quality and load fewer covers on mobile data';

  @override
  String get settingsDataSaverNetworkCellular => 'Mobile data · active';

  @override
  String get settingsDataSaverNetworkWifi => 'Wi-Fi · inactive';

  @override
  String get settingsDataSaverNetworkUnknown => 'Network type unavailable';

  @override
  String get settingsDataSaverQuality => 'Data saver quality cap';

  @override
  String get settingsDataSaverCovers => 'Cached artwork only on mobile data';

  @override
  String get settingsDataSaverCoversSubtitle => 'Stop loading new artwork';

  @override
  String get settingsSourcesItemSubtitle =>
      'Import scripts to search more platforms';

  @override
  String get settingsLyricsSection => 'Lyrics';

  @override
  String get settingsBottomNavTitle => 'Bottom navigation';

  @override
  String get settingsBottomNavSubtitle => 'Order and visibility';

  @override
  String get settingsBottomNavHint =>
      'Drag to reorder; toggle to show or hide a tab (at least one stays visible)';

  @override
  String get settingsBottomNavKeepOne => 'Keep at least one tab visible';

  @override
  String get settingsBottomNavKeepHome =>
      'This page is the startup page — change “Startup page” first';

  @override
  String get settingsRestoreLastPageTitle => 'Remember last page';

  @override
  String get settingsRestoreLastPageSubtitle => 'Open the page you last used';

  @override
  String get settingsStartupPageTitle => 'Startup page';

  @override
  String get settingsStartupPageSubtitle => 'Page opened when the app starts';

  @override
  String get settingsStartupPageRestoreHint =>
      'Not used while “Remember last page” is on';

  @override
  String settingsStartupPageHidden(String page, String effective) {
    return '“$page” is hidden; the app opens “$effective” instead';
  }

  @override
  String get playModeListLoop => 'Repeat all';

  @override
  String get playModeSequential => 'Sequential';

  @override
  String get playModeShuffle => 'Shuffle';

  @override
  String get playModeSingleRepeat => 'Single repeat';

  @override
  String get settingsHapticsTitle => 'Vibration feedback';

  @override
  String get settingsHapticsSubtitle => 'Light vibration on tap';

  @override
  String get settingsAutoSaveHint => 'Changes take effect immediately';

  @override
  String get settingsMoreActions => 'More actions';

  @override
  String get exportDataTitle => 'Export data';

  @override
  String get exportDataSubtitle =>
      'Full backup: playlists, sources, settings, stats, history, sign-in info and keys (keep the file safe)';

  @override
  String get settingsBackupRestoreTitle => 'Backup & restore';

  @override
  String get settingsBackupRestoreSubtitle =>
      'Export, import and favorites migration';

  @override
  String get importDataTitle => 'Import data';

  @override
  String get importDataSubtitle => 'Merge a Molia backup into local data';

  @override
  String get clearCacheTitle => 'Clear Lyrics Cache';

  @override
  String get clearCacheSubtitle => 'Clear cached lyrics';

  @override
  String get cancelButton => 'Cancel';

  @override
  String get languageSaved => 'Language setting saved';

  @override
  String get exportFailed => 'Export failed or cancelled.';

  @override
  String get importDialogTitle => 'Confirm Import';

  @override
  String get importDialogMessage =>
      'Importing merges the backup with local data; matching entries are replaced by the backup. This cannot be undone.\n\nMake sure the file is a backup exported from Molia.';

  @override
  String get importButton => 'Import Data';

  @override
  String get importSuccess => 'Data imported successfully!';

  @override
  String get importFailed => 'Failed to import data.';

  @override
  String get exportSuccess => 'Data exported successfully!';

  @override
  String savedToPath(String path) {
    return 'Saved to $path';
  }

  @override
  String savedToDownloads(String path) {
    return 'Saved to Downloads: $path';
  }

  @override
  String savedToFilesApp(String path) {
    return 'Saved to Files: $path';
  }

  @override
  String get saveFailed => 'Couldn\'t save. Try again.';

  @override
  String fileInDownloads(String path) {
    return 'File is in Downloads: $path';
  }

  @override
  String get clearCacheDialogTitle => 'Confirm Clear Cache';

  @override
  String get clearCacheDialogMessage =>
      'Are you sure you want to clear the lyrics cache? This cannot be undone.';

  @override
  String get clearCacheButton => 'Clear Cache';

  @override
  String get clearingCache => 'Clearing cache...';

  @override
  String get cacheCleared => 'Cache cleared successfully!';

  @override
  String get cacheClearFailed => 'Failed to clear cache';

  @override
  String get saveChanges => 'Save';

  @override
  String get selectLyrics => 'Select Lyrics';

  @override
  String get lyricsPosterAction => 'Lyrics poster';

  @override
  String get deselectAll => 'Deselect All';

  @override
  String selectionCountSelected(int count) {
    return '$count selected';
  }

  @override
  String get selectionRangeToHere => 'Select range to here';

  @override
  String get lyricsSelectionHint =>
      'Tap to select, long-press to select a range';

  @override
  String get copyAll => 'Copy all';

  @override
  String get copySelected => 'Copy';

  @override
  String get noLyricsSelected => 'Please select some lyrics first';

  @override
  String get sharePoster => 'Share Poster';

  @override
  String get shareAction => 'Share';

  @override
  String get shareSaveImage => 'Save image';

  @override
  String get shareCopyText => 'Copy text';

  @override
  String get shareCopied => 'Text copied';

  @override
  String get shareExportData => 'Export data';

  @override
  String get shareGenerating => 'Creating image…';

  @override
  String get shareFailed => 'Couldn\'t share. Try again.';

  @override
  String get shareGenerateFailed => 'Couldn\'t create the image. Try again.';

  @override
  String get shareSaveFailed => 'Couldn\'t save the image. Try again.';

  @override
  String get moreActions => 'More actions';

  @override
  String get posterStyle => 'Style';

  @override
  String selectedLyricsCopied(int count) {
    return 'Copied $count lines of lyrics';
  }

  @override
  String posterGenerationFailed(Object error) {
    return 'Poster generation failed: $error';
  }

  @override
  String get noLyricsToSelect => 'No lyrics available to select';

  @override
  String get nowPlayingLabel => 'Playing';

  @override
  String get libraryLabel => 'Discover';

  @override
  String get libraryTabSearch => 'Search';

  @override
  String get libraryTabLeaderboards => 'Charts';

  @override
  String get libraryTabPlaylists => 'Playlists';

  @override
  String librarySelectedCount(int count) {
    return '$count selected';
  }

  @override
  String get libraryChannelSelect => 'Select channel';

  @override
  String get libraryNoChannels =>
      'All channels are disabled. Enable channels in Source Management.';

  @override
  String get discoverChannelUnavailable =>
      'Nothing is available on this channel. Try another channel.';

  @override
  String get libraryLoadFailed => 'Couldn\'t load your library';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageSimplifiedChinese => '简体中文';

  @override
  String get noItemsFound => 'No items found';

  @override
  String get posterButtonLabel => 'Generate poster';

  @override
  String get retryButton => 'Retry';

  @override
  String get backToLibraryTooltip => 'Back to library';

  @override
  String get loadingGenerating => 'Generating poster...';

  @override
  String get currentQueueEmpty => 'Current queue is empty';

  @override
  String get queueNoUpcoming => 'No more tracks are queued';

  @override
  String get queueSingleRepeat =>
      'Repeat one: the current track replays when it ends';

  @override
  String get queueSingleRepeatHint =>
      'Repeat one: the current track replays; the queue won\'t advance automatically';

  @override
  String get queueShuffleRoundEnd =>
      'This shuffle round is done; the next track starts a new round';

  @override
  String get nowPlayingSection => 'Playing';

  @override
  String get nowPlayingPaused => 'Paused';

  @override
  String get searchLyrics => 'Search Lyrics';

  @override
  String get noCurrentTrackPlaying => 'No track currently playing';

  @override
  String get cannotGetTrackInfo => 'Cannot get current track information';

  @override
  String get lyricsSearchAppliedSuccess =>
      'Lyrics successfully searched and applied';

  @override
  String get searchResults => 'SEARCH RESULTS';

  @override
  String get noResultsFound => 'No results found';

  @override
  String get playlistType => 'Playlist';

  @override
  String get albumType => 'Album';

  @override
  String get songType => 'Song';

  @override
  String get artistType => 'Artist';

  @override
  String get retry => 'Retry';

  @override
  String get providerQQMusic => 'QQ Music';

  @override
  String get providerLRCLIB => 'LRCLIB';

  @override
  String get providerNetease => 'NetEase Music';

  @override
  String get providerKugou => 'Kugou Music';

  @override
  String get providerKuwo => 'Kuwo Music';

  @override
  String get providerMigu => 'Migu Music';

  @override
  String get lyricsBestMatch => 'Best match';

  @override
  String get lyricsPreviewTitle => 'Lyrics preview';

  @override
  String get playingFrom => 'PLAYING FROM';

  @override
  String get playFromAlbum => 'PLAY FROM ALBUM';

  @override
  String get playFromPlaylist => 'PLAY FROM PLAYLIST';

  @override
  String get play => 'Play';

  @override
  String get pause => 'Pause';

  @override
  String get sourcesTitle => 'Source Management';

  @override
  String get sourcesStatusSection => 'Status';

  @override
  String get sourcesImportSection => 'Import script';

  @override
  String get anyListenEntry => 'any-listen';

  @override
  String get anyListenIntroBody =>
      'any-listen is a self-hosted music service. Once enabled, its online sources appear in search.';

  @override
  String get anyListenIntroHint =>
      'This integration has not been tested against a real server and may not work yet.';

  @override
  String get anyListenServerSection => 'Server';

  @override
  String get anyListenServerUrl => 'Server address';

  @override
  String get anyListenServerUrlHint => 'Address of your any-listen service';

  @override
  String get anyListenServerUrlRequired => 'Enter the server address first';

  @override
  String get anyListenServerUrlRequiredToEnable =>
      'Enter the server address before enabling';

  @override
  String get anyListenToken => 'Access password (optional)';

  @override
  String get anyListenTokenPlaceholder =>
      'After a successful test, paste the access password provided by the server';

  @override
  String get anyListenTokenShow => 'Show access password';

  @override
  String get anyListenTokenHide => 'Hide access password';

  @override
  String get anyListenEnable => 'Enable any-listen source';

  @override
  String get anyListenEnableSubtitle =>
      'When off, it is hidden from search and makes no network requests';

  @override
  String get anyListenTest => 'Test connection';

  @override
  String get anyListenSaveFailed => 'Save failed: cannot write local storage';

  @override
  String get sourcesNoneActive => 'No source enabled';

  @override
  String sourcesActiveSource(String name, String version) {
    return 'Active source: $name $version';
  }

  @override
  String get sourcesActivating => 'Activating…';

  @override
  String sourcesActivationFailed(String error) {
    return 'Activation failed: $error';
  }

  @override
  String sourcesAuthor(String author) {
    return 'Author: $author';
  }

  @override
  String get sourcesUpdateAlertTitle => 'Source update available';

  @override
  String get sourcesOpenUpdateUrl => 'Open update URL';

  @override
  String get sourcesUpdateDismiss => 'Got it';

  @override
  String get sourcesUpdateNow => 'Update now';

  @override
  String get sourcesUpdating => 'Updating…';

  @override
  String sourcesUpdateSuccess(String version) {
    return 'Updated to $version';
  }

  @override
  String get sourcesUpdateNoUpdate => 'Already up to date';

  @override
  String sourcesUpdateFailed(String reason) {
    return 'Update failed: $reason';
  }

  @override
  String get sourcesUpdateManualHint =>
      'This URL is not a script file. Open the update page and import it manually.';

  @override
  String get sourcesImportFromFile => 'Import from file';

  @override
  String get sourcesImportFromFileSubtitle =>
      'Choose an LX Music source script (.js)';

  @override
  String get sourcesImportFromText => 'Paste script';

  @override
  String get sourcesImportFromTextSubtitle =>
      'Paste the full script from the clipboard';

  @override
  String get sourcesImportFromUrl => 'Import from URL';

  @override
  String get sourcesImportFromUrlSubtitle => 'Download a script from a link';

  @override
  String get sourcesDefaultQuality => 'Default quality';

  @override
  String get sourcesQualityHiRes => 'Hi-Res';

  @override
  String get sourcesQualityLossless => 'Lossless';

  @override
  String get sourcesQualityWav => 'WAV';

  @override
  String get sourcesQualityApe => 'APE';

  @override
  String get sourcesQuality320k => '320K';

  @override
  String get sourcesQuality192k => '192K';

  @override
  String get sourcesQuality128k => '128K';

  @override
  String get sourcesQuality64k => '64K';

  @override
  String get sourcesQualityHint =>
      'Play at this quality when available; fall back automatically otherwise';

  @override
  String get sourcesSortTitle => 'Channel order';

  @override
  String get sourcesSortReset => 'Reset';

  @override
  String get sourcesSortResetSubtitle =>
      'Restore the default order: script sources first, built-in platforms after';

  @override
  String get sourcesSortHint =>
      'Discover and search follow this order; new channels go to the end, and disabled channels disappear.';

  @override
  String get sourcesChannelDisabled => 'Disabled';

  @override
  String get sourcesNoSearchableSources =>
      'No searchable sources yet. Enable a source script to list searchable platforms here.';

  @override
  String get sourcesKindLx => 'Script source';

  @override
  String get sourcesKindBuiltin => 'Built-in platform';

  @override
  String sourcesImportedScripts(int count) {
    return 'Imported scripts ($count)';
  }

  @override
  String get sourcesNoScripts =>
      'No source scripts imported yet. Community sources can be found on GitHub by searching for “lx-music-source”.';

  @override
  String sourcesScriptByAuthor(String author) {
    return 'by $author';
  }

  @override
  String get sourcesScriptActions => 'Source script actions';

  @override
  String get sourcesEnable => 'Enable';

  @override
  String get sourcesDisable => 'Disable';

  @override
  String sourcesActivated(String name) {
    return 'Source enabled: $name';
  }

  @override
  String sourcesActivateFailed(String error) {
    return 'Failed to enable: $error';
  }

  @override
  String get sourcesDeleteScriptTitle => 'Delete source script';

  @override
  String sourcesDeleteScriptConfirm(String name) {
    return 'Delete “$name”?';
  }

  @override
  String get sourcesDisclaimerTitle => 'Import source script';

  @override
  String get sourcesDisclaimerBody =>
      'Source scripts are executable code from third parties; once imported they run on this device and can access the network.\nOnly import scripts from trusted sources. Their availability and legality are the provider’s responsibility.';

  @override
  String get sourcesContinueImport => 'Continue import';

  @override
  String sourcesImportFailed(String error) {
    return 'Import failed: $error';
  }

  @override
  String get sourcesPasteTitle => 'Paste source script';

  @override
  String get sourcesPasteHint => 'Paste the full source script';

  @override
  String get sourcesImportAction => 'Import';

  @override
  String get sourcesDownloadAndImport => 'Download & import';

  @override
  String get sourcesAutoUpdateSection => 'Automatic updates';

  @override
  String get sourcesAutoUpdatePolicyTitle => 'Check for source updates';

  @override
  String get sourcesAutoUpdatePolicySubtitle =>
      'On every launch, once a day, or only when updating manually';

  @override
  String get sourcesAutoUpdatePolicyStartup => 'Every launch';

  @override
  String get sourcesAutoUpdatePolicyDaily => 'Daily';

  @override
  String get sourcesAutoUpdatePolicyNever => 'Never';

  @override
  String get sourcesAutoUpdateSilentTitle => 'Silent updates';

  @override
  String get sourcesAutoUpdateSilentSubtitle =>
      'Install new versions without asking';

  @override
  String get sourcesAutoUpdateSilentHint =>
      'Applies only to scripts with an update URL. New script code runs automatically, so only enable this for sources you trust.';

  @override
  String get searchFailed => 'Search failed';

  @override
  String get searchNoSourcesTitle => 'No sources available';

  @override
  String get searchNoSourcesHint =>
      'Bilibili works without a script; if unavailable, re-enable it or import source scripts in Source Management.';

  @override
  String get searchChannelUnsupported =>
      'This channel doesn\'t support search. Try another channel.';

  @override
  String searchNoResultsInSource(String source) {
    return 'No results found in “$source”';
  }

  @override
  String get searchKindSongs => 'Songs';

  @override
  String get searchKindArtists => 'Artists';

  @override
  String get searchKindLyrics => 'Lyrics';

  @override
  String get searchLoadMoreFailed => 'Failed to load more results';

  @override
  String get searchSourcesLabel => 'Search sources';

  @override
  String get searchGroupEmpty => 'No results';

  @override
  String get searchLoadMore => 'Load more';

  @override
  String get searchKeyboardHint =>
      '↑↓ Select · Enter Open · Ctrl+Enter View all · Esc Close';

  @override
  String get languageSettingTitle => 'App Language';

  @override
  String get languageSettingSubtitle => 'Change the interface display language';

  @override
  String get languageSystem => 'System default';

  @override
  String get recentlyPlayedEmpty =>
      'Albums and playlists you listen to will show up here.';

  @override
  String get libraryRecentPlays => 'Recent Plays';

  @override
  String get libraryPlaylists => 'My Playlists';

  @override
  String get libraryImportFavorites => 'Import Favorites';

  @override
  String get libraryImportFavoritesSubtitle =>
      'Import a favorites list exported from LX Music (.lxmc)';

  @override
  String libraryImportSuccess(int count) {
    return 'Imported $count tracks';
  }

  @override
  String libraryImportFailed(String reason) {
    return 'Import failed: $reason';
  }

  @override
  String get libraryImportUnsupported =>
      'Importing .lxmc favorites is not supported on this platform';

  @override
  String get libraryImportNoTracks => 'No importable tracks found in the file';

  @override
  String get historyClear => 'Clear history';

  @override
  String get historyClearConfirm =>
      'Clear all play history? This cannot be undone.';

  @override
  String get historyEmpty => 'No play history yet';

  @override
  String get favoriteAdd => 'Add to favorites';

  @override
  String get favoriteRemove => 'Remove from favorites';

  @override
  String get favoritesPlaylistName => 'Favorites';

  @override
  String get favoritesLabel => 'Favorites';

  @override
  String get favoritesEmpty => 'No favorites yet';

  @override
  String get favoritesSearchHint => 'Search songs';

  @override
  String get favoritesSearchEmpty => 'No matching tracks';

  @override
  String get favoritesLocateMissing => 'The current song isn\'t in this list';

  @override
  String get favoritesLocateNoTrack => 'Nothing is playing right now';

  @override
  String get favoritesLocateUnavailable =>
      'Choose favorites or a playlist first';

  @override
  String get favoritesSwitchTitle => 'Switch collection';

  @override
  String get shufflePlay => 'Shuffle';

  @override
  String get sortTooltip => 'Sort';

  @override
  String get trackActionsTooltip => 'Track actions';

  @override
  String get sortDefaultOrder => 'Default order';

  @override
  String get tableColumnArtist => 'Artist';

  @override
  String get tableColumnAlbum => 'Album';

  @override
  String get tableColumnPlayedAt => 'Played at';

  @override
  String get tableColumnDuration => 'Duration';

  @override
  String get viewAllResults => 'View all results';

  @override
  String get sortByTitle => 'Title';

  @override
  String get sortByArtist => 'Artist';

  @override
  String get playAll => 'Play all';

  @override
  String get playAllShuffled => 'Shuffle all';

  @override
  String get nextTrackTooltip => 'Next track';

  @override
  String get previousTrackTooltip => 'Previous track';

  @override
  String get playerBarVolume => 'Volume';

  @override
  String playerBarVolumePercent(int percent) {
    return '$percent%';
  }

  @override
  String get playerBarMute => 'Mute';

  @override
  String get playerBarUnmute => 'Unmute';

  @override
  String get playerBarQueue => 'Queue';

  @override
  String get queuePanelNowPlaying => 'Playing';

  @override
  String get windowMinimize => 'Minimize';

  @override
  String get windowMaximize => 'Maximize';

  @override
  String get windowRestore => 'Restore';

  @override
  String get windowClose => 'Close';

  @override
  String get playlistEmpty =>
      'No playlists yet. Create one or import an LX Music favorites file.';

  @override
  String get playlistTracksEmpty => 'This playlist has no tracks yet';

  @override
  String playlistTrackCount(int count) {
    return '$count tracks';
  }

  @override
  String get playlistDelete => 'Delete playlist';

  @override
  String playlistDeleteConfirm(String name) {
    return 'Delete “$name”?';
  }

  @override
  String get playlistRemoveTrack => 'Remove from playlist';

  @override
  String get playlistCreate => 'New playlist';

  @override
  String get playlistCreateConfirm => 'Create';

  @override
  String get playlistCreateHint => 'Playlist name';

  @override
  String get playlistNameRequired => 'Enter a playlist name';

  @override
  String get playlistNameExists => 'A playlist with this name already exists';

  @override
  String get playlistRename => 'Rename playlist';

  @override
  String get addToPlaylist => 'Add to playlist';

  @override
  String get addToQueue => 'Add to queue';

  @override
  String get addedToQueue => 'Added to queue';

  @override
  String get playNext => 'Play next';

  @override
  String get moveQueueUp => 'Move up';

  @override
  String get moveQueueDown => 'Move down';

  @override
  String get removeFromQueue => 'Remove from queue';

  @override
  String get playlistReorder => 'Reorder';

  @override
  String get playlistReorderHint => 'Long-press and drag to reorder';

  @override
  String get playlistReorderDone => 'Done';

  @override
  String get selectAllItems => 'Select all';

  @override
  String get historyDeleteEntry => 'Delete entry';

  @override
  String get sourceSwap => 'Change source';

  @override
  String get sourceSwapSearching => 'Searching sources…';

  @override
  String get sourceSwapEmpty => 'No match found';

  @override
  String get sourceSwapNoSources => 'No sources available';

  @override
  String sourceSwapFailedSources(String sources) {
    return 'Search failed for $sources';
  }

  @override
  String get sourceSwapConfirm => 'Change source';

  @override
  String get sourceSwapPreviewContext => 'Source preview';

  @override
  String get sourceSwapDuplicateTitle => 'Track already exists';

  @override
  String get sourceSwapDuplicateMessage =>
      'This song is already in the list. Changing the source replaces the existing version.';

  @override
  String get sourceSwapDone => 'Source changed';

  @override
  String get sourceSwapQueueFollowed => 'Source changed and playback switched';

  @override
  String get sourceSwapNotFound =>
      'The track is no longer in its original place';

  @override
  String get sourceSwapApplyFailed =>
      'Failed to change source, please try again';

  @override
  String get sourceSwapTabLyrics => 'Lyrics';

  @override
  String get sourceSwapTabAudio => 'Audio';

  @override
  String get sourceSwapAllSources => 'All';

  @override
  String get sourceSwapSources => 'Sources';

  @override
  String get sourceSwapSearchHint => 'Search title or artist';

  @override
  String get sourceSwapSearchEmpty => 'Enter a title or artist to search';

  @override
  String get sourceSwapEmptyHint => 'Try another keyword or source';

  @override
  String get sourceSwapNoSourcesHint =>
      'Enable a source to see searchable platforms here';

  @override
  String get sourceSwapLyricsConfirm => 'Use these lyrics';

  @override
  String get sourceSwapViewAll => 'View all';

  @override
  String get lyricsSourceNoSources => 'No lyric sources available';

  @override
  String get lyricsSourceNoSourcesHint =>
      'Enable a platform to see lyric sources here';

  @override
  String playlistAddedTo(String name) {
    return 'Added to “$name”';
  }

  @override
  String get playlistAlreadyContains => 'Already in playlist';

  @override
  String get playlistImportToMine => 'Import to my playlists';

  @override
  String get playlistImportFromFile => 'Import from .lxmc file';

  @override
  String get playlistImportFromLink => 'Import from playlist or favorites link';

  @override
  String get playlistImportChannel => 'Platform';

  @override
  String get playlistImportEmpty => 'Nothing to import';

  @override
  String get playlistImportedName => 'Imported playlist';

  @override
  String get discoverSectionTitle => 'Discover';

  @override
  String get discoverLeaderboards => 'Charts';

  @override
  String get discoverPlaylists => 'Playlists';

  @override
  String get discoverHotSearches => 'Trending';

  @override
  String get discoverOpenPlaylist => 'Open playlist';

  @override
  String get discoverOpenPlaylistHint =>
      'Paste a playlist or favorites link or ID';

  @override
  String get discoverOpen => 'Open';

  @override
  String get discoverPlaylistSearchHint => 'Search playlists';

  @override
  String get discoverHotTags => 'Popular tags';

  @override
  String get discoverAll => 'All';

  @override
  String get discoverAllTags => 'All tags';

  @override
  String get discoverTags => 'Tags';

  @override
  String get discoverLoadFailed => 'Failed to load';

  @override
  String get discoverRetry => 'Retry';

  @override
  String get discoverNoContent => 'Nothing here yet';

  @override
  String get discoverSearchEmpty => 'No playlists found';

  @override
  String discoverPlaylistAuthor(String author) {
    return 'by $author';
  }

  @override
  String get discoverAddToPlaylist => 'Add to playlist';

  @override
  String get discoverNoPlaylists =>
      'No playlists yet. Favorite a song first to create one.';

  @override
  String discoverPlayCount(String count) {
    return '$count plays';
  }

  @override
  String get albumEmpty => 'No tracks in this album';

  @override
  String get albumLoadFailed => 'Failed to load album';

  @override
  String get artistEmpty => 'No tracks for this artist';

  @override
  String get artistLoadFailed => 'Failed to load artist';

  @override
  String get artistNotFound => 'Artist not found';

  @override
  String get unknownArtist => 'Unknown artist';

  @override
  String artistSongCount(int count) {
    return '$count songs';
  }

  @override
  String albumYear(int year) {
    return '$year';
  }

  @override
  String get settingsAppTitle => 'App name';

  @override
  String get settingsAppTitleDialogTitle => 'App name';

  @override
  String get settingsAppTitleHint => 'Enter a name';

  @override
  String get appName => 'Molia';

  @override
  String get libraryHistory => 'Play History';

  @override
  String get libraryLocalSongs => 'Local tracks';

  @override
  String get libraryImportLocalSongs => 'Import local tracks';

  @override
  String get localCacheCheck => 'Check local cache';

  @override
  String get localCacheCheckDone => 'Local cache checked';

  @override
  String libraryImportLocalSongsDone(int count) {
    return 'Imported $count tracks';
  }

  @override
  String libraryImportLocalSongsSkipped(int imported, int skipped) {
    return 'Imported $imported tracks, $skipped skipped';
  }

  @override
  String get localSongsEmpty => 'No local tracks yet';

  @override
  String get localSongsRemove => 'Remove from list';

  @override
  String get localSongsRemoveConfirm =>
      'Removes the entry only; the original file is kept.';

  @override
  String get libraryListEnd => '— End —';

  @override
  String get settingsCacheTitle => 'Cache management';

  @override
  String get cachePartitionAudio => 'Audio cache';

  @override
  String get cachePartitionLyrics => 'Lyrics cache';

  @override
  String get cachePartitionArtwork => 'Artwork cache';

  @override
  String cacheUsage(String size, int count) {
    return '$size · $count items';
  }

  @override
  String get cacheUsageComputing => 'Calculating…';

  @override
  String get cachePolicyAudioEnabled => 'Cache audio while playing';

  @override
  String get cachePolicyAudioMax => 'Size limit';

  @override
  String get cachePolicyLyricsTtl => 'Keep lyrics for';

  @override
  String get cachePolicyArtworkMax => 'Max artwork objects';

  @override
  String get cachePolicyArtworkStale => 'Expire artwork after';

  @override
  String get cacheUnlimited => 'Unlimited';

  @override
  String get cacheNeverExpire => 'Never';

  @override
  String cacheValueMb(int value) {
    return '$value MB';
  }

  @override
  String cacheValueGb(int value) {
    return '$value GB';
  }

  @override
  String cacheValueDays(int value) {
    return '$value days';
  }

  @override
  String cacheValueItems(int value) {
    return '$value';
  }

  @override
  String get cacheUnitMb => 'MB';

  @override
  String get cacheUnitDays => 'days';

  @override
  String get cacheUnitItems => 'items';

  @override
  String cacheCustomHint(String label, int min, int max) {
    return '0 = $label · Range $min–$max';
  }

  @override
  String cacheAudioMaxSuggested(String value) {
    return 'Suggested: $value';
  }

  @override
  String cacheCustomRangeError(int min, int max) {
    return 'Enter an integer between $min and $max';
  }

  @override
  String get cacheClearPartition => 'Clear';

  @override
  String cacheClearPartitionNamed(String part) {
    return 'Clear $part';
  }

  @override
  String get cacheUsageTitle => 'Used space';

  @override
  String get cacheClearAll => 'Clear all caches';

  @override
  String get cacheClearAllConfirm =>
      'Clear all caches (audio, lyrics and artwork)? This cannot be undone.';

  @override
  String get lyricsContentTitle => 'Lyrics & outputs';

  @override
  String get lyricsContentSubtitle =>
      'Lyrics page, notification and car lyrics';

  @override
  String get lyricsPageTitle => 'Lyrics page';

  @override
  String get lyricsPageTranslationSubtitle => '';

  @override
  String get lyricsPageRomaSubtitle => '';

  @override
  String get lyricsDisplaySharedTitle => 'Lyric outputs';

  @override
  String get lyricsDisplayTranslation => 'Translation';

  @override
  String get lyricsDisplayTranslationSubtitle =>
      'Show translation in system lyrics';

  @override
  String get lyricsDisplayRoma => 'Romanization';

  @override
  String get lyricsDisplayRomaSubtitle => 'Show romanization in system lyrics';

  @override
  String get lyricsDisplayUnsynced => 'Unsynced lyrics';

  @override
  String get lyricsDisplayUnsyncedTitle => 'Show song title';

  @override
  String get lyricsDisplayUnsyncedHide => 'Hide';

  @override
  String get lyricsDisplayUnsyncedFirstLine => 'Show first line';

  @override
  String get lyricsDisplayOffset => 'Lyric offset';

  @override
  String lyricsDisplayOffsetValue(int ms) {
    return '$ms ms';
  }

  @override
  String get lyricsDesktopTitle => 'Floating lyrics';

  @override
  String get lyricsDesktopEntrySubtitle => 'Style, behavior and colors';

  @override
  String get lyricsDesktopEnable => 'Enable floating lyrics';

  @override
  String get lyricsDesktopEnableSubtitle =>
      'Show the current line above other apps';

  @override
  String get lyricsDesktopPermissionNeeded => 'Overlay permission required';

  @override
  String get lyricsDesktopPermissionGrant => 'Grant';

  @override
  String get lyricsDesktopPreview => 'Style preview';

  @override
  String get lyricsDesktopPreviewLine => 'I can\'t just be an ordinary friend';

  @override
  String get lyricsDesktopPreviewTranslation => '我无法只是普通朋友';

  @override
  String get lyricsDesktopFontSize => 'Font size';

  @override
  String get lyricsDesktopOpacity => 'Opacity';

  @override
  String get lyricsDesktopWidth => 'Width';

  @override
  String get lyricsDesktopMaxLines => 'Visible lines';

  @override
  String get lyricsDesktopAlign => 'Horizontal align';

  @override
  String get lyricsDesktopAlignLeft => 'Left';

  @override
  String get lyricsDesktopAlignCenter => 'Center';

  @override
  String get lyricsDesktopAlignRight => 'Right';

  @override
  String get lyricsDesktopColorPlayed => 'Current line color';

  @override
  String get lyricsDesktopColorUnplayed => 'Other lines color';

  @override
  String get lyricsDesktopColorShadow => 'Shadow color';

  @override
  String get lyricsDesktopSchemeSource => 'Color source';

  @override
  String get lyricsDesktopSchemeAppTheme => 'Follow app theme';

  @override
  String get lyricsDesktopSchemeArtwork => 'Follow album art';

  @override
  String get lyricsDesktopLock => 'Lock position (mouse clicks pass through)';

  @override
  String get lyricsDesktopFreeze => 'Pause updates while the screen is off';

  @override
  String get lyricsDesktopPauseBehavior => 'When paused';

  @override
  String get lyricsDesktopHideOnPause => 'Hide when paused';

  @override
  String get lyricsDesktopHideOnPauseSubtitle =>
      'Collapse the floating window while paused; it returns when playback resumes';

  @override
  String get lyricsDesktopPauseFallbackOverridden =>
      'The whole window is hidden while paused, so this setting has no effect';

  @override
  String get lyricsDesktopNoLyrics => 'Without lyrics';

  @override
  String get lyricsDesktopAnimation => 'Line transition animation';

  @override
  String get lyricsDesktopScrollMode => 'Long line scrolling';

  @override
  String get lyricsDesktopScrollModeSubtitle =>
      'Follow singing: text moves with the highlight; Constant: scrolls at a steady speed';

  @override
  String get lyricsDesktopScrollFollow => 'Follow singing';

  @override
  String get lyricsDesktopScrollConstant => 'Constant speed';

  @override
  String get lyricsDesktopBehaviorSection => 'Behavior & controls';

  @override
  String get lyricsSharedDisplaySection => 'Lyric display';

  @override
  String get lyricsDesktopResetPosition => 'Reset position';

  @override
  String get lyricsControlPlayPause => 'Play / pause';

  @override
  String get lyricsControlPrevious => 'Previous';

  @override
  String get lyricsControlNext => 'Next';

  @override
  String get lyricsControlTranslation => 'Translation';

  @override
  String get lyricsControlLock => 'Lock';

  @override
  String get lyricsControlClose => 'Close';

  @override
  String get lyricsSystemMediaTitle => 'System media lyrics';

  @override
  String get lyricsSystemMediaSubtitle =>
      'Notification, lock screen and Bluetooth';

  @override
  String get lyricsBehaviorKeep => 'Keep';

  @override
  String get lyricsBehaviorTitle => 'Song title';

  @override
  String get lyricsBehaviorClear => 'Clear';

  @override
  String get lyricsNotificationTitle => 'Notification & lock screen';

  @override
  String get lyricsNotificationEnable => 'Show lyrics in notification';

  @override
  String get lyricsNotificationEnableSubtitle =>
      'Sync lyrics to system playback controls';

  @override
  String get lyricsMetadataTarget => 'Show in';

  @override
  String get lyricsMetadataTargetSubtitle => 'Subtitle';

  @override
  String get lyricsMetadataTargetArtist => 'Artist';

  @override
  String get lyricsMetadataTargetTitle => 'Title';

  @override
  String get lyricsMetadataTargetAlbum => 'Album';

  @override
  String get lyricsMetadataFormat => 'Format';

  @override
  String get lyricsMetadataFormatLyric => 'Lyrics only';

  @override
  String get lyricsMetadataFormatLyricTitle => 'Lyrics · title';

  @override
  String get lyricsMetadataFormatTitleLyric => 'Title · lyrics';

  @override
  String get lyricsMetadataIncludeTranslation => 'Include translation';

  @override
  String get lyricsMetadataPauseBehavior => 'When paused';

  @override
  String get lyricsBluetoothTitle => 'Bluetooth lyrics';

  @override
  String get lyricsBluetoothEnable => 'Show lyrics on car display';

  @override
  String get lyricsBluetoothEnableSubtitle =>
      'Show lyrics on car units and the lock screen';

  @override
  String get lyricsBluetoothOnlyA2dp =>
      'Only while Bluetooth audio is connected';

  @override
  String get lyricsBluetoothStatusConnected => 'Bluetooth audio connected';

  @override
  String get lyricsBluetoothStatusDisconnected =>
      'Bluetooth audio not connected';

  @override
  String get lyricsBluetoothUpdateInterval => 'Update interval';

  @override
  String get lyricsBluetoothIntervalLine => 'Every line';

  @override
  String get lyricsBluetoothInterval1s => 'Every second';

  @override
  String get lyricsBluetoothInterval2s => 'Every 2 seconds';

  @override
  String get lyricsNotificationPermissionTitle =>
      'Notification permission needed';

  @override
  String get lyricsNotificationPermissionSubtitle =>
      'Allow notifications so media controls can stay visible; tap to open system settings';

  @override
  String get lyricsMediaSessionUnavailable =>
      'System media controls failed to start: notification/lock-screen lyrics and playback controls are unavailable';

  @override
  String get lyricsDisplayUnsupported =>
      'Lyric outputs are not available on this platform';

  @override
  String get colorPickerTitle => 'Pick a color';

  @override
  String get colorPickerCustom => 'Custom color…';

  @override
  String get colorPickerHex => 'Hex color';

  @override
  String get colorPickerInvalid => 'Invalid color value';

  @override
  String get colorPickerHue => 'Hue';

  @override
  String get colorPickerSaturation => 'Saturation';

  @override
  String get colorPickerBrightness => 'Brightness';

  @override
  String get colorPickerOpacity => 'Opacity';

  @override
  String get lyricsColorSource => 'Color';

  @override
  String get lyricsColorSourceCustom => 'Custom';

  @override
  String get lyricsColorSourcePrimary => 'Primary';

  @override
  String get lyricsColorSourceSecondary => 'Secondary';

  @override
  String get lyricsColorSourceTertiary => 'Tertiary';

  @override
  String get lyricsColorSourceOnSurface => 'On surface';

  @override
  String get lyricsColorSourceOnSurfaceVariant => 'Variant';

  @override
  String get lyricsColorSourceSurface => 'Surface';

  @override
  String get lyricsDesktopColorThemeHint =>
      '“App theme” follows appearance; “Artwork” follows the current song.';

  @override
  String get statsTitle => 'Listening Stats';

  @override
  String get annualReportTitle => 'Yearly listening report';

  @override
  String annualReportEntrySubtitle(int year) {
    return 'Your $year in review';
  }

  @override
  String get annualReportEntryAction => 'View report';

  @override
  String get annualReportPickYear => 'Choose year';

  @override
  String get annualReportSubtitle => 'Yearly listening report';

  @override
  String get annualReportListenedCaption => 'listened this year';

  @override
  String get annualReportStreakCaption => 'days in a row';

  @override
  String get annualReportTopTracks => 'Top tracks';

  @override
  String get annualReportTopArtists => 'Top artists';

  @override
  String get annualReportTopAlbums => 'Top albums';

  @override
  String get annualReportPlatforms => 'Platforms';

  @override
  String get annualReportMonthly => 'Monthly trend';

  @override
  String annualReportMonthLabel(int month, String duration) {
    return 'Month $month: $duration';
  }

  @override
  String get annualReportFirstPlay => 'First play of the year';

  @override
  String get annualReportLastPlay => 'Last play of the year';

  @override
  String annualReportCoverage(String start, String end) {
    return 'Data from $start to $end';
  }

  @override
  String get annualReportAsOfToday => 'As of today';

  @override
  String get annualReportRecordingOff =>
      'Listening history is off, so this report only includes what was recorded before.';

  @override
  String get annualReportPartialCoverage =>
      'This year only covers part of the period.';

  @override
  String get annualReportEmpty => 'No listening in this year';

  @override
  String get annualReportEmptyHint =>
      'Try another year, or play a few songs and come back.';

  @override
  String get annualReportSharePoster => 'Share poster';

  @override
  String get annualReportLoadFailed => 'Couldn\'t load the report';

  @override
  String get annualReportSavePlaylist => 'Save as playlist';

  @override
  String annualReportPlaylistName(int year) {
    return 'Most played in $year';
  }

  @override
  String annualReportPlaylistAddedTracks(String name, int count) {
    return 'Added $count tracks to $name';
  }

  @override
  String get annualReportPlaylistFailed =>
      'Couldn\'t save the playlist. Try again.';

  @override
  String get annualReportStatTracks => 'Tracks';

  @override
  String get annualReportStatArtists => 'Artists';

  @override
  String annualReportTopPlatform(String platform) {
    return 'Most used: $platform';
  }

  @override
  String get statsSourceOther => 'Other platforms';

  @override
  String get statsSubtitle =>
      'Play counts, listening time, and activity heatmaps (stored on this device only)';

  @override
  String get statsSettingsSubtitle => 'Plays, heatmaps and export';

  @override
  String get statsRecordSwitch => 'Record listening stats';

  @override
  String get statsRecordSwitchSubtitle =>
      'Turn off to stop recording; existing data is kept';

  @override
  String get statsRangeWeek => '7 days';

  @override
  String get statsRangeMonth => '30 days';

  @override
  String get statsRangeAll => 'All';

  @override
  String get statsRangeTitle => 'Time range';

  @override
  String get statsValueDuration => 'Time';

  @override
  String get statsValueCount => 'Plays';

  @override
  String get statsPlays => 'Valid plays';

  @override
  String get statsListened => 'Listening time';

  @override
  String get statsTracks => 'Tracks played';

  @override
  String get statsSince => 'Since';

  @override
  String get statsCompleteRate => 'Completion rate';

  @override
  String get statsSkipRate => 'Skip rate';

  @override
  String get statsSources => 'Sources';

  @override
  String get statsWeekdayHour => 'Listening times';

  @override
  String get statsTopTracks => 'Most played';

  @override
  String get statsTopArtists => 'Top artists';

  @override
  String get statsEmpty => 'No listening history yet';

  @override
  String get statsEmptyHint => 'Play some songs and come back';

  @override
  String get statsExport => 'Export listening data';

  @override
  String get statsExportFailed => 'Export failed';

  @override
  String get statsShareTitle => 'Share listening stats';

  @override
  String get statsPosterTitle => 'Listening stats';

  @override
  String get statsPosterEmpty => 'No listening data to turn into an image yet';

  @override
  String get statsClear => 'Clear stats';

  @override
  String get statsClearConfirm =>
      'This will delete all listening stat events. This cannot be undone.';

  @override
  String get statsCleared => 'Listening stats cleared';

  @override
  String statsPlaysCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count plays',
      one: '1 play',
    );
    return '$_temp0';
  }

  @override
  String statsDurationSeconds(int count) {
    return '$count s';
  }

  @override
  String statsDurationMinutes(int count) {
    return '$count min';
  }

  @override
  String statsDurationHours(int hours, int minutes) {
    return '$hours h $minutes min';
  }

  @override
  String statsDaySummary(int count, String duration) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count plays',
      one: '1 play',
    );
    return '$_temp0 · $duration';
  }

  @override
  String statsTooltip(String date, String value) {
    return '$date · $value';
  }

  @override
  String statsEventListened(String duration) {
    return 'Listened $duration';
  }

  @override
  String get aiDjTitle => 'AI DJ';

  @override
  String get aiDjSettingsSubtitle => 'AI radio with your own key';

  @override
  String get aiDjNotConfigured => 'AI service is not configured yet';

  @override
  String get aiDjRequestFailed => 'AI request failed. Try again later.';

  @override
  String get aiDjUnauthorized => 'Invalid API key or permission denied';

  @override
  String get aiDjRateLimited => 'Rate limited. Try again later.';

  @override
  String get aiDjBadResponse => 'The AI response could not be parsed';

  @override
  String get aiDjNothingResolved => 'No playable tracks in this batch';

  @override
  String get aiDjStatusOff => 'Off';

  @override
  String get aiDjStatusPreparing => 'Preparing…';

  @override
  String get aiDjStatusPlaying => 'Live';

  @override
  String get aiDjStatusError => 'Paused (queue kept)';

  @override
  String get aiDjToggle => 'AI DJ mode';

  @override
  String get aiDjToggleSubtitle =>
      'AI keeps picking songs into the queue and continues when it ends';

  @override
  String get aiDjFeedMore => 'More';

  @override
  String get aiDjStopKeepQueue => 'Keep playing';

  @override
  String get aiDjStopClearQueue => 'Clear queue & stop';

  @override
  String get aiDjStopDialogTitle => 'Exit AI DJ?';

  @override
  String get aiDjConsentTitle => 'Before you start';

  @override
  String get aiDjConsentBody =>
      'When enabled, your listening profile (stats summary, the latest 50 plays, songs already heard, favorite tracks, and your playlists) is sent to the AI service you configure to generate recommendations. Data goes directly to that service, not through this app, and no built-in key is provided.\nTurning the mode off stops recommendations; clearing the config disconnects it.';

  @override
  String get aiDjAgree => 'Agree & start';

  @override
  String get aiDjConfigTitle => 'AI service';

  @override
  String get aiDjBaseUrl => 'Base URL';

  @override
  String get aiDjApiKey => 'API key';

  @override
  String get aiDjModel => 'Model';

  @override
  String get aiDjPresetCustom => 'Custom';

  @override
  String get aiDjTestConnection => 'Test connection';

  @override
  String get aiDjTestSucceeded => 'Connected';

  @override
  String get aiDjTestSaved => 'Connected — config saved';

  @override
  String get aiDjClearConfig => 'Clear';

  @override
  String aiDjQueued(int count) {
    return '$count recommendations left in the queue';
  }

  @override
  String aiDjSkippedCount(int count) {
    return '$count skipped';
  }

  @override
  String aiDjLikedCount(int count) {
    return '$count liked';
  }

  @override
  String aiDjUnresolved(int count) {
    return '$count not found on your sources';
  }

  @override
  String get aiDjRetry => 'Retry';

  @override
  String get aiDjOpenSettings => 'Set up AI service';

  @override
  String get aiDjDiscoverSubtitle =>
      'Let AI pick songs from your listening history';

  @override
  String get aiDjGenerating => 'Generating recommendations…';

  @override
  String get aiDjBatchFailed => 'Couldn\'t generate a batch';

  @override
  String get aiDjRefreshBatch => 'New batch';

  @override
  String get aiDjStatusIdle => 'Idle';

  @override
  String get aiDjTodayTitle => 'Today\'s picks';

  @override
  String get aiDjViewAll => 'View all';

  @override
  String aiDjLastUpdated(String time) {
    return 'Updated $time';
  }

  @override
  String get aiDjUpdatedJustNow => 'just now';

  @override
  String aiDjUpdatedMinutesAgo(int count) {
    return '$count min ago';
  }

  @override
  String aiDjUpdatedHoursAgo(int count) {
    return '$count h ago';
  }

  @override
  String aiDjUpdatedYesterday(String time) {
    return 'yesterday $time';
  }

  @override
  String aiDjUpdatedDate(int month, int day) {
    return '$month/$day';
  }

  @override
  String get aiDjPlayAll => 'Play all';

  @override
  String get aiDjEnqueueAll => 'Add to queue';

  @override
  String get aiDjInQueue => 'In queue';

  @override
  String get aiDjItemActions => 'Recommendation actions';

  @override
  String get aiDjReplaceItem => 'Swap this one';

  @override
  String get aiDjNotInterested => 'Not interested';

  @override
  String get aiDjFeedbackTitle => 'Feedback & memory';

  @override
  String get aiDjFeedbackLiked => 'Liked';

  @override
  String get aiDjFeedbackSkipped => 'Skipped';

  @override
  String aiDjFeedbackSummary(int round, int memory) {
    return 'This round $round · long-term $memory';
  }

  @override
  String get aiDjFeedbackEmpty => 'No feedback yet';

  @override
  String get aiDjUpstreamTitle => 'Data sent this time';

  @override
  String aiDjUpstreamBody(int events, int artists, int exclusions) {
    return 'Latest $events plays · $artists frequent artists · $exclusions already-heard songs excluded';
  }

  @override
  String get aiDjUpstreamHint =>
      'Only the stats above plus song and artist names — no play links or device information.';

  @override
  String get aiDjGenerate => 'Generate';

  @override
  String get aiDjEmptyList => 'No recommendations yet';

  @override
  String get aiDjEmptyListHint =>
      'Generate today\'s picks — playable any time.';

  @override
  String get aiDjEnqueueEmpty => 'Everything here is already queued';

  @override
  String get aiDjPreferencesTitle => 'Recommendation preferences';

  @override
  String get aiDjPreferencesSubtitle => 'Styles, scenes and what gets sent';

  @override
  String aiDjBatchSize(int count) {
    return '$count per batch';
  }

  @override
  String get aiDjBatchSizeTitle => 'Batch size';

  @override
  String get aiDjFeedBatch => 'Add a batch to the queue';

  @override
  String get aiDjSectionsNone => 'Preferences only';

  @override
  String get aiDjFeedDone => 'Batch added to the queue';

  @override
  String get aiDjUnresolvedRetried => 'Searched again';

  @override
  String get aiDjHistoryTitle => 'Recommendation history';

  @override
  String aiDjHistoryEntry(int count) {
    return 'History ($count)';
  }

  @override
  String get aiDjHistoryEmpty => 'No batch history yet';

  @override
  String get aiDjHistoryEmptyHint => 'Every generated batch is kept here.';

  @override
  String get aiDjHistoryPlay => 'Play this batch';

  @override
  String get aiDjHistoryEnqueue => 'Add to queue';

  @override
  String get aiDjHistorySetActive => 'Set as current';

  @override
  String get aiDjHistoryDelete => 'Delete this batch';

  @override
  String get aiDjHistoryActive => 'Current';

  @override
  String get aiDjHistoryClear => 'Clear history';

  @override
  String get aiDjHistoryClearTitle => 'Clear recommendation history?';

  @override
  String get aiDjHistoryClearBody =>
      'Only history records are removed; the playing queue is not affected. The current batch is kept.';

  @override
  String get aiDjHistoryCleared => 'Recommendation history cleared';

  @override
  String get aiDjHistoryExpand => 'View tracks';

  @override
  String get aiDjHistoryCollapse => 'Hide tracks';

  @override
  String aiDjHistoryItems(int count) {
    return '$count tracks';
  }

  @override
  String aiDjHistoryUnresolved(int count) {
    return '$count not found';
  }

  @override
  String aiDjHistorySource(String origin) {
    return 'From $origin';
  }

  @override
  String get aiDjOriginRefresh => 'a refresh';

  @override
  String get aiDjOriginAutoFeed => 'auto-feed';

  @override
  String get aiDjOriginManualFeed => 'a manual top-up';

  @override
  String get aiDjHistoryLoadFailed =>
      'This batch is damaged and cannot be opened';

  @override
  String get aiDjMoreLikeThis => 'More like this';

  @override
  String get aiDjRetryUnresolved => 'Search again';

  @override
  String get aiDjTransparencyTitle => 'What gets sent to AI';

  @override
  String get aiDjViewPrompt => 'View exact prompt';

  @override
  String get aiDjSystemPrompt => 'System prompt';

  @override
  String get aiDjUserPrompt => 'User prompt';

  @override
  String get aiDjCopyPrompt => 'Copy';

  @override
  String get aiDjPromptCopied => 'Copied';

  @override
  String get aiDjPromptTabPreview => 'This batch';

  @override
  String get aiDjPromptTabLastSent => 'Last sent';

  @override
  String get aiDjPromptTabLastRaw => 'Last reply';

  @override
  String get aiDjPromptUnavailable => 'Preview isn\'t available right now';

  @override
  String get aiDjLastSentPrompt => 'Last prompt sent';

  @override
  String get aiDjLastRawResponse => 'Last AI response';

  @override
  String get aiDjNoLastPrompt => 'Nothing sent yet';

  @override
  String get aiDjNoLastResponse => 'No response yet';

  @override
  String get aiDjPromptPrivacyHint =>
      'No play links, device information or API key.';

  @override
  String aiDjSendSummary(String sections) {
    return 'Sending: $sections';
  }

  @override
  String get aiDjAutoFeedTitle => 'Auto-fill near the end of the queue';

  @override
  String get aiDjAutoFeedSubtitle =>
      'Adds a batch automatically with 5 tracks left, without interrupting playback';

  @override
  String get aiDjAutoFeedFailed => 'Auto-fill failed; it will retry later';

  @override
  String aiDjAutoFeedHalted(int count) {
    return 'Auto-fill paused after $count failures in a row';
  }

  @override
  String get aiDjAutoFeedResume => 'Resume auto-fill';

  @override
  String get aiDjGenerationStatus => 'Generating recommendations';

  @override
  String get aiDjPhaseProfile => 'Reading your taste';

  @override
  String get aiDjPhaseModel => 'AI is picking songs';

  @override
  String aiDjPhaseResolving(int done, int total) {
    return 'Finding songs $done/$total';
  }

  @override
  String get aiDjCancelGeneration => 'Stop';

  @override
  String get aiDjReplacing => 'Swapping…';

  @override
  String get aiDjPrefsGenerationGroup => 'Generation';

  @override
  String get aiDjPrefsStylesGroup => 'Styles';

  @override
  String get aiDjPrefsScenesGroup => 'Scenes';

  @override
  String get aiDjPrefsLanguagesGroup => 'Languages';

  @override
  String get aiDjPrefsEraGroup => 'Era';

  @override
  String get aiDjPrefsExtraGroup => 'Extra request';

  @override
  String get aiDjPrefsExtraHint =>
      'Up to 120 characters, sent to AI with your request';

  @override
  String get aiDjPrefsOnlyUnheardTitle => 'Only unheard tracks';

  @override
  String get aiDjPrefsOnlyUnheardSubtitle =>
      'Skip tracks you have already played';

  @override
  String get aiDjPrefsExplorationTitle => 'Exploration';

  @override
  String get aiDjExplorationSafe => 'Safe';

  @override
  String get aiDjExplorationBalanced => 'Balanced';

  @override
  String get aiDjExplorationSurprise => 'Surprise';

  @override
  String get aiDjStylePop => 'Pop';

  @override
  String get aiDjStyleRock => 'Rock';

  @override
  String get aiDjStyleElectronic => 'Electronic';

  @override
  String get aiDjStyleFolk => 'Folk';

  @override
  String get aiDjStyleRap => 'Rap';

  @override
  String get aiDjStyleRnb => 'R&B';

  @override
  String get aiDjStyleJazz => 'Jazz';

  @override
  String get aiDjStyleClassical => 'Classical';

  @override
  String get aiDjStyleMetal => 'Metal';

  @override
  String get aiDjStyleAcg => 'ACG';

  @override
  String get aiDjStyleInstrumental => 'Instrumental';

  @override
  String get aiDjStyleChineseStyle => 'Chinese style';

  @override
  String get aiDjSceneCommute => 'Commute';

  @override
  String get aiDjSceneFocus => 'Focus';

  @override
  String get aiDjSceneRelax => 'Relax';

  @override
  String get aiDjSceneWorkout => 'Workout';

  @override
  String get aiDjSceneSleep => 'Sleep';

  @override
  String get aiDjSceneWeekend => 'Weekend';

  @override
  String get aiDjLanguageMandarin => 'Mandarin';

  @override
  String get aiDjLanguageCantonese => 'Cantonese';

  @override
  String get aiDjLanguageEnglish => 'English';

  @override
  String get aiDjLanguageJapanese => 'Japanese';

  @override
  String get aiDjLanguageKorean => 'Korean';

  @override
  String get aiDjLanguageInstrumental => 'Instrumental';

  @override
  String get aiDjEraAny => 'Any';

  @override
  String get aiDjEraRecent3 => 'Last 3 years';

  @override
  String get aiDjEra2010s => '2010s';

  @override
  String get aiDjEra2000s => '2000s';

  @override
  String get aiDjEraBefore90 => 'Before the 90s';

  @override
  String get aiDjPrefsReset => 'Restore defaults';

  @override
  String get aiDjPrefsResetTitle => 'Restore default preferences?';

  @override
  String get aiDjPrefsResetBody =>
      'Styles, scenes and sending scope return to defaults; saved recommendations are not affected.';

  @override
  String get aiDjPrefsResetDone => 'Default preferences restored';

  @override
  String get aiDjPrefsDataScope => 'What gets sent';

  @override
  String aiDjScopeSentCount(int count) {
    return '$count categories sent';
  }

  @override
  String get aiDjScopeSheetHint =>
      'These are sent to the AI service to avoid repeat recommendations.';

  @override
  String get aiDjScopeSummary => 'Listening summary';

  @override
  String get aiDjScopeTopArtists => 'Frequent artists';

  @override
  String get aiDjScopeTopTracks => 'Frequent tracks';

  @override
  String get aiDjScopeTimeAndSource => 'Listening hours';

  @override
  String get aiDjScopeRecentEvents => 'Recent plays';

  @override
  String get aiDjScopeListenedExclusions => 'Already heard';

  @override
  String get aiDjScopeFavorites => 'Favorite tracks';

  @override
  String get aiDjScopePlaylists => 'Your playlists';

  @override
  String get aiDjScopeFavoritesConfirm =>
      'This sends the titles and artists of up to 100 favorite tracks to the AI service so they are not recommended again.';

  @override
  String get aiDjScopePlaylistsConfirm =>
      'This sends the names, titles and artists of up to 10 of your playlists to the AI service so they are not recommended again.';

  @override
  String get aiDjSeedsTitle => 'More like these';

  @override
  String get aiDjSeedsHint => 'Cleared after the next successful batch';

  @override
  String get aiDjClearMemory => 'Clear AI memory';

  @override
  String get aiDjClearMemoryTitle => 'Clear AI memory?';

  @override
  String get aiDjClearMemoryBody =>
      'This deletes long-term “not interested”, “liked” and “more like these” entries. This round\'s feedback is cleared too.';

  @override
  String get aiDjMemoryCleared => 'AI memory cleared';

  @override
  String get aiDjFeedbackMemory => 'Long-term memory';

  @override
  String get aiDjFeedbackThisRound => 'This round';

  @override
  String aiDjSeedLabel(String label) {
    return 'More like · $label';
  }

  @override
  String get settingsSyncTitle => 'Cross-device sync';

  @override
  String get settingsSyncItemSubtitle =>
      'Playlists, sources, settings and keys';

  @override
  String get syncLocalSection => 'This device';

  @override
  String get syncLocalSectionHint =>
      'Other devices need this information to reach this device; these addresses are also used for nearby pairing.';

  @override
  String get syncDeviceNameTitle => 'Device name';

  @override
  String get syncPassphraseTitle => 'Sync passphrase';

  @override
  String get syncPassphraseNotSet => 'Not set';

  @override
  String get syncPassphraseTrustHint =>
      'Any device that knows the passphrase can read and write all synced data; reset it if leaked.';

  @override
  String get syncPassphraseDeviceLocalHint =>
      'The sync passphrase stays on this device and is never uploaded.';

  @override
  String get syncPassphraseCopy => 'Copy passphrase';

  @override
  String get syncPassphraseReset => 'Reset passphrase';

  @override
  String get syncPassphraseResetConfirm =>
      'All devices must re-enter the new passphrase. Continue?';

  @override
  String get syncPassphraseInvalid =>
      'Invalid passphrase (at least 16 characters)';

  @override
  String get syncSave => 'Save';

  @override
  String get syncNever => 'Never synced';

  @override
  String syncStatusSyncedPeers(int count) {
    return 'Synced with $count devices';
  }

  @override
  String get syncRelativeJustNow => 'just now';

  @override
  String syncRelativeMinutes(int count) {
    return '$count min ago';
  }

  @override
  String syncRelativeHours(int count) {
    return '$count h ago';
  }

  @override
  String syncRelativeDays(int count) {
    return '$count d ago';
  }

  @override
  String get syncOutcomeOk => 'Synced';

  @override
  String get syncOutcomeNoChanges => 'No changes';

  @override
  String get syncOutcomeNoPeers => 'No other device found';

  @override
  String get syncOutcomePartial => 'Partly failed';

  @override
  String get syncOutcomeFailed => 'Sync failed';

  @override
  String get syncTriggerStartup => 'startup';

  @override
  String get syncTriggerDebounce => 'data changed';

  @override
  String get syncTriggerTimer => 'scheduled';

  @override
  String get syncTriggerIncoming => 'sent by another device';

  @override
  String get syncTriggerResume => 'resumed';

  @override
  String get syncTriggerPause => 'before background';

  @override
  String get syncTriggerNetwork => 'network changed';

  @override
  String get syncTriggerDiscovery => 'device found';

  @override
  String get syncTriggerCheck => 'opened sync page';

  @override
  String get syncTriggerManual => 'manual';

  @override
  String get syncActivitySection => 'Activity';

  @override
  String get syncActivityTitle => 'Last 24 hours';

  @override
  String syncActivityRounds(int rounds, int effective, String bytes) {
    return '$rounds syncs · $effective with updates · $bytes transferred';
  }

  @override
  String syncActivityEnvironment(
    String level,
    String network,
    String powerSave,
  ) {
    return '$level · $network · $powerSave';
  }

  @override
  String get syncLevelActive => 'active';

  @override
  String get syncLevelIdle => 'idle';

  @override
  String get syncLevelBackground => 'background';

  @override
  String get syncLevelPowerSave => 'power save';

  @override
  String get syncLevelUnknown => 'not running';

  @override
  String get syncNetworkCellular => 'cellular';

  @override
  String get syncNetworkOther => 'Wi-Fi / other';

  @override
  String get syncPowerSaveOn => 'power save on';

  @override
  String get syncPowerSaveOff => 'power save off';

  @override
  String get syncCellularSection => 'Cellular';

  @override
  String get syncCellularPauseTitle => 'Pause automatic sync on cellular';

  @override
  String get syncCellularPauseSubtitle =>
      'When off, mobile data syncs only small items (settings, playlists); stats and history wait for Wi-Fi';

  @override
  String syncAppliedItems(int applied) {
    return '$applied updated';
  }

  @override
  String syncPeerCount(int count) {
    return '$count devices';
  }

  @override
  String syncFailedCount(int count) {
    return '$count failures';
  }

  @override
  String syncBytes(String inbound, String outbound) {
    return '↓$inbound ↑$outbound';
  }

  @override
  String get syncRetry => 'Retry';

  @override
  String get syncContentSection => 'What to sync';

  @override
  String get syncContentAllOn => 'All categories';

  @override
  String syncContentOffCount(int count) {
    return '$count turned off';
  }

  @override
  String get syncCategoryPlaylists => 'Playlists & favorites';

  @override
  String get syncCategorySources => 'Sources (scripts & config)';

  @override
  String get syncCategorySettings => 'App settings';

  @override
  String get syncCategoryCovers => 'Custom covers';

  @override
  String get syncCategoryAiDj => 'AI recommendations';

  @override
  String get syncCategoryStatistics => 'Play statistics';

  @override
  String get syncCategoryHistory => 'Play history';

  @override
  String get syncCategorySession => 'Last playback state';

  @override
  String get syncCategoryCredentials => 'AI radio and keys';

  @override
  String get syncTransportSection => 'Connection method';

  @override
  String get syncTransportAllOffHint =>
      'Sync does not run while both methods are off; turn one on to start.';

  @override
  String get syncLanTitle => 'LAN direct';

  @override
  String get syncWebdavTitle => 'WebDAV / cloud';

  @override
  String get syncWebdavConfigTitle => 'WebDAV settings';

  @override
  String get syncWebdavServer => 'Server URL';

  @override
  String get syncWebdavUsername => 'Username';

  @override
  String get syncWebdavPassword => 'Password';

  @override
  String get syncWebdavRemoteDir => 'Cloud folder';

  @override
  String get syncWebdavNotConfigured => 'Not configured';

  @override
  String get syncTransportRunning => 'running';

  @override
  String get syncTransportStopped => 'stopped';

  @override
  String get syncTransportDisabled => 'turned off';

  @override
  String get syncTransportNotConfigured => 'not configured';

  @override
  String get syncTransportStartFailed => 'failed to start';

  @override
  String get syncLogTitle => 'Sync log';

  @override
  String get syncLogSection => 'Sync log';

  @override
  String get syncLogEmpty => 'No records yet';

  @override
  String syncLogFailed(String error) {
    return 'Failed: $error';
  }

  @override
  String get syncAdvancedTitle => 'Advanced';

  @override
  String get syncAdvancedSubtitle =>
      'Device name, passphrase, and network addresses';

  @override
  String get syncPeersSection => 'Devices';

  @override
  String get syncPeersHint =>
      'Turn on LAN sync, then tap a device under Nearby devices to pair. If nothing appears, check LAN permission or use a manual address.';

  @override
  String get syncPeersEmptyTitle => 'No paired devices yet';

  @override
  String get syncPeersEmptySubtitle =>
      'Tap a device under Nearby devices, or add an address in Advanced settings';

  @override
  String get syncNearbySection => 'Nearby devices';

  @override
  String get syncNearbyTapToPair => 'Tap to pair';

  @override
  String get syncNearbyHasGroup =>
      'The other device is already in a sync group';

  @override
  String get syncNearbyLanOffTitle => 'LAN sync is off';

  @override
  String get syncNearbyLanOffHint =>
      'Turn on LAN sync above and nearby devices will appear here.';

  @override
  String get syncNearbySearching => 'Looking for nearby devices…';

  @override
  String get syncNearbySearchHint =>
      'Make sure the other device has Molia open and LAN sync on';

  @override
  String get syncNearbyRescan => 'Search again';

  @override
  String get syncNearbyEmptyTitle => 'No devices found';

  @override
  String get syncNearbyEmptyHint =>
      'Ask the other device to open Molia and turn on LAN sync';

  @override
  String get syncNearbyPermissionTitle => 'LAN access needed';

  @override
  String get syncNearbyPermissionHint =>
      'Grant LAN access above first, then search again.';

  @override
  String get syncNearbyTransportDownTitle => 'LAN sync isn\'t running';

  @override
  String get syncNearbyTransportDownHint => 'Check the reason, then try again.';

  @override
  String get syncNearbyOpenLogHint => 'See the latest failure reason';

  @override
  String get syncNearbyCellularTitle => 'On mobile data';

  @override
  String get syncNearbyCellularHint =>
      'Nearby search needs Wi-Fi. Switch and try again.';

  @override
  String get syncNearbyPowerSaveTitle => 'Power saver is on';

  @override
  String get syncNearbyPowerSaveHint =>
      'Nearby search is paused. Turn off power saver and try again.';

  @override
  String get syncNearbyDiscoveryUnavailableTitle =>
      'Auto-discovery unavailable';

  @override
  String get syncNearbyDiscoveryUnavailableHint =>
      'Add a manual address or use WebDAV.';

  @override
  String get syncNearbyFooter =>
      'Only accept devices you know. Accepting lets the other device read all synced data (including keys). If nothing appears, add an address in Advanced settings.';

  @override
  String syncNearbyPairTitle(String name) {
    return 'Pair with “$name”';
  }

  @override
  String get syncNearbyContacting => 'Contacting the other device…';

  @override
  String get syncNearbyCodeLabel => 'Confirmation code';

  @override
  String get syncNearbyCheckCode =>
      'Check that the other device shows the same numbers';

  @override
  String get syncNearbyWaiting => 'Waiting for the other device to accept…';

  @override
  String get syncNearbyJoined => 'Joined the sync group';

  @override
  String get syncNearbySameGroup => 'Already in the same sync group';

  @override
  String get syncNearbyResultRejected =>
      'The other device rejected the request. You can try again later.';

  @override
  String get syncNearbyResultExpired =>
      'The pairing request expired. Tap the device to try again.';

  @override
  String get syncNearbyResultConflict =>
      'The devices are in different sync groups. Reset one device’s passphrase and try again.';

  @override
  String get syncNearbyResultUnreachable =>
      'Couldn’t reach the device. Make sure both devices are on the same network; keep Molia open in the foreground on the other device and confirm LAN access is granted.';

  @override
  String get syncNearbyResultBusy =>
      'The other device is handling another request. Try again shortly.';

  @override
  String get syncNearbyResultUnsupported =>
      'This device doesn’t support one-tap pairing yet. Update Molia and try again.';

  @override
  String get syncNearbyResultUnavailable =>
      'Pairing is unavailable. Keep Molia open in the foreground on the other device and confirm LAN access is granted, then try again.';

  @override
  String get syncNearbyResultCancelled =>
      'Pairing cancelled. Tap the device to try again.';

  @override
  String syncNearbyIncomingJoinTitle(String name) {
    return '“$name” wants to join your sync group';
  }

  @override
  String syncNearbyIncomingInviteTitle(String name) {
    return '“$name” invited you to join their sync group';
  }

  @override
  String get syncNearbyIncomingJoinWarning =>
      'If you accept, the other device can read all synced data (including scripts and keys). Only accept devices you know.';

  @override
  String get syncNearbyIncomingInviteWarning =>
      'Accepting joins their sync group and switches this device to their passphrase. The other device can then read all synced data (including scripts and keys).';

  @override
  String get syncNearbyAccept => 'Accept';

  @override
  String get syncNearbyReject => 'Reject';

  @override
  String get syncNearbyIncomingRejected => 'Pairing request rejected';

  @override
  String get syncNearbyIncomingExpired => 'The pairing request expired';

  @override
  String get syncNearbyIncomingFailed =>
      'Pairing didn’t finish. Ask the other device to try again.';

  @override
  String get syncNearbyIncomingNotCompleted =>
      'Accepted, but the other device hasn’t finished pairing. If it doesn’t join, ask it to try again.';

  @override
  String get syncNearbyManualProbeSent =>
      'Looking for this device; tap it under Nearby devices to pair';

  @override
  String syncPeerThisDevice(String id) {
    return 'This device · $id';
  }

  @override
  String get syncPeerThisDeviceTitle => 'This device ID';

  @override
  String get syncPeerNever => 'Not connected yet';

  @override
  String get syncSyncing => 'Syncing…';

  @override
  String syncPeerConnectedSince(String time) {
    return 'Connected · last synced $time';
  }

  @override
  String syncPeerDisconnectedSince(String time) {
    return 'Not connected · last synced $time';
  }

  @override
  String syncPeerCloudSyncedSince(String time) {
    return 'Synced to cloud · last synced $time';
  }

  @override
  String syncPeerCloudNotSyncedSince(String time) {
    return 'Not synced to cloud · last synced $time';
  }

  @override
  String syncPeerLastSuccess(String time) {
    return 'Last synced $time';
  }

  @override
  String syncPeerLastAttempt(String time) {
    return 'Last attempt $time';
  }

  @override
  String syncPeerLostSince(String time) {
    return 'Lost · last synced $time';
  }

  @override
  String get syncPeerNameSeparator => ', ';

  @override
  String get syncRoundNoConnectedPeers => 'No devices connected this round';

  @override
  String get syncRoundNoRecords => 'No connection records yet';

  @override
  String get syncRecheckConnections => 'Check connections again';

  @override
  String get syncRecheckConnectionsHint => 'Automatic sync continues';

  @override
  String syncRoundSynced(String names) {
    return 'Synced this round: $names';
  }

  @override
  String syncRoundSyncedMore(String names, int count) {
    return 'Synced this round: $names and $count more';
  }

  @override
  String syncPeerBehind(int count) {
    return '$count pending';
  }

  @override
  String syncPeerBehindBytes(int count, String size) {
    return '$count pending (~$size)';
  }

  @override
  String syncPeerClockSkew(int minutes) {
    return 'device time differs by $minutes min';
  }

  @override
  String syncPeerLastError(String error) {
    return 'Last error: $error';
  }

  @override
  String get syncTransportPermissionDenied => 'LAN permission missing';

  @override
  String get syncLanPermissionTitle => 'Grant LAN permission';

  @override
  String get syncLanPermissionSubtitle =>
      'Android 17+ needs the nearby-devices permission to reach other devices';

  @override
  String get syncLanPermissionDenied =>
      'Permission not granted: LAN sync is unavailable (manual addresses cannot work around it). Switch to WebDAV instead.';

  @override
  String get syncLanPermissionNeeded => 'LAN permission required';

  @override
  String get syncLanPermissionGrant => 'Grant';

  @override
  String get syncOpenSystemSettings => 'Open settings';

  @override
  String get syncPeerHostLabel => 'Address';

  @override
  String get syncPeerHostHint => 'e.g. 192.168.1.23 or 2409:8a55::5';

  @override
  String get syncPeerNameLabel => 'Name (optional)';

  @override
  String get syncPeerHostInvalid => 'Address cannot be empty';

  @override
  String get syncPeerDelete => 'Remove device';

  @override
  String get syncPeerDeleteConfirm =>
      'Removes it from this device only; it does not revoke sync access. If it still has the sync passphrase and is online, it will appear again. To stop syncing with it, change the sync passphrase.';

  @override
  String get syncPeerRemoved => 'Removed from this device';

  @override
  String get syncPeerManual => 'added manually';

  @override
  String get syncPeerLost => 'Lost';

  @override
  String get syncPeerLostHint =>
      'This device has not connected for over 180 days (it may have been reinstalled or retired). You can remove it from this device, or clean up its cloud sync files; local data is unaffected.';

  @override
  String get syncPeerCleanupRemote => 'Clean up cloud files';

  @override
  String get syncPeerCleanupRemoteHint =>
      'Delete this device’s sync files on WebDAV';

  @override
  String get syncPeerCleanupRemoteConfirm =>
      'Deletes this device’s sync files on WebDAV; local data is unaffected. Files are written again when the device comes back online. LAN connections have no cloud files.';

  @override
  String get syncPeerCleanupRemoteDone => 'Cloud files cleaned up';

  @override
  String get syncPeerCleanupRemoteNone => 'No cloud files to clean up';

  @override
  String syncPeerCleanupRemoteFailed(Object error) {
    return 'Cleanup failed: $error';
  }

  @override
  String get syncPeerNotContacted =>
      'Not connected yet — it retries automatically when the device is online';

  @override
  String syncPeerCandidatesTitle(int count) {
    return '$count available addresses';
  }

  @override
  String get syncPeerCandidatesSubtitle =>
      'not connected yet · tap to view or remove';

  @override
  String get syncLocalAddressCopied => 'Address copied';

  @override
  String get syncLocalAddressesEmptyTitle => 'No available network address';

  @override
  String get syncLocalAddressesHint =>
      'These addresses are used by other devices to reach this one.';

  @override
  String get syncLocalAddressesEmpty =>
      'No usable LAN address found; check the network connection.';

  @override
  String get syncLocalProbePort => 'Discovery port';

  @override
  String get syncLocalProbePortUnavailable =>
      'Unavailable; add a device address manually';

  @override
  String syncLocalProbePortPerFamily(String v4, String v6) {
    return '$v4 (IPv4) / $v6 (IPv6)';
  }

  @override
  String get syncLocalHttpPort => 'Connection port';

  @override
  String get syncLocalHttpPortUnavailable => 'Not started yet';

  @override
  String syncPeerDeviceId(String id) {
    return 'Device $id';
  }

  @override
  String get syncDeviceNameDialogTitle => 'Device name';

  @override
  String get syncRenameHint => 'Shown on other devices';

  @override
  String get syncDeviceNameEmpty => 'Name cannot be empty';

  @override
  String get syncCategorySubtitle =>
      'When off, this device neither uploads nor receives this data';

  @override
  String get syncIssueDialogTitle => 'Sync issue';

  @override
  String get syncIssueUnknown =>
      'Unknown reason — retry first; if it keeps failing, check the sync log';

  @override
  String get syncIssueNotConfigured => 'Sync isn\'t set up yet';

  @override
  String get syncIssueStartFailed => 'Sync couldn\'t start';

  @override
  String get syncIssuePermissionDenied =>
      'LAN permission missing (Android 17+ needs the nearby-devices permission)';

  @override
  String get syncIssueNoPassphrase => 'No sync passphrase set';

  @override
  String get syncIssueAllPeersUnreachable => 'No device can be reached';

  @override
  String get syncIssuePullFailed => 'Failed to read sync data';

  @override
  String get syncIssuePushFailed => 'Failed to upload local changes';

  @override
  String syncIssueApplyFailed(int count) {
    return 'Failed to receive sync data $count time(s)';
  }

  @override
  String syncIssuePeerReadFailed(String peer) {
    return '$peer: failed to read sync data';
  }

  @override
  String syncIssuePeerDecryptFailed(String peer) {
    return '$peer: passphrase mismatch or corrupted data';
  }

  @override
  String syncIssuePeerPushFailed(String peer) {
    return '$peer: upload failed';
  }

  @override
  String get syncIssueBroadcastUnavailable =>
      'Auto-discovery failed. Add the device address manually.';

  @override
  String get syncIssueProbePortUnavailable =>
      'Auto-discovery unavailable; add a device address manually';

  @override
  String get syncIssueDiscoverySilent =>
      'No other device found. Make sure Molia is open and LAN sync is on for the other device.';

  @override
  String get syncIssueWebdavDirFailed => 'WebDAV folder unavailable';

  @override
  String get syncIssueWebdavListFailed => 'Failed to read the WebDAV folder';

  @override
  String syncIssueWebdavReadFailed(String peer) {
    return '$peer: failed to read sync data';
  }

  @override
  String syncIssueWebdavDecryptFailed(String peer) {
    return '$peer: passphrase mismatch or corrupted data';
  }

  @override
  String get syncIssueWebdavUploadFailed =>
      'Failed to upload sync data to WebDAV';

  @override
  String syncIssueDeleteRemoteFailed(String peer) {
    return 'Failed to clean up cloud files for $peer';
  }

  @override
  String get syncIssueInternal => 'Sync error';

  @override
  String get syncActionGrantPermission => 'Grant permission';

  @override
  String get syncActionConfigure => 'Configure';

  @override
  String get syncActionConfigurePassphrase => 'Set passphrase';

  @override
  String get syncActionAddManualPeer => 'Add manual address';

  @override
  String get syncActionUseWebdav => 'Use WebDAV';

  @override
  String get syncWebdavEnabled => 'WebDAV enabled';

  @override
  String get syncConfigureOnSettingsPage =>
      'Set the passphrase on the sync settings page';

  @override
  String get syncPeerUnknown => 'Unknown device';

  @override
  String get syncPeerDeviceIdCopied => 'Full device ID copied';

  @override
  String get syncPeerHostFormatInvalid =>
      'Invalid address (use an IP or hostname, without a port)';

  @override
  String get syncPeerPortInvalid => 'Port must be 1–65535';

  @override
  String get syncPeerAdded => 'Device added';

  @override
  String get syncPeerUpdated => 'Device updated';

  @override
  String get syncPeerUnreachable =>
      'Not connected: make sure the device is online on the same network, or update its address';

  @override
  String get syncPeerProbePortLabel => 'Discovery port';

  @override
  String syncPeerProbePortHint(int port) {
    return 'Default $port';
  }

  @override
  String get syncPeerAlreadyAdded =>
      'Already in the list — name and port updated';

  @override
  String get syncManualConnect => 'Connect manually';

  @override
  String get syncManualConnectSubtitle =>
      'Enter the device address manually when auto-discovery fails';

  @override
  String get syncManualConnectHint =>
      'Enter an address here when auto-discovery fails. Unpaired devices appear under Nearby devices and pair with one tap.';

  @override
  String get syncNetworkAddresses => 'Network addresses';

  @override
  String syncNetworkAddressesCount(int count) {
    return '$count available';
  }

  @override
  String syncPeerAddressCount(int count) {
    return '$count addresses';
  }

  @override
  String get syncPeerAddressEdit => 'Update address';

  @override
  String get syncPeerAddressDelete => 'Remove address';

  @override
  String get syncPeerAddressDeleteConfirm =>
      'Removes this address from the list; a connected device is unaffected.';

  @override
  String get syncPeerAddressUpdated => 'Address updated';

  @override
  String get syncPeerAddressRemoved => 'Removed from the address list';

  @override
  String get syncPeerContactQueued => 'Device added — it will connect shortly';

  @override
  String syncPeerAddedOffline(String name) {
    return '$name added — not reachable yet, it will retry';
  }

  @override
  String syncPeerConnected(String name) {
    return 'Connected to $name';
  }

  @override
  String get syncPeerContacting => 'Connecting…';

  @override
  String get syncLanPermissionPermanentSubtitle =>
      'Permission permanently denied — enable nearby-devices in system settings';

  @override
  String get syncLogHint =>
      'Results of recent sync rounds; tap a failed row for the reason and next steps';

  @override
  String get settingsUpdateTitle => 'About & updates';

  @override
  String settingsUpdateSubtitle(String version) {
    return 'Current version $version';
  }

  @override
  String settingsUpdateAvailable(String version) {
    return 'Update available: $version';
  }

  @override
  String get updateSettingsSection => 'Updates';

  @override
  String get updateChannelTitle => 'Update channel';

  @override
  String get updateChannelSubtitle =>
      'Stable gets releases only; Beta is early access';

  @override
  String get updateChannelStable => 'Stable';

  @override
  String get updateChannelBeta => 'Beta';

  @override
  String get updateCheckOnStartupTitle => 'Check at startup';

  @override
  String get updateCheckOnStartupSubtitle =>
      'Check for app updates every time Molia starts';

  @override
  String get updateCheckDailyTitle => 'Check daily';

  @override
  String get updateCheckDailySubtitle =>
      'Check for app updates at most once a day while Molia is running';

  @override
  String get updateAvailableTitle => 'Updates available';

  @override
  String updateAvailableAppLine(String version) {
    return 'Molia $version is ready to update';
  }

  @override
  String get updateAvailableSourcesTitle => 'Source updates';

  @override
  String updateAvailableSourceLine(String name, String current, String latest) {
    return '$name: $current → $latest';
  }

  @override
  String get updateAvailableLater => 'Later';

  @override
  String get updateAvailableAppAction => 'App update';

  @override
  String get updateAvailableSourcesAction => 'Source updates';

  @override
  String get updateCheckTitle => 'Check for updates';

  @override
  String get updateStatusIdle => 'Not checked yet';

  @override
  String get updateStatusChecking => 'Checking…';

  @override
  String get updateStatusUpToDate => 'Up to date';

  @override
  String updateStatusAvailable(String version) {
    return 'New version $version available';
  }

  @override
  String get updateStatusDownloading => 'Downloading…';

  @override
  String get updateStatusDownloaded => 'Ready to install';

  @override
  String get updateStatusInstalling => 'Installing…';

  @override
  String updateLastChecked(String time) {
    return 'Last checked $time';
  }

  @override
  String get updateReleaseSection => 'New version';

  @override
  String updateReleaseTitle(String version) {
    return 'Molia $version';
  }

  @override
  String updateReleaseDate(String date) {
    return 'Released $date';
  }

  @override
  String get updateReleaseDateUnknown => 'Release date unknown';

  @override
  String get updatePackageSizeTitle => 'Package size';

  @override
  String get updateCancelDownload => 'Cancel';

  @override
  String get updateInstallingHint =>
      'Handed to the installer — follow the system prompts.';

  @override
  String get updateIosHint =>
      'iOS updates come from the App Store; in-app install is not available.';

  @override
  String get updateMacosHint =>
      'Download macOS builds from the release page; in-app updates are not available.';

  @override
  String get updateGrantInstallPermission => 'Grant permission';

  @override
  String get updateInstallNow => 'Install now';

  @override
  String updateInstallSucceeded(String version) {
    return 'Updated to $version';
  }

  @override
  String get updateInstallIncomplete => 'Last update didn\'t finish';

  @override
  String get updateInstallIncompleteHint =>
      'Check for updates again, or download the installer manually';

  @override
  String get updateDownloadAndInstall => 'Download and install';

  @override
  String get updateOpenDownloadPage => 'Open download page';

  @override
  String get updateAdvancedSection => 'Advanced';

  @override
  String get updateManifestOverrideTitle => 'Update information URL';

  @override
  String get updateManifestOverrideDefault =>
      'Default (official GitHub release)';

  @override
  String get updateManifestOverrideHint =>
      'Leave empty to use the official URL';

  @override
  String get updateDownloadPrefixTitle => 'Download mirror prefix';

  @override
  String get updateDownloadPrefixDefault => 'Default (GitHub direct)';

  @override
  String get updateDownloadPrefixHint =>
      'e.g. https://gh-proxy.com/ (verify unofficial mirrors yourself)';

  @override
  String get updateAboutSection => 'About';

  @override
  String get updateCurrentVersion => 'Current version';

  @override
  String get updatePlatformTitle => 'Platform';

  @override
  String get updateGithubTitle => 'GitHub repository';

  @override
  String get updateErrorNetwork => 'Network error — update check failed';

  @override
  String get updateErrorManifest => 'Invalid update information';

  @override
  String get updateErrorUnsupported =>
      'In-app updates are not supported on this platform';

  @override
  String get updateErrorChecksum =>
      'The downloaded update is incomplete; it was deleted. Try again.';

  @override
  String get updateErrorPermission =>
      'Allow \"Install unknown apps\" to install updates';

  @override
  String get updateErrorNotWritable =>
      'Install directory is read-only; download and replace manually';

  @override
  String get updateErrorInstall => 'Install failed';

  @override
  String updateDownloadProgress(
    String percent,
    String receivedMb,
    String speedMb,
  ) {
    return 'Downloaded $percent% ($receivedMb MB, $speedMb MB/s)';
  }

  @override
  String get trackInfoTabTitle => 'Details';

  @override
  String get trackInfoEmpty => 'Nothing playing';

  @override
  String get trackInfoQuality => 'Playing quality';

  @override
  String get trackInfoQualityAvailable => 'Available qualities';

  @override
  String get trackInfoQualityUnknown => 'Unknown';

  @override
  String get trackInfoChannel => 'Channel';

  @override
  String get trackInfoChannelUnknown => 'Unknown channel';

  @override
  String get trackInfoAlbum => 'Album';

  @override
  String get trackInfoArtist => 'Artist';

  @override
  String get trackInfoDuration => 'Duration';

  @override
  String get trackInfoTrackId => 'Track ID';

  @override
  String get trackInfoIdCopied => 'Track ID copied';

  @override
  String get localDataTitle => 'Local data';

  @override
  String get trackInfoCacheResolve => 'Playback link cache';

  @override
  String get trackInfoCacheNone => 'Not cached';

  @override
  String trackInfoCacheEntries(int count) {
    return '$count entries';
  }

  @override
  String trackInfoCacheCleared(String size) {
    return 'Cleared $size';
  }

  @override
  String get trackInfoCachePlaying =>
      'Playing — audio cache can be cleared later';

  @override
  String get trackActionCommentsSubtitle => 'Hot and latest comments';

  @override
  String get trackActionSwapSubtitle =>
      'Find this track\'s audio or lyrics on another source';

  @override
  String get trackInfoSource => 'Source';

  @override
  String get trackInfoLyricsSource => 'Lyrics source';

  @override
  String get trackInfoLyricsSourceNone => 'No lyrics yet';

  @override
  String get trackInfoAlbumOpen => 'View album';

  @override
  String get trackInfoArtistOpen => 'View artist';

  @override
  String get trackInfoSourceUnknownId => 'Unknown track ID';

  @override
  String get sharePlatformPage => 'Share platform page';

  @override
  String get openPlatformPage => 'Open platform page';

  @override
  String get shareTrackFile => 'Share song file';

  @override
  String get downloadAndShare => 'Download & share';

  @override
  String get platformPageUnavailable => 'This source has no platform page';

  @override
  String get shareDownloading => 'Downloading — sharing when done';

  @override
  String get localDataCacheSection => 'Cache usage';

  @override
  String get localDataStateCached => 'Cached';

  @override
  String get localDataOfflineAvailable => 'Available offline';

  @override
  String get localDataTransferToFolder => 'Save a copy to folder';

  @override
  String get localDataTransferHint => 'Cached · transfers without network';

  @override
  String get localDataAudioPlatformHint =>
      'This platform does not write a playback cache; one is added after playback';

  @override
  String get trackCacheClearAll => 'Clear all';

  @override
  String trackCacheClearConfirm(String part) {
    return 'Clear \"$part\"?';
  }

  @override
  String get trackCacheClearAllConfirm =>
      'Clear all cached data for this track?';

  @override
  String get trackCacheClearHint =>
      'Only the cache is cleared; downloads and playback are unaffected.';

  @override
  String cacheClearPart(String part) {
    return 'Clear \"$part\"?';
  }

  @override
  String get clear => 'Clear';

  @override
  String get trackCacheEmpty => 'Nothing cached for this track';

  @override
  String trackCacheAudioWriting(String size) {
    return 'Audio writing $size';
  }

  @override
  String get cacheAudioDisabled => 'Audio caching is off';

  @override
  String get downloadAudioSection => 'Audio';

  @override
  String get downloadQualityLabel => 'Quality';

  @override
  String get downloadQualityCached => 'Cached';

  @override
  String get downloadExtrasSection => 'Extras';

  @override
  String get downloadCoverPart => 'Cover';

  @override
  String get downloadPartDownload => 'Download';

  @override
  String get downloadPartRemove => 'Remove';

  @override
  String get downloadAll => 'Download all';

  @override
  String get downloadFromCache => 'Already cached — no download needed';

  @override
  String get downloadLyricsDone => 'Lyrics downloaded';

  @override
  String get downloadCoverDone => 'Cover downloaded';

  @override
  String get downloadNoArtwork => 'No cover for this track';

  @override
  String get downloadNoLyrics => 'No lyrics found';

  @override
  String get downloadSettingsTitle => 'Download settings';

  @override
  String get downloadSettingsSubtitle =>
      'Save location, file names and tag embedding';

  @override
  String get downloadSaveLocation => 'Save location';

  @override
  String get downloadSaveLocationDefault => 'Default (system Downloads)';

  @override
  String get downloadSaveLocationSharedHint => 'Used for downloads and exports';

  @override
  String get downloadSaveLocationAndroid => 'Downloads › Molia';

  @override
  String get downloadSaveLocationIos => 'Files › On My iPhone › Molia';

  @override
  String get downloadSaveLocationFixedHintAndroid =>
      'Playback copy stays in the app; a copy goes to Downloads';

  @override
  String get downloadSaveLocationFixedHintAndroidOff =>
      'Files stay in the app; enable Publish to public Downloads';

  @override
  String get downloadSaveLocationFixedHintIos =>
      'Files are available in the Files app';

  @override
  String get downloadPickDirectory => 'Choose folder';

  @override
  String get downloadFilenameTemplate => 'File name format';

  @override
  String get downloadFilenameTemplateHint =>
      'Variables: artist / title / album';

  @override
  String get downloadFilenamePreview => 'Preview';

  @override
  String get downloadReset => 'Reset to default';

  @override
  String get downloadEmbedTags => 'Embed lyrics & cover tags';

  @override
  String get downloadEmbedTagsSubtitle =>
      'Write audio tags other players can read';

  @override
  String get downloadPublishToPublicDir => 'Publish to system Downloads';

  @override
  String get downloadPublishToPublicDirSubtitle =>
      'Also save a copy to the system Downloads folder';

  @override
  String get downloadNotifications => 'Download notifications';

  @override
  String get downloadNotificationsSubtitle =>
      'Show progress in notifications; keep running in background';

  @override
  String get downloadLocationInfo => 'Download folder';

  @override
  String get downloadLocationUnsupported =>
      'Downloading is not supported on this platform';

  @override
  String get save => 'Save';

  @override
  String get lyricsEmptyState => 'No lyrics found — try another source?';

  @override
  String get lyricsDisplaySettingsAction => 'Lyrics display settings';

  @override
  String get lyricsSwapAction => 'Change source';

  @override
  String get lyricsCopyModeAction => 'Copy lyrics';

  @override
  String get lyricsCopyModeExit => 'Exit copy mode';

  @override
  String get commentsTitle => 'Comments';

  @override
  String get commentsTabHot => 'Hot';

  @override
  String commentsTabHotCount(int count) {
    return 'Hot ($count)';
  }

  @override
  String get commentsTabLatest => 'Latest';

  @override
  String commentsTabLatestCount(int count) {
    return 'Latest ($count)';
  }

  @override
  String get commentsEmpty => 'No comments yet';

  @override
  String get commentsUnsupported =>
      'Comments are not available for this channel';

  @override
  String get commentsLoadFailed => 'Failed to load comments';

  @override
  String get commentsPullToRetry => 'Pull down to retry';

  @override
  String get commentsLoadMoreFailed => 'Failed to load more comments';

  @override
  String get commentsNoMore => 'No more comments';

  @override
  String commentsIpLocation(String location) {
    return 'IP: $location';
  }

  @override
  String commentsQuotedAuthor(String name) {
    return '$name: ';
  }

  @override
  String commentsLikedCount(int count) {
    return '$count likes';
  }

  @override
  String get commentsTimeJustNow => 'Just now';

  @override
  String commentsTimeMinutesAgo(int count) {
    return '$count min ago';
  }

  @override
  String commentsTimeHoursAgo(int count) {
    return '$count h ago';
  }

  @override
  String get downloadStatusNotDownloaded => 'Not downloaded';

  @override
  String get downloadStatusDownloading => 'Downloading';

  @override
  String get downloadStatusDownloaded => 'Downloaded';

  @override
  String get downloadAction => 'Download';

  @override
  String get downloadCancel => 'Cancel download';

  @override
  String get downloadDelete => 'Delete download';

  @override
  String get downloadDeleteConfirm =>
      'Delete the download? Audio, lyrics and cover files will be removed.';

  @override
  String get downloadDeleteConfirmMixed =>
      'Delete the downloads? Audio, lyrics and cover files will be removed; imported songs are only removed from the list.';

  @override
  String get localSongsCachedRemove => 'Clear cache';

  @override
  String get localSongsCachedRemoveConfirm =>
      'Clear this song’s audio cache? Only the cache is removed; downloads and imported files are unaffected.';

  @override
  String get localSongsMixedRemoveConfirm =>
      'Remove the selected items? Downloads delete files, imported items are only removed from the list, and cached copies are cleared.';

  @override
  String get downloadShare => 'Share file';

  @override
  String downloadProgressPercent(int percent) {
    return '$percent%';
  }

  @override
  String get downloadCompleted => 'Download complete';

  @override
  String get downloadStarted => 'Added to downloads';

  @override
  String downloadFailed(String message) {
    return 'Download failed: $message';
  }

  @override
  String get downloadUnsupported =>
      'Downloads are not supported on this platform';

  @override
  String get downloadAlreadyExists => 'This track is already downloaded';

  @override
  String get downloadCancelled => 'Download cancelled';

  @override
  String get downloadDataSaverTitle => 'Data saver is active';

  @override
  String get downloadDataSaverConfirm =>
      'You are on mobile data with data saver enabled. Downloading will use mobile data. Continue?';

  @override
  String get downloadContinue => 'Continue';

  @override
  String get downloadFileMissing =>
      'The local file is missing and may have been deleted';

  @override
  String get downloadSourceLocal => 'Local download';

  @override
  String get downloadsManageTitle => 'Downloads';

  @override
  String get downloadsManageSubtitle =>
      'Task queue, batch download and file maintenance';

  @override
  String get downloadsTasksSection => 'Tasks';

  @override
  String get downloadsNoTasks => 'No download tasks';

  @override
  String get downloadsFailedSection => 'Failed';

  @override
  String get downloadsRetry => 'Retry';

  @override
  String get downloadsRetryAll => 'Retry all';

  @override
  String get downloadsRemove => 'Remove';

  @override
  String get downloadsCancelAll => 'Cancel all';

  @override
  String get downloadStatusQueued => 'Waiting';

  @override
  String downloadsQueued(int count) {
    return 'Added $count track(s) to the download queue';
  }

  @override
  String downloadsWaitingMore(int count) {
    return '$count more waiting';
  }

  @override
  String get downloadsBatchSection => 'Batch download';

  @override
  String get downloadsBatchQueue => 'Download current queue';

  @override
  String downloadsBatchQueueSubtitle(int count) {
    return '$count track(s); skips downloaded and local tracks';
  }

  @override
  String downloadsBatchDone(int done, int failed) {
    return 'Batch finished: $done succeeded, $failed failed';
  }

  @override
  String get downloadsMaintenanceSection => 'Advanced';

  @override
  String get downloadsCleanupParts => 'Remove unfinished downloads';

  @override
  String get downloadsCleanupPartsSubtitle =>
      'Remove temporary files left by interrupted downloads; finished downloads are untouched';

  @override
  String downloadsCleanupPartsDone(int count) {
    return 'Removed $count unfinished file(s)';
  }

  @override
  String get downloadsCleanupOrphans => 'Remove leftover files';

  @override
  String get downloadsCleanupOrphansSubtitle =>
      'Delete files in the download folder that no record points to';

  @override
  String downloadsCleanupOrphansConfirm(int count) {
    return '$count leftover file(s) can be removed. Only audio, lyrics and cover files are deleted; other files are kept.';
  }

  @override
  String downloadsCleanupOrphansMore(int count) {
    return '$count more file(s)';
  }

  @override
  String get downloadsCleanupOrphansNone => 'No leftover files to remove';

  @override
  String downloadsCleanupOrphansDone(int count) {
    return 'Removed $count leftover file(s)';
  }

  @override
  String get downloadsBatchPlaylist => 'Download a playlist';

  @override
  String get downloadsBatchPlaylistSubtitle =>
      'Pick a playlist and download it in batch (skips downloaded and local tracks)';

  @override
  String get downloadsPickPlaylist => 'Choose a playlist';

  @override
  String get downloadsPublishPublic => 'Copy to public Downloads folder';

  @override
  String get downloadsPublishPublicSubtitle =>
      'Copy downloads that are not in the system Downloads folder yet (Android)';

  @override
  String downloadsPublishPublicDone(int published, int failed) {
    return 'Copied $published, failed $failed';
  }

  @override
  String get downloadsNoResume =>
      'Failed downloads start over (platform links usually expire quickly).';

  @override
  String get downloadsEmpty => 'No downloaded tracks yet';

  @override
  String get downloadsNothingToAdd =>
      'Nothing to download (already local, downloaded, or in progress)';

  @override
  String get sleepTimerTitle => 'Sleep timer';

  @override
  String get sleepTimerOff => 'Off';

  @override
  String sleepTimerRemaining(String time) {
    return '$time left';
  }

  @override
  String get sleepTimerAfterTrack => 'After this track';

  @override
  String get sleepTimerWaitForTrack => 'Finish track';

  @override
  String get sleepTimerExitApp => 'Quit app';

  @override
  String get sleepTimerCancel => 'Cancel timer';

  @override
  String sleepTimerDurationMinutes(int minutes) {
    return '$minutes min';
  }

  @override
  String sleepTimerDurationHours(int hours) {
    return '$hours h';
  }

  @override
  String sleepTimerDurationHoursMinutes(int hours, int minutes) {
    return '$hours h $minutes min';
  }

  @override
  String get trayShowWindow => 'Show window';

  @override
  String get playbackMenu => 'Playback';

  @override
  String get trayPrevious => 'Previous track';

  @override
  String get trayNext => 'Next track';

  @override
  String get trayQuit => 'Quit';

  @override
  String get settingsDesktopSection => 'Desktop';

  @override
  String get settingsCloseToTray => 'Minimize to tray on close';

  @override
  String get settingsCloseToTraySubtitle =>
      'Keep playing; reopen from the tray';

  @override
  String get settingsShortcutsTitle => 'Shortcuts';

  @override
  String get settingsShortcutsSubtitle => 'In-app and global shortcuts';

  @override
  String get shortcutsInAppSection => 'In-app shortcuts';

  @override
  String get shortcutsInAppHint =>
      'Active while the window is focused; tap a shortcut to re-record it';

  @override
  String get shortcutsGlobalSection => 'Global shortcuts';

  @override
  String get shortcutsGlobalHint =>
      'Global shortcuts work even when the window is in the background; must include Ctrl / Alt / Shift';

  @override
  String get shortcutsGlobalUnsupportedKey =>
      'Global shortcuts only support letters, digits, F1–F12 and space';

  @override
  String shortcutsGlobalFailed(String detail) {
    return 'Some global shortcuts could not be enabled: $detail';
  }

  @override
  String get shortcutsGlobalLinuxHint =>
      'On Linux these are provided through the desktop portal; minimal desktops may not support it and will report a failure';

  @override
  String get shortcutsEnabledSwitch => 'Enable in-app shortcuts';

  @override
  String get shortcutsGlobalEnabledSwitch => 'Enable global shortcuts';

  @override
  String get shortcutsResetAll => 'Reset to defaults';

  @override
  String get shortcutsRecording => 'Press a new key… (Esc to cancel)';

  @override
  String shortcutsConflict(Object action) {
    return 'Already used by “$action”';
  }

  @override
  String get shortcutsGlobalNeedsModifier =>
      'Global shortcuts must include Ctrl / Alt / Shift';

  @override
  String get shortcutsSwapDialogTitle => 'Replace shortcut?';

  @override
  String shortcutsSwapDialogMessage(String action) {
    return '“$action” already uses this combination. Replacing will swap the two shortcuts.';
  }

  @override
  String get shortcutsSwapConfirm => 'Replace';

  @override
  String shortcutsSwapDone(String action) {
    return 'Swapped shortcuts with “$action”';
  }

  @override
  String get shortcutActionPlayPause => 'Play / pause';

  @override
  String get shortcutActionSeekBackward => 'Seek back 5s';

  @override
  String get shortcutActionSeekForward => 'Seek forward 5s';

  @override
  String get shortcutActionPrevious => 'Previous track';

  @override
  String get shortcutActionNext => 'Next track';

  @override
  String get shortcutActionVolumeUp => 'Volume up';

  @override
  String get shortcutActionVolumeDown => 'Volume down';

  @override
  String get shortcutActionMute => 'Mute toggle';

  @override
  String get shortcutActionSearch => 'Focus search';

  @override
  String get shortcutActionDestination1 => 'Go to page 1';

  @override
  String get shortcutActionDestination2 => 'Go to page 2';

  @override
  String get shortcutActionDestination3 => 'Go to page 3';

  @override
  String get shortcutActionCloseQueue => 'Close queue panel';

  @override
  String get shortcutActionShowWindow => 'Show main window';

  @override
  String get settingsRememberWindowBounds =>
      'Remember window position and size';

  @override
  String get settingsRememberWindowBoundsSubtitle =>
      'Reopen at the last position and size';

  @override
  String get settingsTrayLinuxHint =>
      'GNOME and similar desktops need a tray extension to show the icon; without a tray, closing the window quits the app';

  @override
  String get sourcesPlatformAccounts => 'Platform accounts';

  @override
  String get biliAccountTitle => 'Bilibili account';

  @override
  String get biliAccountTileLoggedOut =>
      'Sign in to prefer Bilibili captions as lyrics';

  @override
  String get biliLyricsLoginHintInline => 'Sign in to use Bilibili captions';

  @override
  String get biliAccountTileLoggedIn =>
      'Signed in · Bilibili captions are preferred for lyrics';

  @override
  String get biliAccountLoginIntro =>
      'Playback works without signing in. After signing in, captions on Bilibili videos are used as lyrics first.';

  @override
  String get biliAccountLoginAction => 'Sign in with QR code';

  @override
  String get biliAccountQrHint => 'Scan with the Bilibili app';

  @override
  String get biliAccountQrScanned => 'Scanned. Confirm on your phone.';

  @override
  String get biliAccountQrExpired => 'QR code expired';

  @override
  String get biliAccountQrRefresh => 'Refresh QR code';

  @override
  String get biliAccountQrFailed => 'Sign-in failed. Try again.';

  @override
  String get biliAccountLoginSuccess => 'Signed in';

  @override
  String get biliAccountLoginPersistFailed =>
      'Signed in, but the sign-in info could not be saved. You will need to sign in again after restart.';

  @override
  String get biliAccountStatusSection => 'Account';

  @override
  String get biliAccountLoggedIn => 'Signed in';

  @override
  String biliAccountLoggedInAs(String name) {
    return 'Signed in as $name';
  }

  @override
  String get biliAccountLoggedOut => 'Not signed in';

  @override
  String get biliAccountSessionExpired =>
      'Sign-in expired. Please sign in again.';

  @override
  String get biliAccountLogoutAction => 'Sign out';

  @override
  String get biliAccountLogoutConfirm =>
      'After signing out, Bilibili captions will no longer be read. Cached lyrics stay.';

  @override
  String get biliAccountLogoutFailed => 'Sign-out failed. Try again.';

  @override
  String get biliAccountPrivacyHint =>
      'Sign-in info is kept in the local credential database. If sync is on, it is encrypted and synced to paired devices. It is only used to read Bilibili captions.';

  @override
  String get biliAccountQrSemantics => 'Bilibili sign-in QR code';

  @override
  String get providerBilibili => 'Bilibili';

  @override
  String get diagnosticsTitle => 'Troubleshooting';

  @override
  String get diagnosticsSubtitle => 'Check issues, logs, and reports';

  @override
  String diagnosticsAppInfoValue(
    String version,
    String build,
    String platform,
  ) {
    return 'Molia $version (build $build) · $platform';
  }

  @override
  String get diagnosticsSummarySection => 'Status';

  @override
  String get diagnosticsSummaryNotChecked => 'Not checked yet';

  @override
  String get diagnosticsSummaryNotCheckedHint =>
      'Run a full check to confirm search, playback, and storage are working.';

  @override
  String get diagnosticsSummaryAllSkippedHint =>
      'No checks actually ran. Check your network or enabled sources.';

  @override
  String get diagnosticsSummaryRunning => 'Checking…';

  @override
  String get diagnosticsCheckingHint => 'Results appear one by one.';

  @override
  String get diagnosticsSummaryOk => 'Everything looks normal';

  @override
  String get diagnosticsSummaryOkHint => 'No issues need attention.';

  @override
  String diagnosticsSummaryFailed(int count) {
    return '$count need attention';
  }

  @override
  String get diagnosticsSummaryFailedHint =>
      'Start with the failed items below.';

  @override
  String diagnosticsSummaryWarning(int count) {
    return '$count worth a look';
  }

  @override
  String get diagnosticsSummaryWarningHint =>
      'Not blocking, but worth watching.';

  @override
  String get diagnosticsSummaryStopped => 'Check stopped';

  @override
  String get diagnosticsSummaryStoppedHint =>
      'Completed results are still available.';

  @override
  String get diagnosticsPrimaryStart => 'Run full check';

  @override
  String get diagnosticsPrimaryStop => 'Stop check';

  @override
  String get diagnosticsPrimaryRunning => 'Checking…';

  @override
  String get diagnosticsCheckStartFailed =>
      'Can\'t start a check right now. Try again later.';

  @override
  String diagnosticsCheckedAt(String time) {
    return 'Last checked: $time';
  }

  @override
  String diagnosticsAbnormalExitTime(String time) {
    return 'May have closed unexpectedly ($time)';
  }

  @override
  String get diagnosticsCheckResultsSection => 'Check results';

  @override
  String get diagnosticsCheckResultsHint =>
      'Grouped by app, sources, playback, storage, and account sync. Failed items come first.';

  @override
  String get diagnosticsCheckResultsEmpty => 'No results yet';

  @override
  String get diagnosticsCheckResultsEmptyHint =>
      'Results appear here after you run a full check.';

  @override
  String get diagnosticsCheckNoChannelsHint =>
      'Enable a searchable source first.';

  @override
  String get diagnosticsOpenDetails => 'View details';

  @override
  String get diagnosticsGroupApp => 'App';

  @override
  String get diagnosticsGroupSources => 'Sources';

  @override
  String get diagnosticsGroupPlayback => 'Playback';

  @override
  String get diagnosticsGroupStorage => 'Storage';

  @override
  String get diagnosticsGroupSync => 'Account & sync';

  @override
  String get diagnosticsCheckAppVersion => 'App version';

  @override
  String get diagnosticsCheckSessionExit => 'Last exit';

  @override
  String get diagnosticsCheckNotification => 'Notification permission';

  @override
  String get diagnosticsCheckAudioBackend => 'Playback backend';

  @override
  String get diagnosticsCheckSourceEngine => 'Source script';

  @override
  String get diagnosticsCheckLogWrite => 'Run records';

  @override
  String get diagnosticsCheckDatabaseSchema => 'Database schema';

  @override
  String get diagnosticsCheckDatabaseIntegrity => 'Database integrity';

  @override
  String get diagnosticsCheckSync => 'Data sync';

  @override
  String get diagnosticsCheckBiliAccount => 'Bilibili account';

  @override
  String get diagnosticsChannelSearch => 'Search';

  @override
  String get diagnosticsChannelResolve => 'Playback link';

  @override
  String get diagnosticsChannelStream => 'Playback stream';

  @override
  String get diagnosticsChannelStatusCancelled => 'Stopped';

  @override
  String get diagnosticsStatusOk => 'Normal';

  @override
  String get diagnosticsStatusWarning => 'Worth a look';

  @override
  String get diagnosticsStatusFailed => 'Failed';

  @override
  String get diagnosticsStatusSkipped => 'Not run';

  @override
  String diagnosticsCheckStep(String label, String status) {
    return '$label: $status';
  }

  @override
  String diagnosticsCheckStepLatency(String label, String status, int ms) {
    return '$label: $status, $ms ms';
  }

  @override
  String diagnosticsCheckTotalLatency(int ms) {
    return '$ms ms total';
  }

  @override
  String diagnosticsLatencyMs(int ms) {
    return '$ms ms';
  }

  @override
  String get diagnosticsStableUnknown => 'Unknown';

  @override
  String get diagnosticsStableAbnormal => 'Last exit was abnormal';

  @override
  String get diagnosticsStableClean => 'Last exit was clean';

  @override
  String get diagnosticsStableAvailable => 'Available';

  @override
  String get diagnosticsStableUnavailable => 'Unavailable';

  @override
  String get diagnosticsStableNotDesktop => 'Desktop only';

  @override
  String get diagnosticsStableNoScript => 'No script enabled';

  @override
  String get diagnosticsStableRecording => 'Recording';

  @override
  String get diagnosticsStableStopped => 'Stopped';

  @override
  String get diagnosticsStableUnreadable => 'Unreadable';

  @override
  String get diagnosticsStableOk => 'Normal';

  @override
  String get diagnosticsStableCorrupt => 'Integrity check failed';

  @override
  String get diagnosticsStableOff => 'Off';

  @override
  String get diagnosticsStableNone => 'No usable sync method';

  @override
  String get diagnosticsStableLoggedOut => 'Signed out';

  @override
  String get diagnosticsStableExpired => 'Sign-in expired';

  @override
  String get diagnosticsStableLoggedIn => 'Signed in';

  @override
  String get diagnosticsStableCooldown => 'Just checked, try again shortly';

  @override
  String get diagnosticsStableNoChannels => 'No channels to check';

  @override
  String get diagnosticsStableTimeout => 'Timed out';

  @override
  String get diagnosticsStableGranted => 'Allowed';

  @override
  String get diagnosticsStableDenied => 'Not allowed';

  @override
  String get diagnosticsStablePermanentlyDenied =>
      'Denied; enable in system settings';

  @override
  String get diagnosticsStableUnsupported => 'Not supported here';

  @override
  String diagnosticsStableVersion(String value) {
    return 'Version $value';
  }

  @override
  String diagnosticsStableSchema(String value) {
    return 'Version $value';
  }

  @override
  String diagnosticsStableSchemaMismatch(String actual, String expected) {
    return 'Version $actual (expected $expected)';
  }

  @override
  String diagnosticsStableScript(String name) {
    return 'Script $name';
  }

  @override
  String diagnosticsSyncTransport(String name, String state) {
    return '$name: $state';
  }

  @override
  String get diagnosticsTransportWebdav => 'WebDAV';

  @override
  String get diagnosticsTransportLan => 'LAN';

  @override
  String get diagnosticsTransportOk => 'Normal';

  @override
  String get diagnosticsTransportStopped => 'Stopped';

  @override
  String get diagnosticsTransportPermissionDenied => 'Needs permission';

  @override
  String get diagnosticsTransportUnavailable => 'Unavailable';

  @override
  String get diagnosticsCheckDetailTitle => 'Check details';

  @override
  String get diagnosticsCheckDetailGroup => 'Group';

  @override
  String get diagnosticsCheckDetailStatus => 'Status';

  @override
  String get diagnosticsCheckDetailTime => 'Checked at';

  @override
  String get diagnosticsCheckDetailLatency => 'Time taken';

  @override
  String get diagnosticsCheckDetailValue => 'Result';

  @override
  String get diagnosticsCheckDetailFailure => 'Failure reason';

  @override
  String get diagnosticsCheckDetailSteps => 'Check steps';

  @override
  String get diagnosticsActionRetryCheck => 'Check again (all)';

  @override
  String get diagnosticsActionRetryCheckHint => 'Runs another full check.';

  @override
  String get diagnosticsActionRestartEngine => 'Restart source engine';

  @override
  String get diagnosticsActionRestartEngineHint =>
      'Doesn\'t change scripts or settings.';

  @override
  String get diagnosticsActionOpenSources => 'Open source settings';

  @override
  String get diagnosticsActionOpenSourcesHint =>
      'Review scripts, channels, and accounts.';

  @override
  String get diagnosticsActionOpenAccount => 'Open account settings';

  @override
  String get diagnosticsActionOpenAccountHint =>
      'Sign in again or check the login state.';

  @override
  String get diagnosticsActionOpenSync => 'Open sync settings';

  @override
  String get diagnosticsActionOpenSyncHint =>
      'Review transports and paired devices.';

  @override
  String get diagnosticsActionOpenNotifications => 'Open notification settings';

  @override
  String get diagnosticsActionOpenNotificationsHint =>
      'Allow notifications in system settings.';

  @override
  String get diagnosticsActionOpenLogs => 'Open logs';

  @override
  String get diagnosticsActionOpenLogsHint => 'Read the latest run records.';

  @override
  String get diagnosticsActionCopyDetails => 'Copy details';

  @override
  String get diagnosticsActionCopyDetailsHint => 'Paste it into your feedback.';

  @override
  String get diagnosticsActionCopied => 'Copied';

  @override
  String get diagnosticsActionCopyFailed => 'Couldn\'t copy. Try again.';

  @override
  String get diagnosticsEngineRestarted => 'Source engine restarted';

  @override
  String get diagnosticsEngineRestartFailed =>
      'Couldn\'t restart the source engine';

  @override
  String get diagnosticsRecentIssuesSection => 'Recent issues';

  @override
  String get diagnosticsRecentIssuesEmpty => 'No issues recorded yet';

  @override
  String get diagnosticsRecentIssuesEmptyHint =>
      'When something goes wrong, the channel and reason appear here.';

  @override
  String diagnosticsIssueOccurrences(int count) {
    return '$count×';
  }

  @override
  String get diagnosticsIssueOccurrencesTitle => 'Count';

  @override
  String diagnosticsIssueLastAt(String time) {
    return 'Last $time';
  }

  @override
  String get diagnosticsIssueDetailTitle => 'Issue details';

  @override
  String get diagnosticsIssueChannel => 'Channel';

  @override
  String get diagnosticsIssueCategory => 'Category';

  @override
  String get diagnosticsIssueKey => 'Error tag';

  @override
  String get diagnosticsIssueKeyUnknown => 'No tag';

  @override
  String get diagnosticsIssueRetryableTitle => 'Retry';

  @override
  String get diagnosticsIssueRetryable => 'Can retry';

  @override
  String get diagnosticsIssueNotRetryable => 'Can\'t retry right now';

  @override
  String get diagnosticsIssueFirst => 'First seen';

  @override
  String get diagnosticsIssueLast => 'Last seen';

  @override
  String get diagnosticsIssueAdvice => 'Possible cause and next step';

  @override
  String get diagnosticsIssueSuggestionNetwork =>
      'The network or platform is temporarily unavailable. Try another network or retry later.';

  @override
  String get diagnosticsIssueSuggestionTimeout =>
      'The platform is slow to respond. Retry later or switch channels.';

  @override
  String get diagnosticsIssueSuggestionUnsupported =>
      'This channel doesn\'t support the action. Try another channel.';

  @override
  String get diagnosticsIssueSuggestionNotFound =>
      'The platform returned nothing. Try another keyword or channel.';

  @override
  String get diagnosticsIssueSuggestionUnauthorized =>
      'The sign-in expired or is required. Open account settings and sign in again.';

  @override
  String get diagnosticsIssueSuggestionRateLimited =>
      'Too many requests. Wait a few minutes and try again.';

  @override
  String get diagnosticsIssueSuggestionScript =>
      'The source script failed. Restart the source engine or check where the script came from.';

  @override
  String get diagnosticsIssueSuggestionEngineRestarting =>
      'The source engine is restarting. Wait a moment and try again.';

  @override
  String get diagnosticsIssueSuggestionCancelled =>
      'The action was cancelled. Check again when you need to.';

  @override
  String get diagnosticsIssueSuggestionPlayback =>
      'The playback backend can\'t play this link. Switch channels or check again.';

  @override
  String get diagnosticsIssueSuggestionUnknown =>
      'The cause is unclear. Check again or open the logs.';

  @override
  String get diagnosticsIssueRecheck => 'Check again';

  @override
  String get diagnosticsIssueRecheckHint => 'Runs another full check.';

  @override
  String get diagnosticsSessionSection => 'This session';

  @override
  String get diagnosticsSessionDuration => 'Running for';

  @override
  String get diagnosticsDurationLessThanMinute => 'Less than a minute';

  @override
  String diagnosticsDurationMinutes(int minutes) {
    return '$minutes min';
  }

  @override
  String diagnosticsDurationHoursMinutes(int hours, int minutes) {
    return '$hours h $minutes min';
  }

  @override
  String get diagnosticsPreviousExit => 'Last exit';

  @override
  String diagnosticsPreviousExitClean(Object time) {
    return 'Clean exit ($time)';
  }

  @override
  String diagnosticsPreviousExitAbnormal(Object time) {
    return 'Maybe unexpected ($time)';
  }

  @override
  String get diagnosticsPreviousExitUnknown => 'No record';

  @override
  String get diagnosticsResolveSection => 'Playback links (this session)';

  @override
  String get diagnosticsResolveHint =>
      'Counts this session only; resets when the app restarts.';

  @override
  String get diagnosticsResolveCalls => 'Requests';

  @override
  String get diagnosticsResolveFailures => 'Failed';

  @override
  String get diagnosticsResolveTimeouts => 'Timed out';

  @override
  String diagnosticsResolveCount(int count) {
    return '$count';
  }

  @override
  String diagnosticsResolveCacheHitRate(int percent) {
    return '$percent% cache hits';
  }

  @override
  String get diagnosticsResolveNoData =>
      'No playback link requests this session.';

  @override
  String get diagnosticsResolveFailureKinds => 'Failure types';

  @override
  String get diagnosticsLogStatus => 'Run records';

  @override
  String get diagnosticsLogRecording => 'Recording';

  @override
  String get diagnosticsLogUnavailable => 'Records unavailable';

  @override
  String get diagnosticsLogStopped => 'Stopped';

  @override
  String get diagnosticsLogView => 'View logs';

  @override
  String get diagnosticsLogsTitle => 'Logs';

  @override
  String get diagnosticsLogsLevelAll => 'All';

  @override
  String get diagnosticsLogsLevelWarning => 'Warnings+';

  @override
  String get diagnosticsLogsLevelError => 'Errors';

  @override
  String get diagnosticsLogsLevelWarningBadge => 'Warning';

  @override
  String get diagnosticsLogsLevelInfo => 'Info';

  @override
  String get diagnosticsLogsLevelDebug => 'Debug';

  @override
  String get diagnosticsLogsLevelOther => 'Other';

  @override
  String get diagnosticsLogsSearchHint => 'Keyword, module, or error text';

  @override
  String get diagnosticsLogsFilterSemantics => 'Log level';

  @override
  String diagnosticsLogsResultCount(int count) {
    return '$count entries';
  }

  @override
  String get diagnosticsLogsEmpty => 'No logs yet';

  @override
  String get diagnosticsLogsEmptyHint =>
      'Records appear here while the app runs.';

  @override
  String get diagnosticsLogsUnavailable => 'Logs unavailable';

  @override
  String get diagnosticsLogsUnavailableHint =>
      'The log folder can\'t be opened or isn\'t writable.';

  @override
  String get diagnosticsLogsCopy => 'Copy current results';

  @override
  String diagnosticsLogsCopied(int count) {
    return 'Copied $count log entries';
  }

  @override
  String get diagnosticsLogsCopyEmpty => 'Nothing to copy with this filter';

  @override
  String get diagnosticsLogsOpenDirectory => 'Open log folder';

  @override
  String get diagnosticsLogsOpenDirectoryHint =>
      'View the log files in your file manager.';

  @override
  String get diagnosticsLogsOpenDirectoryFailed =>
      'Couldn\'t open the log folder';

  @override
  String get diagnosticsLogsRefresh => 'Refresh logs';

  @override
  String get diagnosticsLogsFilteredEmpty => 'No matching logs';

  @override
  String get diagnosticsLogsFilteredEmptyHint =>
      'Try another level or keyword.';

  @override
  String get diagnosticsReportSection => 'Reports & logs';

  @override
  String get diagnosticsReportPreview => 'Preview report';

  @override
  String get diagnosticsReportPreviewSubtitle =>
      'Read it before copying or sharing.';

  @override
  String get diagnosticsCopyReport => 'Copy report';

  @override
  String get diagnosticsCopyReportSubtitle =>
      'Conclusion and recent logs only, up to about 128 KB.';

  @override
  String get diagnosticsSaveReportSubtitle =>
      'Save the full report on this device, up to 20 MB.';

  @override
  String get diagnosticsShareReport => 'Share report';

  @override
  String get diagnosticsShareReportSubtitle =>
      'Review it first; it may contain song titles and local paths.';

  @override
  String get diagnosticsReportSheetTitle => 'Diagnostic report preview';

  @override
  String get diagnosticsReportSheetPrivacy =>
      'The report is generated on this device. Review it before sharing; it may contain song titles and local paths.';

  @override
  String get diagnosticsReportPreviewTruncated =>
      'The preview shows up to 64 KB. Save the file to see everything.';

  @override
  String get diagnosticsReportCopied => 'Report copied';

  @override
  String get diagnosticsReportCopyFailed => 'Couldn\'t copy. Try again.';

  @override
  String get diagnosticsReportShared => 'Report handed to system share';

  @override
  String get diagnosticsReportIssue => 'Report an issue';

  @override
  String get diagnosticsReportIssueSubtitle =>
      'Copies the report, then opens a new GitHub issue. Paste it there.';

  @override
  String get diagnosticsReportIssueOpened =>
      'Report copied and the GitHub issue page opened.';

  @override
  String get diagnosticsReportIssueOpenFailed =>
      'Report copied, but the GitHub page couldn\'t be opened.';

  @override
  String diagnosticsReportShareFallback(String path) {
    return 'Sharing isn\'t supported here. Saved to $path';
  }

  @override
  String get diagnosticsReportShareFailed =>
      'Couldn\'t share. Save the file instead.';

  @override
  String get diagnosticsReportUnavailable =>
      'Report isn\'t available right now';

  @override
  String get diagnosticsExportAction => 'Save diagnostics file';

  @override
  String get diagnosticsExportPrivacy =>
      'The file stays on this device and is not uploaded automatically.';

  @override
  String get diagnosticsExportWarning =>
      'Open and review it before sharing; it may contain song titles and local paths.';

  @override
  String get diagnosticsExporting => 'Preparing…';

  @override
  String get diagnosticsLoading => 'Loading…';

  @override
  String get diagnosticsFailureNetwork => 'Network problem';

  @override
  String get diagnosticsFailureTimeout => 'Timed out';

  @override
  String get diagnosticsFailureUnsupported => 'Not supported by this channel';

  @override
  String get diagnosticsFailureNotFound => 'Nothing found';

  @override
  String get diagnosticsFailureUnauthorized => 'Sign-in required';

  @override
  String get diagnosticsFailureRateLimited => 'Too many requests';

  @override
  String get diagnosticsFailureScript => 'Source script error';

  @override
  String get diagnosticsFailureEngineRestarting => 'Source is restarting';

  @override
  String get diagnosticsFailureCancelled => 'Cancelled';

  @override
  String get diagnosticsFailurePlayback => 'Playback failed';

  @override
  String get diagnosticsFailureUnknown => 'Unknown reason';

  @override
  String get musicFoldersTitle => 'Music folders';

  @override
  String get musicFoldersSubtitle =>
      'Adds audio from these folders. Files stay where they are.';

  @override
  String get musicFoldersAdd => 'Add folder';

  @override
  String get musicFoldersEmptyTitle => 'No folders yet';

  @override
  String get musicFoldersEmptyBody =>
      'Add a folder and Molia will find the audio inside';

  @override
  String musicFoldersScanning(int count) {
    return 'Scanning · $count files checked';
  }

  @override
  String get musicFoldersCancelScan => 'Stop scanning';

  @override
  String musicFoldersSummary(int added, int updated, int skipped) {
    return 'Added $added, updated $updated, skipped $skipped';
  }

  @override
  String get musicFoldersUnavailable =>
      'This folder isn\'t available right now';

  @override
  String get musicFoldersCancelled => 'Scanning stopped';

  @override
  String get musicFoldersRescan => 'Rescan';

  @override
  String get musicFoldersRemove => 'Remove';

  @override
  String get musicFoldersAdded => 'Folder added';

  @override
  String get musicFoldersDuplicate => 'This folder is already added';

  @override
  String get musicFoldersNested => 'Pick the parent folder instead';

  @override
  String get musicFoldersInvalid => 'This location can\'t be added';

  @override
  String get musicFoldersReadFailed =>
      'Couldn\'t read this folder. Pick it again or import files instead.';

  @override
  String get musicFoldersAccessRevoked =>
      'Access to this folder was removed. Add it again to keep scanning.';

  @override
  String get musicFoldersAndroidNote =>
      'Android asks you to allow read-only access to the whole folder you pick. Files aren\'t copied.';

  @override
  String get localFileMissing =>
      'The file is missing. It may have been deleted.';

  @override
  String get localFileLocate => 'Locate file';

  @override
  String get localTitleEdit => 'Edit title';

  @override
  String get localTitleNote =>
      'Only the title changes. Other tags stay as they are.';

  @override
  String get localTitleMoliaOnly => 'Change in Molia only';

  @override
  String get localTitleMoliaOnlyNote => 'Doesn\'t change the file';

  @override
  String get localTitleInvalid => 'Title can\'t be empty';

  @override
  String get localTitleFailed => 'Didn\'t change. Try again.';

  @override
  String get libraryBrowseTitle => 'Library';

  @override
  String libraryBrowseSummary(int albums, int artists) {
    return '$albums albums · $artists artists';
  }

  @override
  String get collectionModeAlbums => 'Albums';

  @override
  String get collectionModeArtists => 'Artists';

  @override
  String get unknownAlbum => 'Unknown album';

  @override
  String get smartListsSection => 'Smart lists';

  @override
  String get smartRecentlyAdded => 'Recently added';

  @override
  String get smartRecentlyPlayed => 'Recently played';

  @override
  String get smartMostPlayed => 'Most played';

  @override
  String get smartNeverPlayed => 'Never played';

  @override
  String get smartLocalOnly => 'Local only';

  @override
  String get smartDownloaded => 'Downloaded';

  @override
  String get smartMissingFiles => 'Missing files';

  @override
  String get smartMetricPlayCount => 'By plays';

  @override
  String get smartMetricListeningTime => 'By listening time';

  @override
  String get smartEmpty => 'No songs here yet';

  @override
  String get browseEmptyTitle => 'No albums or artists yet';

  @override
  String get browseEmptyBody =>
      'Music from favorites, playlists and local files shows up here';

  @override
  String get browseSearchEmpty => 'No matching albums or artists';

  @override
  String get browseSelectHint => 'Pick an album or artist';

  @override
  String duplicateVersions(int count) {
    return '$count versions';
  }

  @override
  String missingFilesCount(int count) {
    return '$count missing files';
  }

  @override
  String get localFileCheckFiles => 'Check files';

  @override
  String get playlistDetails => 'Playlist details';

  @override
  String get playlistFolder => 'Group';

  @override
  String get playlistFolderHint => 'Leave empty for no group';

  @override
  String get playlistEditDetails => 'Edit details';

  @override
  String get playlistSaveDetailsFailed =>
      'Couldn\'t save. The playlist is unchanged.';

  @override
  String get playlistCover => 'Playlist cover';

  @override
  String get playlistCoverChange => 'Change cover';

  @override
  String get playlistCoverReset => 'Remove cover';

  @override
  String get playlistCoverUpdated => 'Playlist cover updated';

  @override
  String get playlistCoverRestored => 'Playlist cover removed';

  @override
  String get playlistExport => 'Export playlist';

  @override
  String get playlistExportM3u8 => 'Playlist file (M3U8)';

  @override
  String get playlistExportM3u8Subtitle => 'Opens in other players too';

  @override
  String get playlistExportMolia => 'Molia file';

  @override
  String get playlistExportMoliaSubtitle => 'Keeps full track data; Molia only';

  @override
  String get playlistExportMoliaUnavailable =>
      'Unavailable now; enable sync first';

  @override
  String playlistExportSavedWithMissing(String path, int count) {
    return 'Exported to $path; $count files are missing';
  }

  @override
  String get playlistExportFailed => 'Couldn\'t export';

  @override
  String get playlistDownloadSelected => 'Download selected';

  @override
  String get playlistFolderRename => 'Rename group';

  @override
  String get playlistFolderNameRequired => 'Enter a group name';

  @override
  String get playlistFolderNameTooLong =>
      'Group names can have at most 40 characters';

  @override
  String get playlistFolderNameInvalid =>
      'Group names can\'t contain control characters';

  @override
  String get playlistFolderDelete => 'Delete group';

  @override
  String playlistFolderDeleteConfirm(String name) {
    return 'Delete group “$name”? Playlists become ungrouped; nothing is deleted.';
  }

  @override
  String get playlistFolderRenamed => 'Group renamed';

  @override
  String get playlistFolderDeleted => 'Group deleted';

  @override
  String get playlistImport => 'Import playlist file';

  @override
  String get playlistImportReviewTitle => 'Confirm import';

  @override
  String playlistImportResolved(int count) {
    return '$count ready to import';
  }

  @override
  String playlistImportUnresolved(int count) {
    return '$count can\'t be imported';
  }

  @override
  String playlistImportConfirm(int count) {
    return 'Import $count tracks';
  }

  @override
  String playlistImportSkipNote(int count) {
    return '$count unrecognized tracks will be skipped';
  }

  @override
  String playlistImportDone(int added, int skipped) {
    return 'Imported $added tracks; skipped $skipped';
  }

  @override
  String get playlistImportFailed => 'Couldn\'t import';

  @override
  String get playlistImportReasonLocalUnavailable =>
      'File is missing or unreadable';

  @override
  String get playlistImportReasonKeyUnresolved => 'Not found on this device';

  @override
  String get playlistImportReasonOnlineUrl =>
      'Only local files or Molia records are supported';

  @override
  String get playlistImportReasonMalformed => 'The file has an invalid entry';

  @override
  String get playlistImportReasonNoLocation => 'No file location';

  @override
  String get backButton => 'Back';

  @override
  String get localRefreshInfo => 'Refresh info from file';

  @override
  String get localTitleUpdated => 'Title updated';

  @override
  String get localFileRelocated => 'File re-linked';

  @override
  String get localInfoUpdated => 'Info updated';

  @override
  String get settingsListeningSyncTitle => 'Listening sync';

  @override
  String get settingsListeningSyncSubtitle =>
      'Send plays to ListenBrainz or Last.fm';

  @override
  String get listeningSyncTitle => 'Listening sync';

  @override
  String get listeningSyncIntro =>
      'Off by default. After connecting, only the services you enable here receive your listening history.';

  @override
  String get listeningSyncMaster => 'Master switch';

  @override
  String get listeningSyncMasterSubtitle =>
      'Off stops sending; queued plays stay until you disconnect';

  @override
  String get listeningSyncSentTitle => 'What is sent';

  @override
  String get listeningSyncSent =>
      'Track title, artist, album, duration, playback start time, and your account name on the service.';

  @override
  String get listeningSyncNotSent =>
      'Local file paths, playlist contents, device information, and app settings are never sent.';

  @override
  String get listeningSyncNetwork =>
      'The request necessarily shows your network address to the service.';

  @override
  String get listeningSyncConnect => 'Connect';

  @override
  String get listeningSyncDisconnect => 'Disconnect';

  @override
  String listeningSyncDisconnectTitle(String name) {
    return 'Disconnect $name?';
  }

  @override
  String get listeningSyncDisconnectBody =>
      'This deletes the authorization saved on this device and any plays queued for this service. Other devices follow your sync settings.';

  @override
  String listeningSyncConnectedAs(String name) {
    return 'Connected as $name';
  }

  @override
  String get listeningSyncDisconnected => 'Not connected';

  @override
  String get listeningSyncNeedsAuth => 'Needs authorization again';

  @override
  String get listeningSyncRetrying => 'Sending failed; retrying later';

  @override
  String get listeningSyncError => 'Sending failed';

  @override
  String listeningSyncQueued(int count) {
    return '$count waiting to send';
  }

  @override
  String listeningSyncConsentTitle(String name) {
    return 'Turn on listening sync for $name?';
  }

  @override
  String get listeningSyncConsentBody =>
      'Track details listed above and your account name are sent to this service, which will also see your network address. You can disconnect at any time.';

  @override
  String get listeningSyncConsentAgree => 'Agree and turn on';

  @override
  String get listeningSyncCancel => 'Cancel';

  @override
  String get listeningSyncTokenTitle => 'Enter access password';

  @override
  String get listeningSyncTokenLabel => 'Access password';

  @override
  String get listeningSyncTokenHint =>
      'Copy it from your ListenBrainz settings';

  @override
  String get listeningSyncTokenInvalid =>
      'That access password did not work. Check it and try again.';

  @override
  String get listeningSyncTokenUnreachable =>
      'Cannot reach ListenBrainz right now. Check your network and try again.';

  @override
  String get listeningSyncLastFmNotConfigured =>
      'This build has no Last.fm application key, so it cannot connect yet';

  @override
  String get listeningSyncLastFmBegin => 'Authorize in browser';

  @override
  String get listeningSyncLastFmWaiting =>
      'Finish in the browser, then confirm here';

  @override
  String get listeningSyncLastFmConfirm => 'I finished authorizing';

  @override
  String get listeningSyncLastFmFailed =>
      'Authorization did not finish. Try again.';

  @override
  String get listeningSyncLearnMoreListenBrainz => 'About ListenBrainz';

  @override
  String get listeningSyncLearnMoreLastFm => 'About Last.fm';

  @override
  String get listeningSyncUnavailable =>
      'Listening sync is not ready yet. Try again shortly.';

  @override
  String get listeningSyncConnected => 'Connected';

  @override
  String get seekBarLabel => 'Playback position';

  @override
  String seekBarValue(String current, String total) {
    return '$current of $total';
  }

  @override
  String get seekBarUnavailable => 'Nothing to seek';

  @override
  String get seekForward => 'Forward 10 seconds';

  @override
  String get seekBackward => 'Back 10 seconds';

  @override
  String openCoverFor(String title) {
    return 'Open cover for $title';
  }

  @override
  String openPlayerFor(String title) {
    return 'Open player for $title';
  }

  @override
  String get lyricCurrentLine => 'Current lyric';

  @override
  String get onboardingSkip => 'Skip';

  @override
  String get onboardingNext => 'Next';

  @override
  String get onboardingStart => 'Start using Molia';

  @override
  String get onboardingBack => 'Back';

  @override
  String onboardingStep(int current, int total) {
    return 'Step $current of $total';
  }

  @override
  String get onboardingPrivacyTitle => 'Your music stays here';

  @override
  String get onboardingPrivacyBody =>
      'Downloaded and imported songs stay on this device. Sync is optional and off by default.';

  @override
  String get onboardingPrivacyScriptsTitle => 'Third-party source scripts';

  @override
  String get onboardingPrivacyScriptsBody =>
      'Scripts run code on this device and may access the network. Only import sources you trust.';

  @override
  String get onboardingChannelsTitle => 'Choose sources';

  @override
  String get onboardingChannelsBody =>
      'All channels are on by default. You can change them in Settings anytime.';

  @override
  String get onboardingChannelsPreparing => 'Preparing channels…';

  @override
  String get onboardingQualityTitle => 'Quality and data saver';

  @override
  String get onboardingQualityBody =>
      'Pick a default quality. Data saver lowers quality only on mobile data.';

  @override
  String get onboardingQualityLabel => 'Default quality';

  @override
  String get onboardingDataSaver => 'Data saver';

  @override
  String get onboardingDataSaverHint => 'Applies on mobile data only';

  @override
  String get onboardingOptionalTitle => 'Optional features';

  @override
  String get onboardingOptionalSync => 'Cross-device sync';

  @override
  String get onboardingOptionalSyncBody =>
      'Off by default. When on, playlists, settings, and keys are encrypted between your devices.';

  @override
  String get onboardingOptionalAi => 'AI recommendations';

  @override
  String get onboardingOptionalAiBody =>
      'Off by default. Your own AI service key is required before anything is sent.';

  @override
  String get onboardingOptionalNoAccount =>
      'No sign-in is needed, and this guide never goes online.';

  @override
  String get listeningSyncNeedsConsent => 'Confirm what is sent again';

  @override
  String get done => 'Done';

  @override
  String get settingsAdvancedAppearanceTitle => 'Font & cover';

  @override
  String get settingsAdvancedLibraryAddTitle => 'Where added songs go';

  @override
  String get settingsAdvancedGeneralTitle => 'Haptics & app name';

  @override
  String get settingsAdvancedDesktopTitle => 'Window';

  @override
  String get settingsAdvancedDataSaverTitle => 'Data saver quality';

  @override
  String get settingsAdvancedUpdateSourceTitle => 'Update source & mirror';

  @override
  String get settingsStartupPageHiddenHint =>
      'Turn a hidden entry on under Bottom navigation first, then you can set it as the start page.';

  @override
  String get localDataQualityLockedHint =>
      'Delete the download to choose a different quality.';

  @override
  String get aiDjClearConfigConfirm =>
      'You will need to enter the server address, key and model again.';

  @override
  String get aiDjHistoryDeleteBody =>
      'This batch cannot be recovered after deletion. Songs already queued are not affected.';

  @override
  String get shortcutsResetAllConfirm =>
      'Changed shortcuts in this group go back to defaults at once. This cannot be undone.';

  @override
  String get downloadsWaitingShowAll => 'Show all';

  @override
  String get downloadsWaitingCollapse => 'Collapse';

  @override
  String downloadsWaitingTotal(int count) {
    return '$count waiting';
  }

  @override
  String get lyricsPageTranslationSwitch => 'In-app lyrics · Translation';

  @override
  String get lyricsPageRomaSwitch => 'In-app lyrics · Romanization';

  @override
  String get lyricsSharedTranslationSwitch => 'All outputs · Translation';

  @override
  String get lyricsSharedRomaSwitch => 'All outputs · Romanization';
}
