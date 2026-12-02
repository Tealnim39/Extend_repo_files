extends HBModifier
class_name GiantNotesModifier

const TARGET_NOTE_SIZE := 1.8

# Static var preserves the user's real note_size across the modifier lifecycle.
# Only cleared when the modifier is explicitly removed via PreGameScreen.
static var _saved_note_size: float = -1.0

func _init() -> void:
	disables_video = false
	processing_notes = false

# Called by PreGameScreen when the modifier is added to the list
static func on_modifier_added() -> void:
	if _saved_note_size < 0.0:
		_saved_note_size = UserSettings.user_settings.note_size
	UserSettings.user_settings.note_size = TARGET_NOTE_SIZE

# Called by PreGameScreen when the modifier is removed from the list
static func on_modifier_removed() -> void:
	if _saved_note_size >= 0.0:
		UserSettings.user_settings.note_size = _saved_note_size
	_saved_note_size = -1.0

func _pre_game(song: HBSong, game: HBRhythmGame) -> void:
	# Capture the original if we haven't already (e.g. modifier was in saved game_info)
	if _saved_note_size < 0.0:
		_saved_note_size = UserSettings.user_settings.note_size
	UserSettings.user_settings.note_size = TARGET_NOTE_SIZE

	if not game.is_connected("restarting", Callable(self, "_on_restart")):
		game.connect("restarting", Callable(self, "_on_restart"))

func _post_game(song: HBSong, game: HBRhythmGame) -> void:
	# Restore the original note size but keep _saved_note_size intact
	# so that on_modifier_removed can still restore if needed
	if _saved_note_size >= 0.0:
		UserSettings.user_settings.note_size = _saved_note_size
	if game and game.is_connected("restarting", Callable(self, "_on_restart")):
		game.disconnect("restarting", Callable(self, "_on_restart"))

func _on_restart() -> void:
	UserSettings.user_settings.note_size = TARGET_NOTE_SIZE

static func get_modifier_name():
	return "Giant Notes"

func get_modifier_list_name():
	return "Giant Notes"

static func get_modifier_description():
	return "Sets the note size to 1.8 for a larger target. Leaderboard legal."

static func get_modifier_settings_class() -> Script:
	return HBSerializable

static func get_option_settings() -> Dictionary:
	return {}

static func get_incompatible_modifiers() -> Array:
	return ["tiny_notes"]

static func is_leaderboard_legal() -> bool:
	return true
