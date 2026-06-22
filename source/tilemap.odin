package game

import "core:encoding/xml"
import "core:log"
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

Tilemap :: struct {
	width, height:         int, // in tiles
	tile_w, tile_h:        int, // in pixels
	tileset_columns:       int,
	tileset_first_gid:     u32,
	tileset_texture:       rl.Texture2D,
	layers:                []Tile_Layer,
	solid:                 []bool, // width*height, true where a tile blocks movement
	spawn:                 rl.Vector2, // player spawn point, in pixels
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

	tm.spawn = parse_spawn(doc, map_id)

	ok = true
	return
}

@(private = "file")
parse_spawn :: proc(doc: ^xml.Document, map_id: xml.Element_ID) -> rl.Vector2 {
	group_id, has_group := xml.find_child_by_ident(doc, map_id, "objectgroup")
	if !has_group {
		return {}
	}
	nth := 0
	for {
		obj_id, found := xml.find_child_by_ident(doc, group_id, "object", nth)
		if !found {
			break
		}
		nth += 1
		name, _ := xml.find_attribute_val_by_key(doc, obj_id, "name")
		if name == "Player" {
			xs, _ := xml.find_attribute_val_by_key(doc, obj_id, "x")
			ys, _ := xml.find_attribute_val_by_key(doc, obj_id, "y")
			x, _ := strconv.parse_f64(xs)
			y, _ := strconv.parse_f64(ys)
			return {f32(x), f32(y)}
		}
	}
	return {}
}

tilemap_destroy :: proc(tm: ^Tilemap) {
	rl.UnloadTexture(tm.tileset_texture)
	for layer in tm.layers {
		delete(layer.gids)
		delete(layer.name)
	}
	delete(tm.layers)
	delete(tm.solid)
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
