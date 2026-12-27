import 'package:flutter_test/flutter_test.dart';

import 'settings_page_cases.dart' as widgets_settings_page;
import 'settings_destructive_actions_cases.dart'
    as widgets_settings_destructive_actions;
import 'settings_section_card_cases.dart' as widgets_settings_section_card;
import 'settings_section_availability_cases.dart'
    as widgets_settings_section_availability;
import 'sources_update_section_cases.dart' as widgets_sources_update_section;
import 'lyrics_display_settings_pages_cases.dart'
    as widgets_lyrics_display_settings_pages;
import 'compact_settings_cases.dart' as widgets_compact_settings;
import 'music_folders_page_cases.dart' as widgets_music_folders_page;

void main() {
  group('settings page', widgets_settings_page.main);
  group(
    'settings destructive actions',
    widgets_settings_destructive_actions.main,
  );
  group('settings section card', widgets_settings_section_card.main);
  group(
    'settings section availability',
    widgets_settings_section_availability.main,
  );
  group('sources update section', widgets_sources_update_section.main);
  group(
    'lyrics display settings pages',
    widgets_lyrics_display_settings_pages.main,
  );
  group('compact settings', widgets_compact_settings.main);
  group('music folders page', widgets_music_folders_page.main);
}
