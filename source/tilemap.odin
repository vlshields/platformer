package game

import "core:encoding/xml"
import "core:log"
import "core:math"
import "core:strconv"
import "core:strings"
import rl "vendor:raylib"

// A Tiled (.tmx) orthogonal map. We load it at runtime (works on web too via
// `read_entire_file`) and keep each tile layer's gids plus a solid-tile grid
// derived from the layer that carries the `solid` custom property.

TILE_FLIP_MASK :: 0x1fff_ffff // strip the 3 flip flags Tiled stores in the high bits

Tile_Layer :: struct {
	name: string,
	gids: []u32, // width*height, row-major, 0 == empty
}

// A rectangular trigger that warps the player to another level when they step
// into it. `target` is the bare level name from the Tiled `transport_to`
// property (e.g. "level2a"); the loader resolves it to a map path.
Exit_Zone :: struct {
	rect:   rl.Rectangle, // trigger bounds, in world pixels
	target: string, // destination level name, owned/cloned
}

Tilemap :: struct {
	width, height:         int, // in tiles
	tile_w, tile_h:        int, // in pixels
	tileset_columns:       int,
	tileset_first_gid:     u32,
	tileset_texture:       rl.Texture2D,
	layers:                []Tile_Layer,
	solid:                 []bool, // width*height, true where a tile blocks movement
	spawn:                 rl.Vector2, // player spawn point, in pixels
	hellbot_spawns:        []rl.Vector2, // hellbot spawn points, in pixels
	weelbot_spawns:        []rl.Vector2, // weelbot spawn points, in pixels
	insect_spawns:         []rl.Vector2, // insect spawn points, in pixels
	exits:                 []Exit_Zone, // level-transition trigger zones
}

tilemap_load :: proc(tmx_path: string, allocator := context.allocator) -> (tm: Tilemap, ok: bool) {
	context.allocator = allocator

	data := read_entire_file(tmx_path, context.temp_allocator) or_return
	doc, err := xml.parse_bytes(data, allocator = context.temp_allocator)
	if err != .None {
		log.errorf("Failed to parse %v: %v", tmx_path, err)
		return
	}

	map_id := xml.Element_ID(0) // root <map>
	tm.width = xml_attr_int(doc, map_id, "width")
	tm.height = xml_attr_int(doc, map_id, "height")
	tm.tile_w = xml_attr_int(doc, map_id, "tilewidth")
	tm.tile_h = xml_attr_int(doc, map_id, "tileheight")

	// Tileset: the .tmx references an external .tsx, so resolve and load that.
	ts_id := xml.find_child_by_ident(doc, map_id, "tileset") or_else panic_no_tileset()
	tm.tileset_first_gid = u32(xml_attr_int(doc, ts_id, "firstgid"))
	ts_source, _ := xml.find_attribute_val_by_key(doc, ts_id, "source")
	tileset_dir := dir_of(tmx_path)
	tsx_path := join_path(tileset_dir, ts_source)
	if !tileset_load(&tm, tsx_path) {
		log.errorf("Failed to load tileset %v", tsx_path)
		return
	}

	// Tile layers.
	layers := make([dynamic]Tile_Layer)
	tile_count := tm.width * tm.height
	nth := 0
	for {
		layer_id, found := xml.find_child_by_ident(doc, map_id, "layer", nth)
		if !found {
			break
		}
		nth += 1

		name, _ := xml.find_attribute_val_by_key(doc, layer_id, "name")
		data_id := xml.find_child_by_ident(doc, layer_id, "data") or_continue
		csv := xml_text(doc, data_id)
		gids := parse_csv_gids(csv, tile_count)

		append(&layers, Tile_Layer{name = strings.clone(name), gids = gids})

		// A layer flagged with the `solid` custom property feeds the collision grid.
		if layer_has_solid_property(doc, layer_id) {
			if tm.solid == nil {
				tm.solid = make([]bool, tile_count)
			}
			for g, i in gids {
				if g != 0 {
					tm.solid[i] = true
				}
			}
		}
	}
	tm.layers = layers[:]

	if tm.solid == nil {
		tm.solid = make([]bool, tile_count)
	}

	parse_objects(doc, map_id, &tm)

	ok = true
	return
}

// Walk every Tiled object group, pulling out the player spawn, each enemy spawn
// point, and the level-transition exit zones. Spawn objects are Tiled "points",
// so their x/y is the pixel position the entity's feet rest on; exits are
// rectangles, so x/y is the top-left corner with an explicit width/height.
@(private = "file")
parse_objects :: proc(doc: ^xml.Document, map_id: xml.Element_ID, tm: ^Tilemap) {
	hellbots := make([dynamic]rl.Vector2)
	weelbots := make([dynamic]rl.Vector2)
	insects := make([dynamic]rl.Vector2)
	exits := make([dynamic]Exit_Zone)

	group_nth := 0
	for {
		group_id, has_group := xml.find_child_by_ident(doc, map_id, "objectgroup", group_nth)
		if !has_group {
			break
		}
		group_nth += 1

		nth := 0
		for {
			obj_id, found := xml.find_child_by_ident(doc, group_id, "object", nth)
			if !found {
				break
			}
			nth += 1
			name, _ := xml.find_attribute_val_by_key(doc, obj_id, "name")
			type, _ := xml.find_attribute_val_by_key(doc, obj_id, "type")
			x := xml_attr_f32(doc, obj_id, "x")
			y := xml_attr_f32(doc, obj_id, "y")

			if type == "Exit" {
				target, has_target := object_property(doc, obj_id, "transport_to")
				if has_target {
					rect := rl.Rectangle {
						x,
						y,
						xml_attr_f32(doc, obj_id, "width"),
						xml_attr_f32(doc, obj_id, "height"),
					}
					append(&exits, Exit_Zone{rect = rect, target = strings.clone(target)})
				}
				continue
			}

			pos := rl.Vector2{x, y}
			switch name {
			case "Player":
				tm.spawn = pos
			case "Enemy_Hellbot":
				append(&hellbots, pos)
			case "Enemy_weelbot":
				append(&weelbots, pos)
			case "Enemy_insect":
				append(&insects, pos)
			}
		}
	}

	tm.hellbot_spawns = hellbots[:]
	tm.weelbot_spawns = weelbots[:]
	tm.insect_spawns = insects[:]
	tm.exits = exits[:]
}

// First exit zone the player's box overlaps, if any. Drives level transitions.
tilemap_player_exit :: proc(tm: Tilemap, player_box: rl.Rectangle) -> (target: string, ok: bool) {
	for exit in tm.exits {
		if rl.CheckCollisionRecs(player_box, exit.rect) {
			return exit.target, true
		}
	}
	return "", false
}

tilemap_destroy :: proc(tm: ^Tilemap) {
	rl.UnloadTexture(tm.tileset_texture)
	for layer in tm.layers {
		delete(layer.gids)
		delete(layer.name)
	}
	delete(tm.layers)
	delete(tm.solid)
	delete(tm.hellbot_spawns)
	delete(tm.weelbot_spawns)
	delete(tm.insect_spawns)
	for exit in tm.exits {
		delete(exit.target)
	}
	delete(tm.exits)
}

tilemap_pixel_width :: proc(tm: Tilemap) -> f32 {
	return f32(tm.width * tm.tile_w)
}

tilemap_pixel_height :: proc(tm: Tilemap) -> f32 {
	return f32(tm.height * tm.tile_h)
}

tilemap_is_solid :: proc(tm: Tilemap, tx, ty: int) -> bool {
	if tx < 0 || ty < 0 || tx >= tm.width || ty >= tm.height {
		return false
	}
	return tm.solid[ty * tm.width + tx]
}

// Sweep an axis-aligned box through the solid grid one axis at a time, snapping
// it out of and zeroing velocity against any solid tile it overlaps. Returns
// whether the box came to rest on solid ground this step. Shared by the player
// and the enemies so everything collides against the world identically.
tilemap_move_box :: proc(box: ^rl.Rectangle, vel: ^rl.Vector2, tm: Tilemap, dt: f32) -> (on_ground: bool) {
	tw := f32(tm.tile_w)
	th := f32(tm.tile_h)

	// Horizontal axis.
	box.x += vel.x * dt
	if vel.x != 0 {
		ty0 := tile_coord(box.y, th)
		ty1 := tile_coord(box.y + box.height - 0.001, th)
		for ty in ty0 ..= ty1 {
			if vel.x > 0 {
				tx := tile_coord(box.x + box.width - 0.001, tw)
				if tilemap_is_solid(tm, tx, ty) {
					box.x = f32(tx) * tw - box.width
					vel.x = 0
					break
				}
			} else {
				tx := tile_coord(box.x, tw)
				if tilemap_is_solid(tm, tx, ty) {
					box.x = f32(tx + 1) * tw
					vel.x = 0
					break
				}
			}
		}
	}

	// Vertical axis.
	box.y += vel.y * dt
	tx0 := tile_coord(box.x, tw)
	tx1 := tile_coord(box.x + box.width - 0.001, tw)
	for tx in tx0 ..= tx1 {
		if vel.y > 0 {
			ty := tile_coord(box.y + box.height - 0.001, th)
			if tilemap_is_solid(tm, tx, ty) {
				box.y = f32(ty) * th - box.height
				vel.y = 0
				on_ground = true
				break
			}
		} else if vel.y < 0 {
			ty := tile_coord(box.y, th)
			if tilemap_is_solid(tm, tx, ty) {
				box.y = f32(ty + 1) * th
				vel.y = 0
				break
			}
		}
	}
	return
}

@(private = "file")
tile_coord :: proc(v, size: f32) -> int {
	return int(math.floor(v / size))
}

tilemap_draw :: proc(tm: Tilemap) {
	for layer in tm.layers {
		for ty in 0 ..< tm.height {
			for tx in 0 ..< tm.width {
				gid := layer.gids[ty * tm.width + tx] & TILE_FLIP_MASK
				if gid == 0 {
					continue
				}
				index := int(gid - tm.tileset_first_gid)
				sx := (index % tm.tileset_columns) * tm.tile_w
				sy := (index / tm.tileset_columns) * tm.tile_h
				src := rl.Rectangle{f32(sx), f32(sy), f32(tm.tile_w), f32(tm.tile_h)}
				dst := rl.Vector2{f32(tx * tm.tile_w), f32(ty * tm.tile_h)}
				rl.DrawTextureRec(tm.tileset_texture, src, dst, rl.WHITE)
			}
		}
	}
}

// --- internals ---------------------------------------------------------------

@(private = "file")
tileset_load :: proc(tm: ^Tilemap, tsx_path: string) -> bool {
	data := read_entire_file(tsx_path, context.temp_allocator) or_return
	doc, err := xml.parse_bytes(data, allocator = context.temp_allocator)
	if err != .None {
		return false
	}
	ts_id := xml.Element_ID(0) // root <tileset>
	tm.tileset_columns = xml_attr_int(doc, ts_id, "columns")

	image_id := xml.find_child_by_ident(doc, ts_id, "image") or_return
	image_source, _ := xml.find_attribute_val_by_key(doc, image_id, "source")
	image_path := join_path(dir_of(tsx_path), image_source)

	img_data := read_entire_file(image_path, context.temp_allocator) or_return
	img := rl.LoadImageFromMemory(".png", raw_data(img_data), i32(len(img_data)))
	tm.tileset_texture = rl.LoadTextureFromImage(img)
	rl.UnloadImage(img)
	return tm.tileset_texture.id != 0
}

@(private = "file")
layer_has_solid_property :: proc(doc: ^xml.Document, layer_id: xml.Element_ID) -> bool {
	props_id := xml.find_child_by_ident(doc, layer_id, "properties") or_return
	nth := 0
	for {
		prop_id, found := xml.find_child_by_ident(doc, props_id, "property", nth)
		if !found {
			break
		}
		nth += 1
		name, _ := xml.find_attribute_val_by_key(doc, prop_id, "name")
		if name == "solid" {
			val, _ := xml.find_attribute_val_by_key(doc, prop_id, "value")
			return val == "true"
		}
	}
	return false
}

@(private = "file")
parse_csv_gids :: proc(csv_in: string, count: int) -> []u32 {
	gids := make([]u32, count)
	csv := csv_in
	i := 0
	for field in strings.split_iterator(&csv, ",") {
		trimmed := strings.trim_space(field)
		if trimmed == "" {
			continue
		}
		if i >= count {
			break
		}
		n, _ := strconv.parse_int(trimmed)
		gids[i] = u32(n)
		i += 1
	}
	return gids
}

@(private = "file")
xml_attr_int :: proc(doc: ^xml.Document, id: xml.Element_ID, key: string) -> int {
	val, found := xml.find_attribute_val_by_key(doc, id, key)
	if !found {
		return 0
	}
	n, _ := strconv.parse_int(val)
	return n
}

@(private = "file")
xml_attr_f32 :: proc(doc: ^xml.Document, id: xml.Element_ID, key: string) -> f32 {
	val, found := xml.find_attribute_val_by_key(doc, id, key)
	if !found {
		return 0
	}
	n, _ := strconv.parse_f64(val)
	return f32(n)
}

// Value of a Tiled custom `<property name=key value=...>` on an object, if present.
@(private = "file")
object_property :: proc(doc: ^xml.Document, obj_id: xml.Element_ID, key: string) -> (val: string, ok: bool) {
	props_id := xml.find_child_by_ident(doc, obj_id, "properties") or_return
	nth := 0
	for {
		prop_id, found := xml.find_child_by_ident(doc, props_id, "property", nth)
		if !found {
			break
		}
		nth += 1
		name, _ := xml.find_attribute_val_by_key(doc, prop_id, "name")
		if name == key {
			return xml.find_attribute_val_by_key(doc, prop_id, "value")
		}
	}
	return "", false
}

@(private = "file")
xml_text :: proc(doc: ^xml.Document, id: xml.Element_ID) -> string {
	for v in doc.elements[id].value {
		if s, is_string := v.(string); is_string {
			return s
		}
	}
	return ""
}

@(private = "file")
dir_of :: proc(path: string) -> string {
	idx := strings.last_index(path, "/")
	if idx < 0 {
		return ""
	}
	return path[:idx]
}

// Resolve a relative reference (which may contain leading "../") against a base
// directory. Tiled stores tileset/image paths relative to the referencing file.
@(private = "file")
join_path :: proc(base, rel: string) -> string {
	parts := strings.split(base, "/", context.temp_allocator)
	dirs := make([dynamic]string, context.temp_allocator)
	for p in parts {
		if p != "" {
			append(&dirs, p)
		}
	}
	rel_parts := strings.split(rel, "/", context.temp_allocator)
	for p in rel_parts {
		switch p {
		case "", ".":
			continue
		case "..":
			if len(dirs) > 0 {
				pop(&dirs)
			}
		case:
			append(&dirs, p)
		}
	}
	return strings.join(dirs[:], "/")
}

@(private = "file")
panic_no_tileset :: proc() -> xml.Element_ID {
	panic("level map has no <tileset>")
}
