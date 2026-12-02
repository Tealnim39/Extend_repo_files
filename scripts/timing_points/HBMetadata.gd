# Metadata timing point class
# Used for storing metadata entries that can be read by scripts/systems
extends HBTimingPoint
class_name HBMetadata

signal changed

var key: String = "metadata": set = set_key

func set_key(value: String):
	key = value
	emit_signal("changed")

func _init():
	super._init()
	serializable_fields += ["key"]
	_class_name = "HBMetadata"
	_inheritance.append("HBTimingPoint")  # Required so EditorInspector's
	                                      # ancestry walk can find a common
	                                      # class when Metadata is selected
	                                      # alongside notes. Without this,
	                                      # the inspector's while-loop in
	                                      # get_common_data_class freezes.
	key = "metadata"  # Set default value

func get_serialized_type():
	return "Metadata"

func get_timeline_item():
	return preload("res://tools/editor/timeline_items/EditorTimelineItemMetadata.tscn").instantiate()

func get_inspector_properties():
	return super.get_inspector_properties()