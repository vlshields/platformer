// Dialogue: JSON-sourced conversation scenes shown in a box along the bottom of
// the screen, one line at a time with a typewriter reveal. Follows the metroidvania
// dialogue standard (minus the portrait icons): scenes live in files under
// assets/dialogue/, each carrying a scene_id, its trigger list, and its lines.
// The world freezes while a box is up (see playing_update).
//
// A {name} token anywhere in a line's speaker or text expands to the hero name
// chosen on the name-entry screen; expansion happens once at scene start.

package game

import "core:encoding/json"
import "core:strings"
import rl "vendor:raylib"

DIALOGUE_BOX_W :: 760
DIALOGUE_BOX_H :: 150
DIALOGUE_BOX_BOTTOM_MARGIN :: 36
DIALOGUE_BOX_PAD :: 18
DIALOGUE_NAME_FONT_SIZE :: 20
DIALOGUE_TEXT_FONT_SIZE :: 22
DIALOGUE_TEXT_LINE_GAP :: 8
DIALOGUE_CHAR_INTERVAL :: 0.028 // seconds per revealed character

// A line as shown: speaker/text with {name} already expanded. Both strings are
// owned allocations, freed when the lines are cleared for the next scene.
Dialogue_Line :: struct {
	speaker: string,
	text:    string,
}

Dialogue_Source_Line :: struct {
	speaker: string,
	text:    string,
}

Dialogue_Source_Scene :: struct {
	scene_id: string,
	trigger:  []string,
	lines:    []Dialogue_Source_Line,
}

Dialogue_Source :: struct {
	scenes: []Dialogue_Source_Scene,
}

// Each entry maps to one JSON file under assets/dialogue/. Scene lookups walk
// every loaded source, so scene IDs are unique across files.
Dialogue_File :: enum {
	Vermus,
}

DIALOGUE_FILE_PATHS := [Dialogue_File]string {
	.Vermus = "assets/dialogue/vermus.json",
}

Dialogue :: struct {
	active:         bool,
	// Whether the session is still on its first run: true from boot until
	// restart_game tears a run down (death or quit-to-title). Scenes carrying the
	// "first_run" trigger are only available while this holds.
	first_run:      bool,
	lines:          [16]Dialogue_Line,
	line_count:     int,
	line_idx:       int,
	chars_revealed: int,
	char_timer:     f32,
	voice_flip:     bool, // alternates Vermus's two voice takes line to line
	// Interact glyphs for the in-world TALK prompt and the box's advance prompt,
	// one face per input device (E key / pad X button).
	glyph_kb:       rl.Texture2D,
	glyph_pad:      rl.Texture2D,
	sources:        [Dialogue_File]Dialogue_Source,
	raws:           [Dialogue_File][]byte,
}

dialogue_init :: proc(d: ^Dialogue) {
	d.first_run = true
	d.glyph_kb = rl.LoadTexture(KB_DIR + "keyboard_e.png")
	d.glyph_pad = rl.LoadTexture(PAD_DIR + "xbox_button_x.png")
	for f in Dialogue_File {
		load_dialogue_source(&d.sources[f], &d.raws[f], DIALOGUE_FILE_PATHS[f])
	}
}

dialogue_destroy :: proc(d: ^Dialogue) {
	clear_lines(d)
	rl.UnloadTexture(d.glyph_kb)
	rl.UnloadTexture(d.glyph_pad)
	for f in Dialogue_File {
		if d.raws[f] != nil {
			delete(d.raws[f])
			d.raws[f] = nil
		}
	}
}

// The parsed strings reference the raw bytes, so raw_out is kept alive for the
// program lifetime and freed in dialogue_destroy.
@(private = "file")
load_dialogue_source :: proc(out: ^Dialogue_Source, raw_out: ^[]byte, path: string) {
	data, ok := read_entire_file(path)
	if !ok {
		rl.TraceLog(.ERROR, "dialogue: failed to read source file")
		return
	}
	raw_out^ = data
	if err := json.unmarshal(data, out); err != nil {
		rl.TraceLog(.ERROR, "dialogue: failed to parse source file")
	}
}

@(private = "file")
find_scene :: proc(d: ^Dialogue, scene_id: string) -> (^Dialogue_Source_Scene, bool) {
	for f in Dialogue_File {
		src := &d.sources[f]
		for i in 0 ..< len(src.scenes) {
			if src.scenes[i].scene_id == scene_id {
				return &src.scenes[i], true
			}
		}
	}
	return nil, false
}

// A scene's trigger list is a conjunction: every entry must hold for the scene
// to play. "first_run" holds while the session is still on its first run;
// "input {...}" is satisfied by the interact press that prompted the check (so a
// scene listing both only plays when the player interacts during the first run).
@(private = "file")
scene_triggers_met :: proc(d: ^Dialogue, scene: ^Dialogue_Source_Scene) -> bool {
	for t in scene.trigger {
		switch {
		case t == "first_run":
			if !d.first_run {
				return false
			}
		case strings.has_prefix(t, "input"):
			// The caller only asks on an interact press, so this always holds.
		case:
			return false // unknown trigger: never satisfied
		}
	}
	return true
}

// The scene an interact press should open right now: the first one that has an
// input trigger and whose whole trigger list is satisfied.
@(private = "file")
find_interact_scene :: proc(d: ^Dialogue) -> (^Dialogue_Source_Scene, bool) {
	for f in Dialogue_File {
		src := &d.sources[f]
		for i in 0 ..< len(src.scenes) {
			scene := &src.scenes[i]
			has_input := false
			for t in scene.trigger {
				if strings.has_prefix(t, "input") {
					has_input = true
					break
				}
			}
			if has_input && scene_triggers_met(d, scene) {
				return scene, true
			}
		}
	}
	return nil, false
}

// Expand {name} to the chosen hero name. Always returns an owned allocation so
// clear_lines can free every line uniformly.
@(private = "file")
resolve_line_string :: proc(s: string) -> string {
	name := string(g.name_buf[:g.name_len])
	out, was_alloc := strings.replace_all(s, "{name}", name)
	if !was_alloc {
		out = strings.clone(s)
	}
	return out
}

@(private = "file")
clear_lines :: proc(d: ^Dialogue) {
	for i in 0 ..< d.line_count {
		delete(d.lines[i].speaker)
		delete(d.lines[i].text)
	}
	d.line_count = 0
}

// Vermus's voice blip, fired once per line as it becomes active; his two takes
// alternate so back-to-back lines don't sound like a stuck sample. The hero's
// own lines are silent.
@(private = "file")
play_line_voice :: proc(d: ^Dialogue, line: Dialogue_Line) {
	if !strings.has_prefix(line.speaker, "Vermus") {
		return
	}
	rl.PlaySound(d.voice_flip ? sfx.vermus2 : sfx.vermus)
	d.voice_flip = !d.voice_flip
}

@(private = "file")
start_scene :: proc(d: ^Dialogue, scene: ^Dialogue_Source_Scene) -> bool {
	clear_lines(d)
	n := 0
	for src_line in scene.lines {
		if n >= len(d.lines) {
			break
		}
		d.lines[n] = Dialogue_Line {
			speaker = resolve_line_string(src_line.speaker),
			text    = resolve_line_string(src_line.text),
		}
		n += 1
	}
	if n == 0 {
		return false
	}
	d.line_count = n
	d.line_idx = 0
	d.chars_revealed = 0
	d.char_timer = 0
	d.active = true
	play_line_voice(d, d.lines[0])
	return true
}

start_dialogue_scene :: proc(d: ^Dialogue, scene_id: string) -> bool {
	scene, ok := find_scene(d, scene_id)
	if !ok {
		rl.TraceLog(.ERROR, "dialogue: scene not found")
		return false
	}
	return start_scene(d, scene)
}

// Whether an interact press would open a scene right now -- drives the TALK
// prompt over an NPC's head, so the prompt only shows when talking would work.
dialogue_interact_available :: proc(d: ^Dialogue) -> bool {
	if d.active {
		return false
	}
	_, ok := find_interact_scene(d)
	return ok
}

// The interact-triggered conversation: fired by update_world when the player
// presses interact inside an NPC's talk range.
dialogue_start_interact :: proc(d: ^Dialogue) -> bool {
	scene, ok := find_interact_scene(d)
	if !ok {
		return false
	}
	return start_scene(d, scene)
}

dialogue_update :: proc(d: ^Dialogue, dt: f32) {
	if !d.active {
		return
	}
	if d.line_idx >= d.line_count {
		d.active = false
		return
	}

	line := d.lines[d.line_idx]
	talking := d.chars_revealed < len(line.text)

	// Advance: a press mid-reveal completes the line; on a finished line it steps
	// to the next, and past the last it drops the box (the world thaws next frame).
	if input_dialogue_advance() {
		if talking {
			d.chars_revealed = len(line.text)
			return
		}
		d.line_idx += 1
		d.chars_revealed = 0
		d.char_timer = 0
		if d.line_idx >= d.line_count {
			d.active = false
			clear_lines(d)
		} else {
			play_line_voice(d, d.lines[d.line_idx])
		}
		return
	}

	if talking {
		d.char_timer += dt
		for d.char_timer >= DIALOGUE_CHAR_INTERVAL && d.chars_revealed < len(line.text) {
			d.char_timer -= DIALOGUE_CHAR_INTERVAL
			d.chars_revealed += 1
		}
	}
}

// Name color over the box: Vermus speaks in the title's acid green, the hero in
// the menu accent gold.
@(private = "file")
speaker_accent :: proc(speaker: string) -> rl.Color {
	if strings.has_prefix(speaker, "Vermus") {
		return MENU_TITLE_GREEN
	}
	return MENU_ACCENT
}

dialogue_draw :: proc(d: ^Dialogue) {
	if !d.active || d.line_idx >= d.line_count {
		return
	}

	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()
	box_x: i32 = (sw - DIALOGUE_BOX_W) / 2
	box_y: i32 = sh - DIALOGUE_BOX_H - DIALOGUE_BOX_BOTTOM_MARGIN

	rl.DrawRectangle(box_x, box_y, DIALOGUE_BOX_W, DIALOGUE_BOX_H, rl.Color{8, 8, 14, 252})
	rl.DrawRectangleLines(box_x, box_y, DIALOGUE_BOX_W, DIALOGUE_BOX_H, rl.Color{200, 200, 220, 255})

	line := d.lines[d.line_idx]

	name := strings.clone_to_cstring(line.speaker, context.temp_allocator)
	nx: i32 = box_x + DIALOGUE_BOX_PAD
	ny: i32 = box_y - DIALOGUE_NAME_FONT_SIZE - 5
	rl.DrawText(name, nx + 1, ny + 1, DIALOGUE_NAME_FONT_SIZE, rl.BLACK)
	rl.DrawText(name, nx, ny, DIALOGUE_NAME_FONT_SIZE, speaker_accent(line.speaker))

	text_x0: i32 = box_x + DIALOGUE_BOX_PAD
	text_y0: i32 = box_y + DIALOGUE_BOX_PAD
	text_w: i32 = DIALOGUE_BOX_W - DIALOGUE_BOX_PAD * 2
	line_h: i32 = DIALOGUE_TEXT_FONT_SIZE + DIALOGUE_TEXT_LINE_GAP

	draw_dialogue_text(line.text, d.chars_revealed, text_x0, text_y0, text_w, line_h)

	if d.chars_revealed >= len(line.text) {
		draw_dialogue_advance_prompt(d, box_x, box_y)
	}
}

// Blinking "Press [E / X]" in the box's bottom-right corner once the line has
// fully revealed. The glyph tracks the active input device.
@(private = "file")
draw_dialogue_advance_prompt :: proc(d: ^Dialogue, box_x, box_y: i32) {
	if int(rl.GetTime() * 2) % 2 != 0 {
		return
	}
	font_size: i32 = DIALOGUE_TEXT_FONT_SIZE - 4
	glyph_h: f32 = 24
	tex := input.device == .Gamepad ? d.glyph_pad : d.glyph_kb
	prompt: cstring = "Press"
	prompt_w := rl.MeasureText(prompt, font_size)
	gap: i32 = 6
	total_w := prompt_w + gap + i32(icon_width(tex, glyph_h))
	px := box_x + DIALOGUE_BOX_W - DIALOGUE_BOX_PAD - total_w
	py := box_y + DIALOGUE_BOX_H - DIALOGUE_BOX_PAD - i32(glyph_h) + 2
	ty := py + (i32(glyph_h) - font_size) / 2
	rl.DrawText(prompt, px + 1, ty + 1, font_size, rl.BLACK)
	rl.DrawText(prompt, px, ty, font_size, rl.WHITE)
	draw_icon(tex, f32(px + prompt_w + gap), f32(py), glyph_h)
}

// Word-wrapping typewriter renderer: draws the first chars_revealed characters,
// wrapping at word boundaries by peeking ahead at each space, and slicing the
// trailing chunk so a partially-revealed word shows only its visible characters.
@(private = "file")
draw_dialogue_text :: proc(text: string, chars_revealed: int, x0, y0, w, line_h: i32) {
	font_size: i32 = DIALOGUE_TEXT_FONT_SIZE
	cur_x := x0
	cur_y := y0
	drawn := 0
	space_w := rl.MeasureText(" ", font_size)

	draw_chunk :: proc(s: string, x, y, font_size: i32) -> i32 {
		cstr := strings.clone_to_cstring(s, context.temp_allocator)
		rl.DrawText(cstr, x + 1, y + 1, font_size, rl.BLACK)
		rl.DrawText(cstr, x, y, font_size, rl.WHITE)
		return rl.MeasureText(cstr, font_size)
	}

	i := 0
	for i < len(text) && drawn < chars_revealed {
		if text[i] == ' ' {
			// Peek at the word after this space; wrap before it if it won't fit.
			// The space itself is consumed by the wrap (drawn as the line break).
			j := i + 1
			for j < len(text) && text[j] != ' ' {
				j += 1
			}
			cword := strings.clone_to_cstring(text[i + 1:j], context.temp_allocator)
			word_w := rl.MeasureText(cword, font_size)
			if cur_x + space_w + word_w > x0 + w {
				cur_x = x0
				cur_y += line_h
				drawn += 1
				i += 1
				continue
			}
		}

		// The chunk from here to the next word boundary, clipped to the reveal.
		j := i
		if text[j] == ' ' {
			j += 1
		}
		for j < len(text) && text[j] != ' ' {
			j += 1
		}
		end := j
		if drawn + (end - i) > chars_revealed {
			end = i + (chars_revealed - drawn)
		}
		chunk := text[i:end]
		cur_x += draw_chunk(chunk, cur_x, cur_y, font_size)
		drawn += len(chunk)
		i = end
	}
}
