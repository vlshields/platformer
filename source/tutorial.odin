// First-run input tutorial: a sequence of prompts shown over the level-1 world,
// one at a time, each teaching a single control. A prompt clears the instant the
// player performs its action (see the tutorial_notify_* hooks called from the
// player update), and the next one takes its place. The sequence begins the first
// time the player enters level 1 from the base and is dismissed the moment they
// leave it (see load_level), so it never follows them past the opening level
// whether or not they finished it.
//
// Glyphs track the active input device (keyboard/mouse vs. gamepad) via the shared
// Menu_Glyph machinery in menu.odin, so each prompt shows the control the player is
// actually holding.

package game

import rl "vendor:raylib"

// The ordered steps. The player advances through them in sequence; an action only
// counts when it matches the current step (so e.g. dashing during the aim/fire
// prompt doesn't skip ahead). Done is the terminal "nothing to show" state.
Tutorial_Step :: enum {
	Aim_Fire,
	Dash,
	Double_Jump,
	Special,
	Done,
}

// Device-aware glyphs for the controls the tutorial teaches. Loaded once in init,
// freed in shutdown. These mirror the mappings in input.odin / the controls screen.
Tutorial_Glyphs :: struct {
	aim:     Menu_Glyph,
	fire:    Menu_Glyph,
	dash:    Menu_Glyph,
	jump:    Menu_Glyph,
	special: Menu_Glyph,
}

Tutorial :: struct {
	step:   Tutorial_Step,
	glyphs: Tutorial_Glyphs,
}

tutorial_glyphs_load :: proc() -> Tutorial_Glyphs {
	return Tutorial_Glyphs {
		aim = {rl.LoadTexture(KB_DIR + "mouse.png"), rl.LoadTexture(PAD_DIR + "xbox_stick_r.png")},
		fire = {rl.LoadTexture(KB_DIR + "mouse_left.png"), rl.LoadTexture(PAD_DIR + "xbox_rt.png")},
		dash = {rl.LoadTexture(KB_DIR + "keyboard_shift.png"), rl.LoadTexture(PAD_DIR + "xbox_button_b.png")},
		jump = {rl.LoadTexture(KB_DIR + "keyboard_space.png"), rl.LoadTexture(PAD_DIR + "xbox_button_a.png")},
		special = {rl.LoadTexture(KB_DIR + "mouse_right.png"), rl.LoadTexture(PAD_DIR + "xbox_lt.png")},
	}
}

tutorial_glyphs_destroy :: proc(g: Tutorial_Glyphs) {
	for gl in ([]Menu_Glyph{g.aim, g.fire, g.dash, g.jump, g.special}) {
		rl.UnloadTexture(gl.kb)
		rl.UnloadTexture(gl.pad)
	}
}

// Begin the sequence at the first prompt. Called the first time the player enters
// level 1 (see load_level); progressing to any other level ends it.
tutorial_start :: proc() {
	g.tutorial.step = .Aim_Fire
}

// End the sequence outright, clearing whatever prompt is up. Called when the player
// leaves level 1 so the tutorial never trails into later levels.
tutorial_end :: proc() {
	g.tutorial.step = .Done
}

// --- action hooks ------------------------------------------------------------
// Each is called from the player update when the matching action fires; it only
// advances the sequence when that action is the one currently being taught.

tutorial_notify_fire :: proc() {
	if g.tutorial.step == .Aim_Fire {
		g.tutorial.step = .Dash
	}
}

tutorial_notify_dash :: proc() {
	if g.tutorial.step == .Dash {
		g.tutorial.step = .Double_Jump
	}
}

tutorial_notify_double_jump :: proc() {
	if g.tutorial.step == .Double_Jump {
		g.tutorial.step = .Special
	}
}

tutorial_notify_special :: proc() {
	if g.tutorial.step == .Special {
		g.tutorial.step = .Done
	}
}

// --- drawing -----------------------------------------------------------------

// One piece of a prompt line: either a run of text (glyph == nil) or an input
// glyph (text == nil). A line is laid out left to right from these.
Tut_Part :: struct {
	text:  cstring,
	glyph: ^Menu_Glyph,
}

// Draw the prompt for the current step, centered near the top of the screen over
// the live world. A no-op once the sequence is Done.
tutorial_draw :: proc() {
	gl := &g.tutorial.glyphs
	switch g.tutorial.step {
	case .Aim_Fire:
		tutorial_draw_line(
			{{glyph = &gl.aim}, {text = " Aim and "}, {glyph = &gl.fire}, {text = " fire primary attack"}},
		)
	case .Dash:
		tutorial_draw_line({{glyph = &gl.dash}, {text = " Dash past enemies/obstacles"}})
	case .Double_Jump:
		tutorial_draw_line(
			{
				{text = "Jump "},
				{glyph = &gl.jump},
				{text = " and jump "},
				{glyph = &gl.jump},
				{text = " again while airborne"},
			},
		)
	case .Special:
		tutorial_draw_line({{text = "Fire your special "}, {glyph = &gl.special}, {text = " attack"}})
	case .Done:
	}
}

// Lay out a row of text and glyph parts centered horizontally, on a translucent
// backing panel so it stays legible against the world.
@(private = "file")
tutorial_draw_line :: proc(parts: []Tut_Part) {
	glyph_h: f32 = 30
	fsize: i32 = 24
	color := rl.Color{235, 245, 255, 255}

	total: f32 = 0
	for part in parts {
		if part.glyph != nil {
			total += icon_width(menu_glyph_tex(part.glyph), glyph_h)
		} else {
			total += f32(rl.MeasureText(part.text, fsize))
		}
	}

	x := f32(rl.GetScreenWidth()) / 2 - total / 2
	y := f32(rl.GetScreenHeight()) * 0.12

	pad: f32 = 16
	rl.DrawRectangleRec({x - pad, y - pad / 2, total + pad * 2, glyph_h + pad}, {8, 12, 20, 190})

	for part in parts {
		if part.glyph != nil {
			x += draw_icon(menu_glyph_tex(part.glyph), x, y, glyph_h)
		} else {
			rl.DrawText(part.text, i32(x), i32(y + (glyph_h - f32(fsize)) / 2), fsize, color)
			x += f32(rl.MeasureText(part.text, fsize))
		}
	}
}
