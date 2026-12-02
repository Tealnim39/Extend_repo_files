extends Control

const LOG_NAME = "EditorRhythmGamePopup"
# Video sync tuning. The preview video clock free-runs and drifts ~0.2%/sec against
# the audio clock on Godot 4.6. Instead of yanking the video back with a hard seek
# (which causes the visible freeze-and-snap), we gently nudge its playback speed so
# it slides back into sync. A hard seek is kept only as a safety net for large jumps.
const VIDEO_HARD_SEEK_THRESHOLD := 0.60 # 600ms - only snap if drift gets this absurd (decode stall, big scrub). Kept well above the deadband. TUNE.
const VIDEO_SYNC_DEADBAND := 0.30 # 300ms - leave the video speed completely alone for drift under this. It's background video, so even this much desync is invisible, while leaving the speed untouched keeps slow pans smooth. Push higher if pans still jump. TUNE.
const VIDEO_SYNC_GAIN := 2.0 # how hard to nudge speed per second of drift past the deadband. Higher = faster, more aggressive. TUNE.
const VIDEO_SYNC_MAX_ADJUST := 0.08 # clamp the speed nudge to ±8% so it stays imperceptible. TUNE.
const VIDEO_SYNC_SMOOTHING := 2.5 # how fast the speed nudge is allowed to change. Lower = smoother motion (good for slow pans), but slower to correct. TUNE.

@onready var rhythm_game = HBRhythmGame.new()
@onready var quit_button = get_node("HBoxContainer/QuitButton")
@onready var restart_button = get_node("HBoxContainer/RestartButton")
@onready var rhythm_game_ui = get_node("RhythmGame")
@onready var stats_label = get_node("ExtraUI/HBoxContainer/StatsLabel")
@onready var video_player = get_node("%VideoStreamPlayer")
@onready var video_player_panel = get_node("%VideoPlayerPanel")
@onready var background_texture = get_node("%BackgroundTextureRect")
@onready var visualizer = get_node("%Visualizer")
@onready var autoplay_checkbox: CheckBox = get_node("%AutoplayCheckbox")
signal quit

var playback_speed := 1.0
var pitch_shift_effect: ShinobuPitchShiftEffect = Shinobu.instantiate_pitch_shift()

var _last_time = 0.0
var _video_speed_adjust := 0.0 # smoothed video speed correction, eased toward its target each frame

var stats_latency_sum = 0
var stats_passed_notes = 0
var stats_total_notes = 0
var stats_diffs = []
var last_notes = []

var selected_variant := -1

func _init():
	name = "EditorRhythmGamePopup"

func play_song_from_position(song: HBSong, chart: HBChart, difficulty: String, time: float, enable_bg: bool, enable_video: bool):
	var volume = db_to_linear(SongDataCache.get_song_volume_offset(song) * song.volume)
	if rhythm_game.current_song != song:
		rhythm_game_ui._on_song_set(song, difficulty)
	rhythm_game.audio_playback.volume = volume
	if rhythm_game.voice_audio_playback:
		rhythm_game.voice_audio_playback.volume = volume
	
	rhythm_game.timing_changes = song.timing_changes
	rhythm_game.set_chart(chart)
	
	rhythm_game.seek(time * 1000.0)
	
	rhythm_game.set_process_input(true)
	rhythm_game.seek_new(time * 1000.0, true)
	rhythm_game.game_input_manager.set_process_input(true)
	set_process_unhandled_input(true)
	
	reset_stats()
	_last_time = time
	
	# Set metadata
	get_tree().call_group(HBRhythmGameUI.DIFFICULTY_LABEL_GROUP, "set_difficulty", difficulty)
	get_tree().call_group(HBRhythmGameUI.SONG_TITLE_GROUP, "set_song", song, SongAssetLoader.AssetLoadToken.new(), selected_variant)
	get_tree().call_group(HBRhythmGameUI.DIFFICULTY_LABEL_GROUP, "set_modifiers_name_list", ["Test Play"])
	
	get_tree().call_group(HBRhythmGameUI.SKIP_INTRO_INDICATOR_GROUP, "hide")
	
	# Calculate intro skip
	if song.allows_intro_skip and not rhythm_game.disable_intro_skip:
		if rhythm_game.earliest_note_time / 1000.0 > song.intro_skip_min_time:
			get_tree().call_group(HBRhythmGameUI.SKIP_INTRO_INDICATOR_GROUP, "appear")
		else:
			Log.log(self, "Disabling intro skip")
	
	# Set lyrics
	rhythm_game_ui.lyrics_view.set_phrases(song.lyrics)
	
	# Load video
	video_player_panel.hide()
	video_player.hide()
	
	if enable_video and song.has_video_enabled():
		var stream = song.get_video_stream(selected_variant)
		if stream:
			video_player_panel.show()
			video_player.show()
			background_texture.hide()
			video_player.stream = stream
			video_player.play()
			
			video_player.offset = -song.get_video_offset(selected_variant) / 1000.0
			video_player.set_stream_position(time)
			
			if visualizer and UserSettings.user_settings.visualizer_enabled:
				visualizer.visible = UserSettings.user_settings.use_visualizer_with_video
			
		else:
			Log.log(self, "Video Stream failed to load")
	
	rhythm_game.start()
	
	show()

func set_song(song: HBSong, difficulty: String, assets: SongAssetLoader.AssetLoadToken, variant := -1):
	rhythm_game.set_song_assets(song, difficulty, assets)
	var bg := assets.get_asset(SongAssetLoader.ASSET_TYPES.BACKGROUND)
	background_texture.material = null
	if bg is DIVASpriteSet.DIVASprite:
		bg.notify_visible()
		background_texture.material = bg.get_fallback_material()
	background_texture.texture = bg
	selected_variant = variant

func _ready():
	quit_button.connect("pressed", Callable(self, "_on_quit_button_pressed"))
	restart_button.connect("pressed", Callable(self, "_on_restart_button_pressed"))
	rhythm_game.connect("note_judged", Callable(self, "_on_note_judged"))
	
	connect("resized", Callable(self, "set_game_size"))
	
	add_child(rhythm_game)
	
	rhythm_game.set_game_ui(rhythm_game_ui)
	rhythm_game.set_game_input_manager(HeartbeatInputManager.new())
	
	rhythm_game_ui.hide_intro_skip()
	rhythm_game.health_system_enabled = false
	
	rhythm_game.game_input_manager.set_process_input(false)
	rhythm_game.set_process_input(false)
	set_process_unhandled_input(false)
	autoplay_checkbox.connect("toggled", Callable(self, "_on_autoplay_toggled"))

func _on_autoplay_toggled(autoplay: bool):
	rhythm_game.game_mode = HBRhythmGame.GAME_MODE.AUTOPLAY if autoplay else HBRhythmGame.GAME_MODE.NORMAL

func _unhandled_input(event):
	if event.is_action_pressed("contextual_option"):
		_on_restart_button_pressed()
	
func _on_restart_button_pressed():
	rhythm_game.restart()
	rhythm_game.seek_new(_last_time * 1000.0, true)
	rhythm_game.start()
	
	video_player.set_stream_position(_last_time)
	
	call_deferred("reset_stats")

func _on_quit_button_pressed():
	rhythm_game.set_process_input(false)
	rhythm_game.game_input_manager.set_process_input(false)
	rhythm_game.pause_game()
	
	set_process_unhandled_input(false)
	
	hide()
	emit_signal("quit")

func set_game_size():
	rhythm_game.size = size
	
	if is_instance_valid(visualizer):
		visualizer.size = size
	
	background_texture.size = size
	
	video_player_panel.size = size
	rescale_video_player()

func rescale_video_player():
	var video_texture = video_player.get_video_texture()
	
	if video_texture:
		var video_size = video_texture.get_size()
		var video_ar = video_size.x / video_size.y
		
		var new_size_x = size.y * video_ar
		if new_size_x <= size.x:
			# side black bars (or none)
			video_player.size = Vector2(new_size_x, size.y)
		else:
			# bottom and top black bars
			video_player.size = Vector2(size.x, size.x / video_ar)
		
		# Center that shit
		video_player.position.x = (size.x - video_player.size.x) / 2.0
		video_player.position.y = (size.y - video_player.size.y) / 2.0

func reset_stats():
	stats_latency_sum = 0
	stats_passed_notes = 0
	stats_total_notes = 0
	stats_diffs = []
	last_notes = []
	update_stats_label()


func _process(delta):
	# Keep the free-running editor preview video locked to the playhead (time_msec).
	# Old approach hard-seeked whenever drift passed a threshold -> visible freeze-and-snap.
	# This approach rate-matches: nudge the video slightly slower when it's ahead, slightly
	# faster when it's behind, so it slides back into sync with no seek and no snap.
	# IMPORTANT: the nudge is *eased in* (not applied instantly) so the playback speed stays
	# near-constant. Slow smooth pans (e.g. the piano) hitch if the speed twitches frame to
	# frame, so we let the correction change gradually instead of chasing every reading.
	# A hard seek only fires if something knocks it way out of sync.
	if video_player.visible and rhythm_game.audio_playback and rhythm_game.audio_playback.is_playing():
		var target: float = rhythm_game.time_msec / 1000.0
		var diff: float = video_player.stream_position - target # + = video is ahead of the chart
		if absf(diff) > VIDEO_HARD_SEEK_THRESHOLD:
			# Way out of sync (restart, big scrub). Snap once, then resume normal speed.
			video_player.set_stream_position(target)
			_video_speed_adjust = 0.0
			video_player.speed_scale = playback_speed
		else:
			# Within the deadband, leave the speed completely alone so the video runs at its
			# true constant rate (smooth pans). Only correct for the amount of drift PAST the
			# deadband, so the correction kicks in gently and only when the gap is big enough
			# to actually look wrong.
			var target_adjust: float = 0.0
			var over: float = absf(diff) - VIDEO_SYNC_DEADBAND
			if over > 0.0:
				var corrective: float = signf(diff) * over # only the excess past the deadband
				target_adjust = clampf(-VIDEO_SYNC_GAIN * corrective, -VIDEO_SYNC_MAX_ADJUST, VIDEO_SYNC_MAX_ADJUST)
			# Ease toward the target (0 inside the band) so the speed never jumps. This is what
			# keeps the pan smooth: most of the time it's gently relaxing back to true speed.
			_video_speed_adjust = lerp(_video_speed_adjust, target_adjust, clampf(VIDEO_SYNC_SMOOTHING * delta, 0.0, 1.0))
			video_player.speed_scale = playback_speed * (1.0 + _video_speed_adjust)


func update_stats_label():
	var passed_percentage = 0.0
	var avg_latency = 0.0
	
	for i in range(last_notes.size()-1, -1, -1):
		var n_time = last_notes[i]
		if n_time < (rhythm_game.time_msec) - 1000:
			last_notes.remove_at(i)
	
	if stats_total_notes > 0 :
		passed_percentage = stats_passed_notes / float(stats_total_notes) * 100.0
	
	avg_latency = 0.0
	if stats_passed_notes:
		avg_latency = stats_latency_sum / float(stats_passed_notes)
	
	var section = rhythm_game.get_section_at_time(rhythm_game.time_msec)
	var current_speed = rhythm_game.get_note_speed_at_time(rhythm_game.time_msec)
	var current_bpm = 0.0
	var current_time_sig = "4/4"
	for timing_change in rhythm_game.timing_changes:
		if timing_change.time > rhythm_game.time_msec:
			break
		
		current_bpm = timing_change.bpm
		current_time_sig = "%d/%d" % [timing_change.time_signature.numerator, timing_change.time_signature.denominator]
	
	stats_label.text = "Game info:\n"
	stats_label.text += ('"%s"\n' % section.name) if section else ""
	stats_label.text += "BPM: %.*f\n" % [0 if round(current_bpm) == current_bpm else 2, current_bpm]
	stats_label.text += "Time sig: %s\n" % current_time_sig
	stats_label.text += "Note speed: %.*fBPM\n" % [0 if round(current_speed) == current_speed else 2, current_speed]
	stats_label.text += "NPS: %d\n" % last_notes.size()
	
	stats_label.text += "\nAccuracy:\n"
	stats_label.text += "Notes hit: %d/%d (%.2f %%)\n" % [stats_passed_notes, stats_total_notes, passed_percentage]
	stats_label.text += "Avg. latency: %.0f ms\n" % avg_latency


func _on_note_judged(judgement_info):
	var judgement = judgement_info.judgement
	var target_time = judgement_info.target_time
	stats_total_notes += 1
	last_notes.append(target_time)
	if judgement >= HBJudge.JUDGE_RATINGS.FINE and not judgement_info.wrong:
		stats_passed_notes += 1
		stats_latency_sum += judgement_info.time-judgement_info.target_time
	update_stats_label()

func set_velocity(value: float, correction: bool):
	playback_speed = value
	
	rhythm_game.audio_playback.set_pitch_scale(playback_speed)
	if rhythm_game.voice_audio_playback:
		rhythm_game.voice_audio_playback.set_pitch_scale(playback_speed)
	
	if correction:
		pitch_shift_effect.pitch_scale = 1.0 / playback_speed
	else:
		pitch_shift_effect.pitch_scale = 1.0
	
	if not is_equal_approx(pitch_shift_effect.pitch_scale, 1.0):
		add_pitch_effect()
	else:
		remove_pitch_effect()
	video_player.speed_scale = playback_speed
	
func add_pitch_effect():
	HBGame.spectrum_analyzer.connect_to_effect(pitch_shift_effect)
	pitch_shift_effect.connect_to_endpoint()
func remove_pitch_effect():
	HBGame.spectrum_analyzer.connect_to_endpoint()

func _notification(what: int) -> void:
	match what:
		NOTIFICATION_ENTER_TREE:
			get_window().content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
			set_game_size.call_deferred()
		NOTIFICATION_EXIT_TREE:
			get_window().content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
