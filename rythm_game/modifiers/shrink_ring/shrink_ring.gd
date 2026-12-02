extends HBModifier
class_name ShrinkRingModifier

# Static vars preserve the user's real use_shrink_ring value across the
# modifier lifecycle. Because the underlying setting is a bool (both true and
# false are valid states), we can't use an in-band sentinel the way Giant Notes
# does with note_size = -1.0. Instead we track "have we saved yet?" separately.
static var _has_saved: bool = false
static var _saved_use_shrink_ring: bool = false

func _init() -> void:
	disables_video = false
	processing_notes = false

# Called by PreGameScreen when the modifier is added to the list
static func on_modifier_added() -> void:
	if not _has_saved:
		_saved_use_shrink_ring = UserSettings.user_settings.use_shrink_ring
		_has_saved = true
	UserSettings.user_settings.use_shrink_ring = true

# Called by PreGameScreen when the modifier is removed from the list
static func on_modifier_removed() -> void:
	if _has_saved:
		UserSettings.user_settings.use_shrink_ring = _saved_use_shrink_ring
	_has_saved = false

func _pre_game(song: HBSong, game: HBRhythmGame) -> void:
	# Capture the original if we haven't already (e.g. modifier was in saved game_info)
	if not _has_saved:
		_saved_use_shrink_ring = UserSettings.user_settings.use_shrink_ring
		_has_saved = true
	UserSettings.user_settings.use_shrink_ring = true

	if not game.is_connected("restarting", Callable(self, "_on_restart")):
		game.connect("restarting", Callable(self, "_on_restart"))

func _post_game(song: HBSong, game: HBRhythmGame) -> void:
	# Restore the original value but keep _has_saved intact so that
	# on_modifier_removed can still restore if needed
	if _has_saved:
		UserSettings.user_settings.use_shrink_ring = _saved_use_shrink_ring
	if game and game.is_connected("restarting", Callable(self, "_on_restart")):
		game.disconnect("restarting", Callable(self, "_on_restart"))

func _on_restart() -> void:
	UserSettings.user_settings.use_shrink_ring = true

static func get_modifier_name():
	return "Shrink Ring"

func get_modifier_list_name():
	return "Shrink Ring"

static func get_modifier_description():
	return "Replaces the timing bar with a ring that contracts toward the note target. For charts authored to support it. Leaderboard legal."

static func get_modifier_settings_class() -> Script:
	return HBSerializable

static func get_option_settings() -> Dictionary:
	return {}

static func get_incompatible_modifiers() -> Array:
	return []

static func is_leaderboard_legal() -> bool:
	return true
