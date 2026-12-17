# Media Player Menu - Main UI for the Extend media player feature
# Playlist player; songs with a video show it in the player panel
extends HBMenu

# Preload our classes
const MediaItem = preload("res://menus/media_player/HBMediaItem.gd")
const MediaPlaylist = preload("res://menus/media_player/HBMediaPlaylist.gd")
const MediaPlayerController = preload("res://menus/media_player/HBMediaPlayerController.gd")
const VFXUtils = preload("user://editor_scripts/Modules/vfx_utils.gd")

signal song_changed(item)
signal pause_background_player
signal resume_background_player
signal play_song_in_background(song)
signal background_changed(texture, use_default)

# Node references
@onready var playlist_container: VBoxContainer = $MainContainer/PlaylistPanel/VBoxContainer/ScrollContainer/PlaylistContainer
@onready var playlist_name_label: Label = $MainContainer/PlaylistPanel/VBoxContainer/PlaylistHeader/PlaylistNameLabel
@onready var new_playlist_button: Button = $MainContainer/PlaylistPanel/VBoxContainer/PlaylistHeader/NewPlaylistButton
@onready var choose_playlist_button: Button = $MainContainer/PlaylistPanel/VBoxContainer/PlaylistHeader/ChoosePlaylistButton
@onready var new_playlist_dialog: ConfirmationDialog = $NewPlaylistDialog
@onready var new_playlist_line_edit: LineEdit = $NewPlaylistDialog/LineEdit
@onready var choose_playlist_dialog: ConfirmationDialog = $ChoosePlaylistDialog
@onready var choose_playlist_list: ItemList = $ChoosePlaylistDialog/ItemList
@onready var folder_choice_dialog: ConfirmationDialog = $FolderChoiceDialog
@onready var official_songs_button: Button = $FolderChoiceDialog/VBoxContainer/OfficialSongsButton
@onready var editor_folder_button: Button = $FolderChoiceDialog/VBoxContainer/EditorFolderButton
@onready var workshop_folder_button: Button = $FolderChoiceDialog/VBoxContainer/WorkshopFolderButton
@onready var official_songs_dialog: ConfirmationDialog = $OfficialSongsDialog
@onready var official_songs_list: ItemList = $OfficialSongsDialog/VBoxContainer/OfficialSongsList
@onready var select_all_button: Button = $OfficialSongsDialog/VBoxContainer/HBoxContainer/SelectAllButton
@onready var select_none_button: Button = $OfficialSongsDialog/VBoxContainer/HBoxContainer/SelectNoneButton
@onready var now_playing_label: Label = $MainContainer/PlayerPanel/VBoxContainer/NowPlayingLabel
@onready var artist_label: Label = $MainContainer/PlayerPanel/VBoxContainer/ArtistLabel
@onready var progress_bar: HSlider = $MainContainer/PlayerPanel/VBoxContainer/ProgressContainer/ProgressBar
@onready var time_current_label: Label = $MainContainer/PlayerPanel/VBoxContainer/ProgressContainer/TimeContainer/CurrentTimeLabel
@onready var time_total_label: Label = $MainContainer/PlayerPanel/VBoxContainer/ProgressContainer/TimeContainer/TotalTimeLabel
@onready var play_button: Button = $MainContainer/PlayerPanel/VBoxContainer/ControlsContainer/PlayButton
@onready var prev_button: Button = $MainContainer/PlayerPanel/VBoxContainer/ControlsContainer/PrevButton
@onready var next_button: Button = $MainContainer/PlayerPanel/VBoxContainer/ControlsContainer/NextButton
@onready var shuffle_button: Button = $MainContainer/PlayerPanel/VBoxContainer/ControlsContainer/ShuffleButton
@onready var repeat_button: Button = $MainContainer/PlayerPanel/VBoxContainer/ControlsContainer/RepeatButton
@onready var volume_slider: HSlider = $MainContainer/PlayerPanel/VBoxContainer/BottomControls/VolumeContainer/VolumeSlider
@onready var thumbnail_display: TextureRect = $MainContainer/PlayerPanel/VBoxContainer/ThumbnailDisplay
@onready var video_panel = $MainContainer/PlayerPanel/VBoxContainer/ThumbnailDisplay/VideoPanel
@onready var add_files_button: Button = $MainContainer/PlaylistPanel/VBoxContainer/AddFilesButton
@onready var play_in_game_button: Button = $MainContainer/PlayerPanel/VBoxContainer/BottomControls/PlayInGameButton

# Playlist item scene
var PlaylistItemScene = preload("res://menus/media_player/HBMediaPlaylistItem.tscn")

# Core components
var controller
var playlist

# File dialog for importing media
var file_dialog: FileDialog

# UI state
var _seeking: bool = false
var _playlist_items: Array = []
var _launching_to_game: bool = false

# Video state (cached per item so re-entering the menu doesn't reload the stream)
var _video_item_id: String = ""
var _video_info: Dictionary = {}
const VARIANT_UNKNOWN := -2  # audio file doesn't match the song's main audio or any variant

# Button text
const TEXT_PLAY = "▶"
const TEXT_PAUSE = "⏸"
const TEXT_SHUFFLE_OFF = "🔀"
const TEXT_SHUFFLE_ON = "🔀✓"
const TEXT_REPEAT_OFF = "🔁"
const TEXT_REPEAT_ONE = "🔂"
const TEXT_REPEAT_ALL = "🔁✓"

# Icon textures (loaded at runtime)
var icon_shuffle: Texture2D
var icon_previous: Texture2D
var icon_play: Texture2D
var icon_pause: Texture2D
var icon_next: Texture2D
var icon_repeat_off: Texture2D
var icon_repeat_all: Texture2D
var icon_repeat_one: Texture2D


func _ready():
	super._ready()
	
	print("[MediaPlayerMenu] Initializing...")
	
	# Load custom SVG icons
	_load_custom_icons()
	
	# Controller is injected by MainMenu (set_controller) so playback can persist
	# after we leave this menu. Fall back to a local one if not injected.
	if controller == null:
		controller = MediaPlayerController.new()
		add_child(controller)
	
	# Connect controller signals
	controller.playback_started.connect(_on_playback_started)
	controller.playback_paused.connect(_on_playback_paused)
	controller.playback_resumed.connect(_on_playback_resumed)
	controller.playback_stopped.connect(_on_playback_stopped)
	controller.playback_finished.connect(_on_playback_finished)
	controller.position_changed.connect(_on_position_changed)
	controller.volume_changed.connect(_on_volume_changed)
	controller.media_load_failed.connect(_on_media_load_failed)
	controller.seeked.connect(_on_seeked)

	# Video follows the controller's audio clock
	video_panel.set_clock(controller.get_clock_time)

	print("[MediaPlayerMenu] Controller initialized")
	
	# Load last used playlist (or default)
	var last_playlist_name = _load_last_playlist_name()
	playlist = MediaPlaylist.load_playlist(last_playlist_name)
	if not playlist:
		print("[MediaPlayerMenu] ERROR: Failed to load playlist, falling back to default")
		playlist = MediaPlaylist.load_playlist(MediaPlaylist.DEFAULT_PLAYLIST_NAME)
	if not playlist:
		playlist = MediaPlaylist.new(MediaPlaylist.DEFAULT_PLAYLIST_NAME)
	
	print("[MediaPlayerMenu] Playlist loaded: ", playlist.name)
	
	# Connect UI signals
	_setup_ui_connections()
	
	print("[MediaPlayerMenu] UI connections set up")
	
	# Initialize UI state
	_update_ui_state()
	_rebuild_playlist_ui()
	
	print("[MediaPlayerMenu] UI initialized")
	
	# Set up file dialog
	_setup_file_dialog()
	
	print("[MediaPlayerMenu] Ready!")


func set_controller(c):
	# Injected by MainMenu so the controller can outlive this (pooled) menu,
	# letting a media song keep playing after you exit.
	controller = c


func _setup_ui_connections():
	play_button.pressed.connect(_on_play_button_pressed)
	prev_button.pressed.connect(_on_prev_button_pressed)
	next_button.pressed.connect(_on_next_button_pressed)
	shuffle_button.pressed.connect(_on_shuffle_button_pressed)
	repeat_button.pressed.connect(_on_repeat_button_pressed)
	add_files_button.pressed.connect(_on_add_files_button_pressed)
	play_in_game_button.pressed.connect(_on_play_in_game_button_pressed)
	
	# Playlist control connections
	new_playlist_button.pressed.connect(_on_new_playlist_button_pressed)
	choose_playlist_button.pressed.connect(_on_choose_playlist_button_pressed)
	new_playlist_dialog.confirmed.connect(_on_new_playlist_confirmed)
	choose_playlist_dialog.confirmed.connect(_on_choose_playlist_confirmed)
	
	# Folder choice connections
	folder_choice_dialog.confirmed.connect(_on_folder_choice_browse)
	official_songs_button.pressed.connect(_on_official_songs_selected)
	editor_folder_button.pressed.connect(_on_editor_folder_selected)
	workshop_folder_button.pressed.connect(_on_workshop_folder_selected)
	
	# Official songs selection dialog connections
	official_songs_dialog.confirmed.connect(_on_official_songs_confirmed)
	select_all_button.pressed.connect(_on_select_all_official)
	select_none_button.pressed.connect(_on_select_none_official)
	
	volume_slider.value_changed.connect(_on_volume_slider_changed)
	
	# Progress bar - handle seeking
	progress_bar.drag_started.connect(func(): _seeking = true)
	progress_bar.drag_ended.connect(_on_progress_drag_ended)
	progress_bar.value_changed.connect(_on_progress_value_changed)


func _setup_file_dialog():
	file_dialog = FileDialog.new()
	file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILES
	file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	
	# Audio formats only
	file_dialog.filters = PackedStringArray([
		"*.ogg ; OGG Audio",
		"*.mp3 ; MP3 Audio",
		"*.wav ; WAV Audio"
	])
	
	file_dialog.files_selected.connect(_on_files_selected)
	add_child(file_dialog)


func _on_menu_enter(force_hard_transition=false, args = {}):
	super._on_menu_enter(force_hard_transition, args)

	# If launched from PreGameScreen with a song to play, reload the playlist and start playback
	if args.get("play_song", false):
		# Reload the playlist to pick up any newly added items and cursor position
		var last_playlist_name = _load_last_playlist_name()
		playlist = MediaPlaylist.load_playlist(last_playlist_name)
		if not playlist:
			playlist = MediaPlaylist.new(MediaPlaylist.DEFAULT_PLAYLIST_NAME)
		_rebuild_playlist_ui()

		var item = playlist.get_current()
		if item:
			controller.play(item)
	else:
		# Returning to the player: reflect whatever the persistent controller is doing.
		_update_ui_state()
		if controller and controller.current_item:
			_update_now_playing(controller.current_item)
			_on_position_changed(controller.get_position(), controller.get_duration())
			# Video was stopped when we left; pick it back up at the audio's position
			if controller.is_playing() or controller.is_paused():
				_start_video_for(controller.current_item, controller.is_paused())
		_highlight_current_item()


func _on_menu_exit(force_hard_transition=false):
	super._on_menu_exit(force_hard_transition)

	# No one can see the video outside this menu; stop decoding it.
	# Audio keeps going as before, and the video resyncs on re-entry.
	video_panel.stop()

	# Save playlist state
	playlist.save()
	
	# Keep a playing song going after we leave; otherwise let the menu music resume.
	if not _launching_to_game and not controller.is_playing():
		# If a track is paused, stop it cleanly so we don't leave dangling audio state.
		if controller.is_paused():
			controller.stop()
		else:
			emit_signal("resume_background_player")
	
	_launching_to_game = false


func _load_custom_icons():
	"""Load SVG icons for media player controls"""
	var icon_dir = "res://graphics/icons/media_player/"
	
	icon_shuffle = VFXUtils.load_svg_icon(icon_dir + "shuffle.svg", 48)
	icon_previous = VFXUtils.load_svg_icon(icon_dir + "previous.svg", 48)
	icon_play = VFXUtils.load_svg_icon(icon_dir + "play.svg", 48)
	icon_pause = VFXUtils.load_svg_icon(icon_dir + "pause.svg", 48)
	icon_next = VFXUtils.load_svg_icon(icon_dir + "next.svg", 48)
	icon_repeat_off = VFXUtils.load_svg_icon(icon_dir + "repeat_off.svg", 48)
	icon_repeat_all = VFXUtils.load_svg_icon(icon_dir + "repeat_all.svg", 48)
	icon_repeat_one = VFXUtils.load_svg_icon(icon_dir + "repeat_one.svg", 48)
	
	# Apply icons to buttons
	if icon_shuffle:
		shuffle_button.icon = icon_shuffle
		shuffle_button.text = ""
	if icon_previous:
		prev_button.icon = icon_previous
		prev_button.text = ""
	if icon_play:
		play_button.icon = icon_play
		play_button.text = ""
	if icon_next:
		next_button.icon = icon_next
		next_button.text = ""
	if icon_repeat_off:
		repeat_button.icon = icon_repeat_off
		repeat_button.text = ""
	
	print("[MediaPlayerMenu] Custom icons loaded")


# UI Update Methods

func _update_ui_state():
	# Update playlist name label
	playlist_name_label.text = "Playlist: " + playlist.name
	
	# Update play/pause button
	if controller.is_playing():
		if icon_pause:
			play_button.icon = icon_pause
		else:
			play_button.text = TEXT_PAUSE
	else:
		if icon_play:
			play_button.icon = icon_play
		else:
			play_button.text = TEXT_PLAY
	
	# Update shuffle button
	if playlist.shuffle_mode == MediaPlaylist.ShuffleMode.ON:
		shuffle_button.modulate = Color.WHITE
	else:
		shuffle_button.modulate = Color(1, 1, 1, 0.5)
	
	# Update repeat button - swap icons based on mode
	match playlist.repeat_mode:
		MediaPlaylist.RepeatMode.OFF:
			if icon_repeat_off:
				repeat_button.icon = icon_repeat_off
			else:
				repeat_button.text = TEXT_REPEAT_OFF
			repeat_button.modulate = Color(1, 1, 1, 0.5)
		MediaPlaylist.RepeatMode.ALL:
			if icon_repeat_all:
				repeat_button.icon = icon_repeat_all
			else:
				repeat_button.text = TEXT_REPEAT_ALL
			repeat_button.modulate = Color.WHITE
		MediaPlaylist.RepeatMode.ONE:
			if icon_repeat_one:
				repeat_button.icon = icon_repeat_one
			else:
				repeat_button.text = TEXT_REPEAT_ONE
			repeat_button.modulate = Color.WHITE
	
	# Update play in game button - only enable if we have a valid song
	var current_item = playlist.get_current()
	play_in_game_button.disabled = not _can_play_in_game(current_item)


func _can_play_in_game(item) -> bool:
	if not item:
		return false
	
	# Get the folder name from our audio path (e.g., "song_name" from ".../editor_songs/song_name/audio.ogg")
	var song_folder = item.audio_path.get_base_dir().get_file()
	
	for song_id in SongLoader.songs:
		var song = SongLoader.songs[song_id] as HBSong
		# Get the folder name from the song's path
		var song_path_folder = song.path.trim_suffix("/").get_file()
		if song_path_folder == song_folder:
			return song.charts.size() > 0
	
	return false


func _update_now_playing(item):
	if item:
		now_playing_label.text = item.get_display_title()
		artist_label.text = item.get_display_artist()
		
		# Update thumbnail
		if item.thumbnail_path and FileAccess.file_exists(item.thumbnail_path):
			var img = Image.load_from_file(item.thumbnail_path)
			if img:
				thumbnail_display.texture = ImageTexture.create_from_image(img)
		else:
			thumbnail_display.texture = preload("res://graphics/no_preview_texture.png")
	else:
		now_playing_label.text = "No Track Selected"
		artist_label.text = ""
		thumbnail_display.texture = preload("res://graphics/no_preview_texture.png")


func _rebuild_playlist_ui():
	# Clear existing items
	for item_node in _playlist_items:
		item_node.queue_free()
	_playlist_items.clear()
	
	_refresh_variant_titles()
	
	# Add items from playlist
	for i in range(playlist.items.size()):
		var item = playlist.items[i]
		var item_node = PlaylistItemScene.instantiate()
		item_node.setup(item, i)
		item_node.item_selected.connect(_on_playlist_item_selected)
		item_node.item_removed.connect(_on_playlist_item_removed)
		playlist_container.add_child(item_node)
		_playlist_items.append(item_node)
	
	_highlight_current_item()


func _highlight_current_item():
	for i in range(_playlist_items.size()):
		var item_node = _playlist_items[i]
		item_node.set_playing(i == playlist.current_index and controller.is_playing())


func _format_time(seconds: float) -> String:
	var mins = int(seconds) / 60
	var secs = int(seconds) % 60
	return "%d:%02d" % [mins, secs]


# Controller Signal Handlers

func _on_playback_started(item):
	# Pause the game's background music when we start playing
	emit_signal("pause_background_player")
	
	# Update rich presence
	if HBGame.rich_presence:
		HBGame.rich_presence.notify_media_player(item.get_display_title(), item.get_display_artist())
	
	# Load background image from the matching HBSong
	var hb_song = _find_hb_song_for_item(item)
	if hb_song:
		var token := SongAssetLoader.request_asset_load(hb_song, [SongAssetLoader.ASSET_TYPES.BACKGROUND])
		token.assets_loaded.connect(_on_background_loaded)
	
	_update_now_playing(item)
	_update_ui_state()
	_highlight_current_item()
	if is_inside_tree():
		_start_video_for(item)
	emit_signal("song_changed", item)


func _find_hb_song_for_item(item) -> HBSong:
	if not item:
		return null
	var song_folder = item.audio_path.get_base_dir().get_file()
	for song_id in SongLoader.songs:
		var song = SongLoader.songs[song_id] as HBSong
		var song_path_folder = song.path.trim_suffix("/").get_file()
		if song_path_folder == song_folder:
			return song
	return null


# --- Video ---

func _start_video_for(item, paused: bool = false) -> void:
	if not item:
		video_panel.stop()
		return
	if item.id != _video_item_id:
		_video_item_id = item.id
		_video_info = _get_video_for_item(item)
	if _video_info.is_empty():
		video_panel.stop()
		return
	video_panel.start(_video_info, controller.get_position(), paused)


# Resolve an item's video the same way set_song() does in gameplay.
# Returns {} when the item should stay audio-only.
func _get_video_for_item(item) -> Dictionary:
	var song: HBSong = _find_hb_song_for_item(item)
	if not song:
		return {}

	# Work out which of the song's audio files this is: main (-1) or a variant (0+).
	# Loose files that aren't in song.json have no known offset, so they stay audio-only.
	var variant: int = _find_variant_for_audio(song, item.audio_path)
	if variant == VARIANT_UNKNOWN:
		return {}

	if not song.has_video_enabled():
		return {}

	# Respect the per-song video toggle, and use the same lag compensation as gameplay
	var latency_msec: float = UserSettings.user_settings.lag_compensation
	if UserSettings.user_settings.per_song_settings.has(song.id):
		var pss := UserSettings.user_settings.per_song_settings[song.id] as HBPerSongSettings
		if not pss.video_enabled:
			return {}
		latency_msec += pss.lag_compensation

	if not _has_video_for_variant(song, variant):
		return {}

	var stream = song.get_video_stream(variant)
	if not stream:
		push_warning("Media Player: Video stream failed to load for: " + song.title)
		return {}

	# Gameplay runs on chart time: audio position + variant_offset (see
	# ShinobuGodotSoundPlaybackOffset), and the video sits at chart time - get_video_offset().
	# The media player only knows the audio position, so fold both into one offset.
	# For the main audio variant_offset is 0, which leaves just the song's video offset.
	var audio_offset_msec: float = song.get_variant_data(variant).variant_offset
	var video_offset_msec: float = song.get_video_offset(variant)

	return {
		"stream": stream,
		"offset": (audio_offset_msec - video_offset_msec) / 1000.0,
		"latency": latency_msec / 1000.0,
	}


# Which of the song's audio files is this?
# -1 = main audio, 0+ = index into song_variants, VARIANT_UNKNOWN = neither.
func _find_variant_for_audio(song: HBSong, audio_path: String) -> int:
	if _is_same_file(song.get_song_audio_res_path(), audio_path):
		return -1
	for i in range(song.song_variants.size()):
		# Variants without their own file only exist in the YouTube cache
		if song.get_variant_data(i).variant_audio.is_empty():
			continue
		if _is_same_file(song.get_variant_audio_res_path(i), audio_path):
			return i
	return VARIANT_UNKNOWN


# Text for the "(...)" after a variant's title: its name from song.json if it has
# one, otherwise the file name ("audio_v0" -> "v0"). Empty for the main audio.
func _get_variant_label(song: HBSong, audio_path: String) -> String:
	var variant: int = _find_variant_for_audio(song, audio_path)
	if variant == -1:
		return ""
	if variant >= 0:
		var variant_name: String = song.get_variant_data(variant).variant_name.strip_edges()
		if not variant_name.is_empty():
			return variant_name
	return _get_variant_file_label(audio_path)


func _get_variant_file_label(audio_path: String) -> String:
	var filename := audio_path.get_file().get_basename().to_lower()
	return "" if filename == "audio" else filename.replace("audio_", "")


# Put variant names on playlist entries that were added without them: ones saved
# as "Title (v0)" before names were supported, and files added through Browse.
# Any other title is left alone.
func _refresh_variant_titles() -> void:
	var songs_by_folder: Dictionary = {}
	for song_id in SongLoader.songs:
		var song = SongLoader.songs[song_id] as HBSong
		var folder: String = song.path.trim_suffix("/").get_file()
		if not songs_by_folder.has(folder):
			songs_by_folder[folder] = song

	for item in playlist.items:
		var song: HBSong = songs_by_folder.get(item.audio_path.get_base_dir().get_file())
		if not song:
			continue
		var label := _get_variant_label(song, item.audio_path)
		if label.is_empty():
			continue
		var old_title := "%s (%s)" % [song.title, _get_variant_file_label(item.audio_path)]
		if item.title == song.title or item.title == old_title:
			item.title = "%s (%s)" % [song.title, label]


# Steam hands out backslash paths on Windows and Godot doesn't, so normalize first
func _is_same_file(a: String, b: String) -> bool:
	if a.is_empty() or b.is_empty():
		return false
	var path_a := ProjectSettings.globalize_path(a).replace("\\", "/").simplify_path()
	var path_b := ProjectSettings.globalize_path(b).replace("\\", "/").simplify_path()
	if OS.get_name() == "Windows":
		return path_a.nocasecmp_to(path_b) == 0
	return path_a == path_b


# Is there a video file for get_video_stream(variant) to open?
func _has_video_for_variant(song: HBSong, variant: int) -> bool:
	if variant >= 0 and not song.get_variant_data(variant).variant_video.is_empty():
		return FileAccess.file_exists(song.get_variant_video_res_path(variant))

	# No video of its own: get_video_stream() falls back to the song's video
	if song.get_song_video_res_path():
		return true
	if not song.youtube_url or not song.use_youtube_for_video:
		return false

	if variant >= 0 and not song.get_variant_data(variant).audio_only:
		# Don't use song.is_cached(variant) here: it says yes to any variant with
		# an audio file, even if its video was never downloaded.
		var data := song.get_variant_data(variant)
		return not data.variant_url.is_empty() and data.is_cached(true)
	return song.is_cached()


func _find_audio_for_song(song: HBSong) -> Array:
	var results: Array = []

	# First try the standard method
	var audio_path = song.get_song_audio_res_path()
	if not audio_path.is_empty() and FileAccess.file_exists(audio_path):
		results.append(audio_path)

	# Scan the song's directory for all audio files
	var song_dir = ProjectSettings.globalize_path(song.path)
	if not DirAccess.dir_exists_absolute(song_dir):
		song_dir = song_dir.get_base_dir()

	if not DirAccess.dir_exists_absolute(song_dir):
		return results

	var dir := DirAccess.open(song_dir)
	if dir == null:
		return results

	# Track what we already have to avoid duplicates
	var seen_paths: Dictionary = {}
	for r in results:
		seen_paths[ProjectSettings.globalize_path(r)] = true

	dir.list_dir_begin()
	while true:
		var fn := dir.get_next()
		if fn == "":
			break
		if dir.current_is_dir():
			continue

		var lower := fn.to_lower()
		if not (lower.ends_with(".ogg") or lower.ends_with(".mp3") or lower.ends_with(".wav")):
			continue

		# Only include files that start with "audio" (audio.ogg, audio_v0.ogg, etc.)
		if not lower.begins_with("audio"):
			continue

		var full_path := song_dir.path_join(fn)
		if seen_paths.has(full_path):
			continue
		seen_paths[full_path] = true

		results.append(ProjectSettings.localize_path(full_path))
	dir.list_dir_end()

	return results


func _on_background_loaded(token: SongAssetLoader.AssetLoadToken):
	var background = token.get_asset(SongAssetLoader.ASSET_TYPES.BACKGROUND)
	if background:
		emit_signal("background_changed", background, false)
	else:
		# No background - signal to use default
		emit_signal("background_changed", null, true)


func _on_playback_paused():
	video_panel.set_paused(true)
	_update_ui_state()
	_highlight_current_item()


func _on_playback_resumed():
	# Same order as gameplay's _on_resumed: unpause, then snap to the audio
	video_panel.set_paused(false)
	video_panel.seek(controller.get_position())
	_update_ui_state()
	_highlight_current_item()


func _on_seeked(position: float):
	video_panel.seek(position)


func _on_playback_stopped():
	video_panel.stop()
	_update_ui_state()
	_highlight_current_item()
	progress_bar.value = 0
	time_current_label.text = "0:00"
	
	# Reset rich presence to main menu
	if HBGame.rich_presence:
		HBGame.rich_presence.notify_at_main_menu()
	
	# Resume background music when we stop
	emit_signal("resume_background_player")


func _on_playback_finished():
	# If the player menu is closed, the song finished out in the menus:
	# hand control back to the normal background music instead of auto-advancing.
	if not is_inside_tree():
		controller.stop()  # emits playback_stopped -> resume_background_player
		return
	# Active menu: auto-advance to the next track as usual.
	var next_item = playlist.get_next()
	if next_item:
		controller.play(next_item)
	else:
		video_panel.stop()
		_update_ui_state()
		_highlight_current_item()


func _on_position_changed(position: float, duration: float):
	if not _seeking:
		progress_bar.max_value = duration
		progress_bar.value = position
		time_current_label.text = _format_time(position)
		time_total_label.text = _format_time(duration)


func _on_volume_changed(volume: float):
	volume_slider.value = volume


func _on_media_load_failed(item, error: String):
	push_warning("Media Player: Failed to load '%s': %s" % [item.get_display_title(), error])


# UI Event Handlers

func _on_play_button_pressed():
	if controller.is_playing():
		controller.pause()
	elif controller.is_paused():
		controller.resume()
	else:
		# Start from current selection or first item
		var item = playlist.get_current()
		if not item and playlist.items.size() > 0:
			item = playlist.set_current(0)
		if item:
			controller.play(item)


func _on_prev_button_pressed():
	# If more than 3 seconds into track, restart; otherwise previous
	if controller.get_position() > 3.0:
		controller.seek(0)
	else:
		var item = playlist.get_previous()
		if item:
			controller.play(item)


func _on_next_button_pressed():
	var item = playlist.get_next()
	if item:
		controller.play(item)


func _on_shuffle_button_pressed():
	playlist.toggle_shuffle()
	_update_ui_state()


func _on_repeat_button_pressed():
	playlist.cycle_repeat()
	_update_ui_state()


func _on_volume_slider_changed(value: float):
	controller.set_volume(value)


func _on_progress_drag_ended(value_changed: bool):
	_seeking = false
	if value_changed:
		controller.seek(progress_bar.value)


func _on_progress_value_changed(value: float):
	if _seeking:
		time_current_label.text = _format_time(value)


func _on_add_files_button_pressed():
	folder_choice_dialog.popup_centered()


# Store official songs data for selection dialog
var _official_songs_data: Array = []

# Store workshop songs data for selection dialog
var _workshop_songs_data: Array = []
var _workshop_audio_paths: Array = []  # parallel to _workshop_songs_data

# Track which selection dialog mode we're in
var _song_dialog_mode: String = "official"

func _on_official_songs_selected():
	folder_choice_dialog.hide()
	_song_dialog_mode = "official"
	
	# Build list of official songs
	_official_songs_data.clear()
	official_songs_list.clear()
	
	for song_id in SongLoader.songs:
		var song = SongLoader.songs[song_id] as HBSong
		# Official songs have paths starting with res://songs
		if song.path.begins_with("res://songs"):
			var audio_path = song.get_song_audio_res_path()
			if not audio_path.is_empty() and FileAccess.file_exists(audio_path):
				# Check if already in playlist
				var already_exists = false
				for item in playlist.items:
					if item.audio_path.get_base_dir().get_file() == song.path.get_file():
						already_exists = true
						break
				
				if not already_exists:
					_official_songs_data.append(song)
					var display_text = "%s - %s" % [song.artist, song.title]
					official_songs_list.add_item(display_text)
	
	if _official_songs_data.is_empty():
		print("[MediaPlayer] No official songs available to add")
		return
	
	# Sort alphabetically by display name
	official_songs_dialog.title = "Add Official Songs"
	official_songs_dialog.popup_centered(Vector2i(700, 500))


func _on_official_songs_confirmed():
	var selected_indices = official_songs_list.get_selected_items()
	if selected_indices.is_empty():
		return
	
	var source_data = _official_songs_data if _song_dialog_mode == "official" else _workshop_songs_data
	
	var added_count = 0
	for idx in selected_indices:
		if idx >= source_data.size():
			continue
		var song = source_data[idx] as HBSong
		var audio_path: String
		if _song_dialog_mode == "workshop":
			audio_path = _workshop_audio_paths[idx]
		else:
			audio_path = song.get_song_audio_res_path()
		if audio_path.is_empty():
			continue
		
		var item = MediaItem.from_file(audio_path)
		item.title = song.title
		item.artist = song.artist
		# Append variant info to title if it's a variant
		if _song_dialog_mode == "workshop":
			var variant_label = _get_variant_label(song, audio_path)
			if not variant_label.is_empty():
				item.title = "%s (%s)" % [song.title, variant_label]
		playlist.add_item(item)
		added_count += 1
	
	if added_count > 0:
		_rebuild_playlist_ui()
		playlist.save()
		print("[MediaPlayer] Added %d %s songs" % [added_count, _song_dialog_mode])
	
	# Reset dialog title
	official_songs_dialog.title = "Add Songs"


func _on_select_all_official():
	for i in range(official_songs_list.item_count):
		official_songs_list.select(i, false)


func _on_select_none_official():
	official_songs_list.deselect_all()


func _on_editor_folder_selected():
	folder_choice_dialog.hide()
	var editor_path = ProjectSettings.globalize_path("user://editor_songs")
	file_dialog.current_dir = editor_path
	file_dialog.popup_centered_ratio(0.7)


func _on_workshop_folder_selected():
	folder_choice_dialog.hide()
	_song_dialog_mode = "workshop"

	# Build list of workshop songs from SongLoader
	_workshop_songs_data.clear()
	_workshop_audio_paths.clear()
	official_songs_list.clear()

	for song_id in SongLoader.songs:
		var song = SongLoader.songs[song_id] as HBSong

		# Include songs that come from UGC or are not built-in/editor songs
		var is_workshop: bool = song.comes_from_ugc()
		if not is_workshop:
			# Also check if this song lives outside built-in and editor paths
			var spath: String = song.path
			if spath.begins_with("res://songs") or spath.begins_with("user://editor_songs"):
				continue
			# If it has a UGC service name, it's workshop
			if song.ugc_service_name == "":
				continue

		var audio_paths = _find_audio_for_song(song)
		if audio_paths.is_empty():
			print("[MediaPlayer] Skipping %s - no audio found in: %s" % [song.title, song.path])
			continue

		# Check which audio files are already in the playlist
		var song_folder = song.path.trim_suffix("/").get_file()
		var existing_audio: Dictionary = {}
		for item in playlist.items:
			if item.audio_path.get_base_dir().get_file() == song_folder:
				existing_audio[item.audio_path] = true

		for ap in audio_paths:
			if existing_audio.has(ap):
				continue

			_workshop_songs_data.append(song)
			_workshop_audio_paths.append(ap)

			# Build display name with the variant's name if needed
			var display_text = "%s - %s" % [song.artist, song.title]
			var variant_label = _get_variant_label(song, ap)
			if not variant_label.is_empty():
				display_text += " (%s)" % variant_label
			official_songs_list.add_item(display_text)

	if _workshop_songs_data.is_empty():
		print("[MediaPlayer] No workshop songs available to add")
		return

	official_songs_dialog.title = "Add Workshop Songs"
	official_songs_dialog.popup_centered(Vector2i(900, 500))


func _on_folder_choice_browse():
	# "Browse..." button - just open file dialog at current/default location
	file_dialog.popup_centered_ratio(0.7)


func _get_workshop_path() -> String:
	# Try to find Steam workshop content folder for Project Heartbeat
	# App ID is 1216230
	var possible_paths = []
	
	if OS.get_name() == "Windows":
		# Common Steam install locations on Windows
		possible_paths = [
			"C:/Program Files (x86)/Steam/steamapps/workshop/content/1216230",
			"C:/Program Files/Steam/steamapps/workshop/content/1216230",
			"D:/Steam/steamapps/workshop/content/1216230",
			"D:/SteamLibrary/steamapps/workshop/content/1216230",
			"E:/Steam/steamapps/workshop/content/1216230",
			"E:/SteamLibrary/steamapps/workshop/content/1216230",
		]
	elif OS.get_name() == "Linux":
		var home = OS.get_environment("HOME")
		possible_paths = [
			home + "/.steam/steam/steamapps/workshop/content/1216230",
			home + "/.local/share/Steam/steamapps/workshop/content/1216230",
		]
	elif OS.get_name() == "macOS":
		var home = OS.get_environment("HOME")
		possible_paths = [
			home + "/Library/Application Support/Steam/steamapps/workshop/content/1216230",
		]
	
	for path in possible_paths:
		if DirAccess.dir_exists_absolute(path):
			return path
	
	# Fallback - return empty and let user navigate
	return ""


func _on_new_playlist_button_pressed():
	new_playlist_line_edit.text = ""
	new_playlist_dialog.popup_centered()
	new_playlist_line_edit.grab_focus()


func _on_new_playlist_confirmed():
	var new_name = new_playlist_line_edit.text.strip_edges()
	if new_name.is_empty():
		return
	
	# Sanitize name for filesystem
	new_name = new_name.replace("/", "_").replace("\\", "_").replace(":", "_")
	
	# Save current playlist first
	playlist.save()
	
	# Stop playback when switching playlists
	controller.stop()
	
	# Create new playlist
	playlist = MediaPlaylist.new(new_name)
	playlist.save()
	
	# Remember this playlist for next time
	_save_last_playlist_name(new_name)
	
	_rebuild_playlist_ui()
	_update_ui_state()
	_update_now_playing(null)


func _on_choose_playlist_button_pressed():
	# Populate the playlist list
	choose_playlist_list.clear()
	
	var playlists = _get_available_playlists()
	for pl_name in playlists:
		choose_playlist_list.add_item(pl_name)
	
	# Select current playlist
	var current_idx = playlists.find(playlist.name)
	if current_idx >= 0:
		choose_playlist_list.select(current_idx)
	
	choose_playlist_dialog.popup_centered()
	choose_playlist_list.grab_focus()


func _on_choose_playlist_confirmed():
	var selected_items = choose_playlist_list.get_selected_items()
	if selected_items.is_empty():
		return
	
	var selected_name = choose_playlist_list.get_item_text(selected_items[0])
	if selected_name == playlist.name:
		return  # Same playlist, no change needed
	
	# Save current playlist first
	playlist.save()
	
	# Stop playback when switching playlists
	controller.stop()
	
	# Load selected playlist
	playlist = MediaPlaylist.load_playlist(selected_name)
	
	# Remember this playlist for next time
	_save_last_playlist_name(selected_name)
	
	_rebuild_playlist_ui()
	_update_ui_state()
	_update_now_playing(null)


func _get_available_playlists() -> Array:
	var playlists = []
	var dir = DirAccess.open("user://media_playlists")
	if dir:
		dir.list_dir_begin()
		var file_name = dir.get_next()
		while file_name != "":
			if not dir.current_is_dir() and file_name.ends_with(".json"):
				playlists.append(file_name.get_basename())
			file_name = dir.get_next()
		dir.list_dir_end()
	
	# Ensure default is always available
	if not "default" in playlists:
		playlists.insert(0, "default")
	
	playlists.sort()
	return playlists


const SETTINGS_PATH = "user://media_playlists/settings.cfg"

func _save_last_playlist_name(playlist_name: String):
	var config = ConfigFile.new()
	config.set_value("media_player", "last_playlist", playlist_name)
	config.save(SETTINGS_PATH)


func _load_last_playlist_name() -> String:
	var config = ConfigFile.new()
	var err = config.load(SETTINGS_PATH)
	if err == OK:
		return config.get_value("media_player", "last_playlist", MediaPlaylist.DEFAULT_PLAYLIST_NAME)
	return MediaPlaylist.DEFAULT_PLAYLIST_NAME


func _on_play_in_game_button_pressed():
	var current_item = playlist.get_current()
	if not current_item:
		return
	
	# Get the folder name from our audio path
	var song_folder = current_item.audio_path.get_base_dir().get_file()
	var hb_song: HBSong = null
	
	for song_id in SongLoader.songs:
		var song = SongLoader.songs[song_id] as HBSong
		var song_path_folder = song.path.trim_suffix("/").get_file()
		if song_path_folder == song_folder:
			hb_song = song
			break
	
	if not hb_song:
		push_warning("Media Player: Could not find matching game song for: " + current_item.audio_path)
		return
	
	# Get the first available difficulty
	var difficulty = ""
	if hb_song.charts.size() > 0:
		difficulty = hb_song.charts.keys()[0]
	
	if difficulty.is_empty():
		push_warning("Media Player: Song has no charts: " + hb_song.title)
		return
	
	# Keep the media player's audio playing into the pre-game screen if it's already
	# playing. It gets stopped automatically when the chart begins loading
	# (_on_loading_begun in MainMenu). If nothing is playing in the media player,
	# fall back to the old behavior and let the background player preview the song.
	if controller.is_playing():
		_launching_to_game = true
	else:
		controller.stop()
		emit_signal("play_song_in_background", hb_song)
		_launching_to_game = true
	
	# Launch the game
	change_to_menu("pre_game", false, {"song": hb_song, "difficulty": difficulty})


func _on_files_selected(paths: PackedStringArray):
	for path in paths:
		var item = MediaItem.from_file(path)
		playlist.add_item(item)
	
	_rebuild_playlist_ui()
	playlist.save()


func _on_playlist_item_selected(index: int):
	var item = playlist.set_current(index)
	if item:
		controller.play(item)


func _on_playlist_item_removed(index: int):
	playlist.remove_at(index)
	_rebuild_playlist_ui()
	playlist.save()


# Allow drag and drop reordering from playlist items
func move_playlist_item(from_index: int, to_index: int):
	playlist.move_item(from_index, to_index)
	_rebuild_playlist_ui()
	playlist.save()


# Input handling
func _unhandled_input(event: InputEvent):
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		change_to_menu("main_menu")
	elif event.is_action_pressed("gui_accept"):
		get_viewport().set_input_as_handled()
		_on_play_button_pressed()
