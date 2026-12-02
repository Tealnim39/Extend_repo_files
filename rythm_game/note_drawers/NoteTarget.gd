extends Node2D

class_name NoteTarget

# How large the shrink ring starts, relative to the target size.
# 1.0 == same size as the target, so anything above 1.0 starts bigger and
# contracts down onto it. Tune to taste.
const SHRINK_START_SCALE := 2.0

var arm_position = 0: set = set_arm_position
var arm2_position = 0: set = set_arm2_position

@onready var progress_circle_rect = get_node("Node2D/TextureRect")

# Safe read: returns false if the setting hasn't been added to UserSettings yet,
# so this file never hard-errors before the flag exists.
func _is_shrink_mode() -> bool:
	return UserSettings.user_settings.get("use_shrink_ring") == true

# Set a ring up as a centered, un-rotated shrink ring and drive its scale from
# the note's remaining-time value (0 -> 1): large at spawn, contracting to
# target size at hit-time. Works on either ring ($TimingArm for the head,
# $TimingArm2 for a sustain's tail).
func _apply_shrink_to(ring: Node, value) -> void:
	ring.centered = true
	ring.offset = Vector2.ZERO
	ring.rotation_degrees = 0
	ring.self_modulate.a = 1.0
	var t := clamp(value, 0.0, 1.0)
	var s: float = lerp(SHRINK_START_SCALE, 1.0, t)
	ring.scale = Vector2.ONE * s

func set_arm_position(value):
	arm_position = value
	if _is_shrink_mode():
		_apply_shrink_to($TimingArm, value)
	elif UserSettings.user_settings.use_timing_arm:
		$TimingArm.rotation_degrees = 360 * value
	else:
		if arm2_position == 0.0:
			progress_circle_rect.value = arm_position
			progress_circle_rect.self_modulate.a = arm_position

func set_arm2_position(value):
	arm2_position = value
	if _is_shrink_mode():
		# Second shrink ring - the sustain's tail. $TimingArm2 is only made
		# visible for sustains in set_note_type, so driving it here is harmless
		# for every other note type (it stays hidden).
		_apply_shrink_to($TimingArm2, value)
		return
	if UserSettings.user_settings.use_timing_arm:
		$TimingArm2.rotation_degrees = 360 * value
	else:
		if arm2_position != 0.0:
			progress_circle_rect.value = arm2_position
			progress_circle_rect.self_modulate.a = arm2_position

func _ready():
	$TimingArm.texture = ResourcePackLoader.get_graphic("timing_arm.png")
	$TimingArm2.texture = ResourcePackLoader.get_graphic("timing_arm.png")

func set_note_type(note_data: HBBaseNote, multi = false, blue=false):
	# set the texture to the correct one
	$Sprite2D.scale = Vector2.ONE
	if note_data.get_serialized_type() == "SustainNote":
		$Sprite2D.texture = HBNoteData.get_note_graphic(note_data.note_type, "sustain_note_target")
	elif note_data.get_serialized_type() == "DoubleNote":
		$Sprite2D.texture = HBNoteData.get_note_graphic(note_data.note_type, "double_note_target")
	else:
		if blue:
			$Sprite2D.texture = HBNoteData.get_note_graphic(note_data.note_type, "target_blue")
		elif multi:
			if note_data is HBNoteData:
				$Sprite2D/HoldTextSprite.texture = ResourcePackLoader.get_graphic("hold_text_multi.png")
				$Sprite2D/HoldTextSprite.visible = note_data.hold
			$Sprite2D.texture = HBNoteData.get_note_graphic(note_data.note_type, "multi_note_target")
		else:
			if note_data is HBNoteData:
				$Sprite2D/HoldTextSprite.visible = note_data.hold
				$Sprite2D/HoldTextSprite.texture = ResourcePackLoader.get_graphic("hold_text.png")
			$Sprite2D.texture = HBNoteData.get_note_graphic(note_data.note_type, "target")
			
	var arm_disabled_types = [
		HBNoteData.NOTE_TYPE.SLIDE_CHAIN_PIECE_LEFT,
		HBNoteData.NOTE_TYPE.SLIDE_CHAIN_PIECE_RIGHT
	]
	if note_data.note_type in arm_disabled_types:
		$TimingArm.hide()
		$TimingArm2.hide()
		progress_circle_rect.hide()
	else:
		if _is_shrink_mode():
			# Head shrink ring: always shown, seeded at its starting scale.
			$TimingArm.show()
			progress_circle_rect.hide()
			_apply_shrink_to($TimingArm, arm_position)
			# Tail shrink ring: sustains get a second one (head + tail), exactly
			# like the two timing arms below. Everything else hides it.
			if note_data.get_serialized_type() == "SustainNote":
				$TimingArm2.show()
				_apply_shrink_to($TimingArm2, arm2_position)
			else:
				$TimingArm2.hide()
		elif UserSettings.user_settings.use_timing_arm:
			$TimingArm.show()
			progress_circle_rect.hide()
			$TimingArm.rotation_degrees = arm_position * 360
			if note_data.get_serialized_type() == "SustainNote":
				$TimingArm2.show()
			else:
				$TimingArm2.hide()
		else:
			$TimingArm.hide()
			$TimingArm2.hide()
			progress_circle_rect.show()
			progress_circle_rect.tint_progress = ResourcePackLoader.get_note_trail_color(note_data.note_type)
	
func hide_note_target_sprite():
	$Sprite2D.hide()
