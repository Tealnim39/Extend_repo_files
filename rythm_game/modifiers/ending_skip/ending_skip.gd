extends HBModifier
class_name EndingSkipModifier

const EndingSkipSettings := preload("res://rythm_game/modifiers/ending_skip/ending_skip_settings.gd")

# The metadata key that marks where the outro begins.
const MARKER_KEY := "Ending Skip"

var _game: HBRhythmGame = null

# Time (ms) at which the outro begins, taken from the "Ending Skip" metadata
# point. -1 means no marker was found in this chart, so the modifier stays inert.
var _outro_start_ms: int = -1

# Guards so we only ever fire the finish a single time per play.
var _skip_fired: bool = false

# UI — driven via the skin component group, mirroring how HeartbeatRhythmGameUI
# drives the intro prompt. The HBUISkipOutroIndicator auto-joins this group in
# its _ready (HBUIComponent.add_to_group(get_component_id())), so we just
# broadcast appear/disappear to it.
const OUTRO_INDICATOR_GROUP := "skip_outro_indicator"
var _prompt_visible: bool = false

func _init() -> void:
	disables_video = false
	processing_notes = false
	modifier_settings = get_modifier_settings_class().new()

# ─────────────────────────────────────────────
# Marker parsing
# ─────────────────────────────────────────────

func _preprocess_timing_points(points: Array) -> Array:
	# Mirrors Technical Zone's marker scan. Reads the key out of point.meta the
	# same way TZ does (see verification note in chat — the HBMetadata class
	# exposes .key directly, but TZ reads point.meta.get("key"), so we follow
	# the proven shipping path here).
	_outro_start_ms = -1
	for point in points:
		if not (point is HBTimingPoint):
			continue
		if point._class_name != "HBMetadata":
			continue
		var k: String = str(point.meta.get("key", ""))
		if k == MARKER_KEY:
			_outro_start_ms = point.time
			break
	return points

# ─────────────────────────────────────────────
# Lifecycle
# ─────────────────────────────────────────────

func _pre_game(song: HBSong, game: HBRhythmGame) -> void:
	_game = game
	_skip_fired = false
	_prompt_visible = false

	if not _game.is_connected("time_changed", Callable(self, "_on_time_changed")):
		_game.connect("time_changed", Callable(self, "_on_time_changed"))
	if not _game.is_connected("restarting", Callable(self, "_on_restart")):
		_game.connect("restarting", Callable(self, "_on_restart"))

	# Indicator starts hidden; the outro window will reveal it.
	_hide_prompt()

func _post_game(song: HBSong, game: HBRhythmGame) -> void:
	if _game:
		if _game.is_connected("time_changed", Callable(self, "_on_time_changed")):
			_game.disconnect("time_changed", Callable(self, "_on_time_changed"))
		if _game.is_connected("restarting", Callable(self, "_on_restart")):
			_game.disconnect("restarting", Callable(self, "_on_restart"))
	_game = null
	_skip_fired = false
	_hide_prompt()

func _on_restart() -> void:
	_skip_fired = false
	_hide_prompt()

# ─────────────────────────────────────────────
# Outro window + skip trigger
# ─────────────────────────────────────────────

func _on_time_changed(time_sec: float) -> void:
	if _game == null or _game.editing or _game.previewing:
		return
	if _game.game_mode not in [HBRhythmGameBase.GAME_MODE.NORMAL, HBRhythmGameBase.GAME_MODE.AUTOPLAY]:
		return
	if _outro_start_ms < 0 or _skip_fired:
		return

	var time_ms: int = int(time_sec * 1000.0)

	# Are we inside the outro window (past the marker)?
	var in_outro := time_ms >= _outro_start_ms

	# Show / hide the prompt as we cross the boundary.
	if in_outro and not _prompt_visible:
		_show_prompt()
	elif not in_outro and _prompt_visible:
		_hide_prompt()

	if not in_outro:
		return

	# Detect the same ↑+← combo intro skip uses. Mirrors the strength checks in
	# RhythmGameBase._check_intro_skip to avoid sticky-trigger false positives.
	if not _combo_pressed():
		return

	_fire_skip()

func _combo_pressed() -> bool:
	if not Input.is_action_pressed("note_up") or not Input.is_action_pressed("note_left"):
		return false
	var up_strength := Input.get_action_raw_strength("note_up")
	var left_strength := Input.get_action_raw_strength("note_left")
	if up_strength < 0.5 or left_strength < 0.5:
		return false
	return true

func _fire_skip() -> void:
	_skip_fired = true
	_hide_prompt()
	# Trigger the game's normal end-of-song flow early. _on_game_finished emits
	# song_cleared, which the controller already wires to the fade-to-black +
	# results transition. The _finished guard inside it prevents a second fire
	# when the playhead later reaches the real end_time.
	_game._on_game_finished()

# ─────────────────────────────────────────────
# Prompt UI — drives the HBUISkipOutroIndicator skin component via its group,
# the same way HeartbeatRhythmGameUI drives the intro indicator. The component
# is placed in the skin and auto-joins OUTRO_INDICATOR_GROUP in its _ready, so
# we only broadcast appear/disappear; we never construct or own the node.
# ─────────────────────────────────────────────

func _hide_prompt() -> void:
	if not _game:
		return
	# disappear() runs the slide-out tween and hides itself at the end.
	_game.get_tree().call_group(OUTRO_INDICATOR_GROUP, "disappear")
	_prompt_visible = false

func _show_prompt() -> void:
	print("outro indicators: ", _game.get_tree().get_nodes_in_group(OUTRO_INDICATOR_GROUP).size())
	if not _game:
		return
	_game.get_tree().call_group(OUTRO_INDICATOR_GROUP, "appear")
	_prompt_visible = true

# ─────────────────────────────────────────────
# Modifier metadata
# ─────────────────────────────────────────────

static func get_modifier_name():
	return TranslationServer.tr("Ending Skip", &"Ending Skip modifier name")

func get_modifier_list_name():
	return get_modifier_name()

static func get_modifier_description():
	return TranslationServer.tr(
		"Enables Ending Skip for ES charts. Leaderboard legal.",
		&"Ending Skip modifier description"
	)

static func get_modifier_settings_class() -> Script:
	return EndingSkipSettings

static func get_option_settings() -> Dictionary:
	return {}

static func is_leaderboard_legal() -> bool:
	# Ending Skip only skips the post-song outro; it doesn't change anything
	# about how the chart is played or scored, so it's leaderboard legal.
	return true
