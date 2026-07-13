// Front-end menus: the title screen and its Controls / Options sub-screens. These
// run instead of the world while g.screen isn't .Playing (see update() in
// game.odin). They share an immediate-mode style with the upgrade-choice screen --
// layout rects are computed by small helpers so the update (hit-testing) and the
// draw agree on where everything sits, and mouse interaction is gated on the active
// input device so a resting cursor doesn't fight gamepad/keyboard navigation.

package game

import rl "vendor:raylib"

// Title-screen scene tuning: how fast the shared boss-arena backdrop drifts.
MENU_PBG_SPEED :: 42.0 // world px/sec fed to the parallax scroll

// Swing-in intro: each element slides in from one side, easing past its mark and
// settling (ease-out-back). Items are staggered so they cascade rather than arrive
// together.
MENU_INTRO_DUR :: 0.9 // seconds an element takes to travel in
MENU_INTRO_STAGGER :: 0.16 // delay added per successive item

// Play outro: the same elements swing back out the way they came in while a veil
// eases the screen to black; only at full black does the world take over, which
// then eases back in from black (see playing_draw). The veil overlaps the tail of
// the slide-out so the hand-off reads as one motion, not two steps.
MENU_OUTRO_DUR :: 0.5 // seconds an element takes to leave
MENU_FADE_DELAY :: 0.35 // outro time before the veil starts thickening
MENU_FADE_DUR :: 0.75 // veil ramp from clear to full black
MENU_OUTRO_TOTAL :: MENU_FADE_DELAY + MENU_FADE_DUR // hand off once fully black
PLAY_FADE_IN_DUR :: 0.8 // seconds Playing takes to ease in from black

// Shared menu palette and button metrics.
MENU_ACCENT :: rl.Color{255, 220, 120, 255} // highlighted frame / fill
MENU_TITLE_GREEN :: rl.Color{170, 230, 110, 255} // acid-green title
MENU_BTN_W :: 320.0
MENU_BTN_H :: 54.0
MENU_BTN_GAP :: 14.0

main_menu_items := [4]cstring{"Play", "Controls", "Options", "Quit"}

// --- main menu ---------------------------------------------------------------

main_menu_item_rect :: proc(i: int) -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	y0 := sh * 0.40
	return {
		sw / 2 - MENU_BTN_W / 2,
		y0 + f32(i) * (MENU_BTN_H + MENU_BTN_GAP),
		MENU_BTN_W,
		MENU_BTN_H,
	}
}

main_menu_update :: proc(dt: f32) {
	n := len(main_menu_items)

	// The backdrop scroll never stops; the intro clock drives the one-shot swing-in
	// and saturates once everything has settled.
	g.menu_time += dt
	g.menu_intro_t += dt

	// Leaving for the world: the outro owns the screen -- no hover, no navigation,
	// no re-activation -- until the veil lands on black, then the run starts.
	if g.menu_outro {
		g.menu_outro_t += dt
		if g.menu_outro_t >= MENU_OUTRO_TOTAL {
			g.menu_outro = false
			g.screen = .Playing
			g.play_fade_t = PLAY_FADE_IN_DUR
		}
		return
	}

	// Mouse hover re-targets the highlight and a click activates -- but only while
	// the mouse is the active device, so a still cursor doesn't override pad/kb nav.
	if input.device == .Mouse_Keyboard {
		m := rl.GetMousePosition()
		for i in 0 ..< n {
			if rl.CheckCollisionPointRec(m, main_menu_item_rect(i)) {
				if g.menu_sel != i {
					rl.PlaySound(sfx.ui_nav)
				}
				g.menu_sel = i
				if rl.IsMouseButtonPressed(.LEFT) {
					rl.PlaySound(sfx.ui_confirm)
					main_menu_activate(i)
					return
				}
			}
		}
	}

	if nav := input_menu_nav_v(); nav != 0 {
		g.menu_sel = (g.menu_sel + nav + n) % n
	}
	if input_menu_confirm() {
		main_menu_activate(g.menu_sel)
	}
}

main_menu_activate :: proc(i: int) {
	switch i {
	case 0:
		// Play detours through the name-entry screen; confirming there hands back
		// to the title with the outro running (see name_entry_finish).
		g.screen = .Name_Entry
	case 1:
		g.menu_return_screen = .Main_Menu
		g.screen = .Controls
	case 2:
		g.menu_return_screen = .Main_Menu
		g.screen = .Options
		g.options_sel = 0
	case 3:
		quit_game()
	}
}

// Quit ends the run on desktop; on web there's nothing to quit to, so it's a no-op.
quit_game :: proc() {
	when ODIN_OS != .JS {
		g.run = false
	}
}

// Horizontal pixel offset for an element swinging in from a side. `delay` staggers
// it after the intro clock starts; `from_left` chooses the entry side. The element
// starts a full screen-width off-screen and eases in past its resting mark before
// settling, so it reads as a swing rather than a slide.
//
// During the Play outro the motion mirrors: the element pulls back slightly, then
// accelerates off the same side it entered from (ease-in-back, the reverse curve).
menu_swing_offset :: proc(delay: f32, from_left: bool) -> f32 {
	c1 :: 1.70158
	c3 :: c1 + 1.0
	if g.menu_outro {
		dist := f32(rl.GetScreenWidth())
		p := clamp((g.menu_outro_t - delay) / MENU_OUTRO_DUR, 0, 1)
		eased := c3 * p * p * p - c1 * p * p // ease-in-back: dips below 0, then launches
		return (from_left ? -1 : 1) * eased * dist
	}
	return swing_in_offset(g.menu_intro_t - delay, MENU_INTRO_DUR, from_left)
}

// The raw swing-in half of the motion, on a caller-supplied clock so it can run
// off something other than the menu's intro (the boss-HUD entrance reuses it).
swing_in_offset :: proc(t, dur: f32, from_left: bool) -> f32 {
	c1 :: 1.70158
	c3 :: c1 + 1.0
	dist := f32(rl.GetScreenWidth())
	p := clamp(t / dur, 0, 1)
	// ease-out-back: overshoots 1 near the end for the settle-back.
	u := p - 1
	eased := 1 + c3 * u * u * u + c1 * u * u
	return (from_left ? -1 : 1) * (1 - eased) * dist
}

main_menu_draw :: proc() {
	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()

	// Scene: the boss-arena parallax drifting continuously, driven by a synthetic
	// camera target marching right.
	scene_cam := rl.Camera2D {
		target = {g.menu_time * MENU_PBG_SPEED, 0},
		zoom   = 1,
	}
	parallax_draw(g.menu_tilemap, scene_cam)

	// Title swings in from the left; each menu button alternates sides beneath it.
	title: cstring = "ACID BROOD"
	tsize: i32 = 96
	tw := rl.MeasureText(title, tsize)
	tx := sw / 2 - tw / 2
	ty := i32(f32(sh) * 0.40) - tsize - 36
	tdx := i32(menu_swing_offset(0, true))
	rl.DrawText(title, tx + tdx + 3, ty + 3, tsize, {0, 0, 0, 160}) // drop shadow
	rl.DrawText(title, tx + tdx, ty, tsize, MENU_TITLE_GREEN)

	for item, i in main_menu_items {
		rect := main_menu_item_rect(i)
		rect.x += menu_swing_offset(MENU_INTRO_STAGGER * f32(i + 1), i % 2 == 0)
		draw_menu_button(rect, item, i == g.menu_sel)
	}

	// During the Play outro the hint line and cursor vanish immediately (they'd
	// invite input the outro ignores) and the veil eases the whole scene to black --
	// quadratic, so darkness builds gently before committing.
	if g.menu_outro {
		t := clamp((g.menu_outro_t - MENU_FADE_DELAY) / MENU_FADE_DUR, 0, 1)
		rl.DrawRectangle(0, 0, sw, sh, {0, 0, 0, u8(255 * t * t)})
		return
	}

	draw_prompt_hint(
		{{&g.menu_prompts.nav_v, "Move"}, {&g.menu_prompts.confirm, "Select"}},
	)
	draw_cursor()
}

// --- name entry screen ---------------------------------------------------------

// Shown between Play and the run: the player types a hero name for this session
// (nothing is persisted). Enter, the pad's A, or the Begin button confirms; an
// empty box falls back to the default. Esc backs out to the title. Confirming
// doesn't start the run directly -- it returns to the main menu with the Play
// outro already running, so the existing swing-out/fade hand-off is reused.

NAME_MAX_LEN :: 12
NAME_DEFAULT :: "HERO"

name_entry_box_rect :: proc() -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	return {sw / 2 - MENU_BTN_W / 2, sh * 0.42, MENU_BTN_W, MENU_BTN_H}
}

name_entry_begin_rect :: proc() -> rl.Rectangle {
	box := name_entry_box_rect()
	return {box.x, box.y + MENU_BTN_H + MENU_BTN_GAP * 2.5, MENU_BTN_W, MENU_BTN_H}
}

name_entry_update :: proc(dt: f32) {
	g.menu_time += dt // the backdrop keeps drifting behind the box

	// Drain this frame's typed characters into the name. Printable ASCII only, and
	// input past the cap is dropped rather than scrolling the box.
	for {
		ch := rl.GetCharPressed()
		if ch == 0 {
			break
		}
		if ch >= 32 && ch < 127 && g.name_len < NAME_MAX_LEN {
			g.name_buf[g.name_len] = u8(ch)
			g.name_len += 1
			g.name_buf[g.name_len] = 0
		}
	}
	// Backspace deletes, repeating while held so clearing a name isn't a tap-fest.
	if (rl.IsKeyPressed(.BACKSPACE) || rl.IsKeyPressedRepeat(.BACKSPACE)) && g.name_len > 0 {
		g.name_len -= 1
		g.name_buf[g.name_len] = 0
	}

	if input_menu_back() {
		g.screen = .Main_Menu
		return
	}

	// Confirm on Enter or the pad's A. input_menu_confirm isn't used here: it also
	// answers to Space, which has to stay typeable inside the name.
	confirm := rl.IsKeyPressed(.ENTER) || rl.IsGamepadButtonPressed(GAMEPAD_ID, .RIGHT_FACE_DOWN)
	if input.device == .Mouse_Keyboard {
		m := rl.GetMousePosition()
		if rl.CheckCollisionPointRec(m, name_entry_begin_rect()) && rl.IsMouseButtonPressed(.LEFT) {
			confirm = true
		}
	}
	if confirm {
		rl.PlaySound(sfx.ui_confirm)
		name_entry_finish()
	}
}

name_entry_finish :: proc() {
	// Trim trailing spaces so " " can't sneak through as a name; an empty (or
	// all-space) box falls back to the default.
	for g.name_len > 0 && g.name_buf[g.name_len - 1] == ' ' {
		g.name_len -= 1
		g.name_buf[g.name_len] = 0
	}
	if g.name_len == 0 {
		copy(g.name_buf[:], NAME_DEFAULT)
		g.name_len = len(NAME_DEFAULT)
		g.name_buf[g.name_len] = 0
	}
	g.screen = .Main_Menu
	g.menu_outro = true
	g.menu_outro_t = 0
}

name_entry_draw :: proc() {
	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()

	// Same drifting boss-arena backdrop as the title, so the detour reads as part
	// of the same scene.
	scene_cam := rl.Camera2D {
		target = {g.menu_time * MENU_PBG_SPEED, 0},
		zoom   = 1,
	}
	parallax_draw(g.menu_tilemap, scene_cam)

	title: cstring = "NAME YOUR HERO"
	tsize: i32 = 64
	tw := rl.MeasureText(title, tsize)
	tx := sw / 2 - tw / 2
	ty := i32(f32(sh) * 0.42) - tsize - 48
	rl.DrawText(title, tx + 3, ty + 3, tsize, {0, 0, 0, 160}) // drop shadow
	rl.DrawText(title, tx, ty, tsize, MENU_TITLE_GREEN)

	// The text box: menu-button styling with the accent frame, always "selected".
	box := name_entry_box_rect()
	rl.DrawRectangleRec(box, {24, 30, 44, 235})
	rl.DrawRectangleLinesEx(box, 3, MENU_ACCENT)

	fsize: i32 = 28
	cy := i32(box.y + box.height / 2) - fsize / 2
	if g.name_len > 0 {
		name := cstring(&g.name_buf[0])
		nw := rl.MeasureText(name, fsize)
		nx := i32(box.x + box.width / 2) - nw / 2
		rl.DrawText(name, nx, cy, fsize, {255, 245, 220, 255})
		// Blinking caret after the text while there's room to keep typing.
		if g.name_len < NAME_MAX_LEN && int(g.menu_time * 2) % 2 == 0 {
			rl.DrawRectangle(nx + nw + 5, cy, 3, fsize, MENU_ACCENT)
		}
	} else {
		// Empty box: ghost of the default name the run will fall back to.
		nw := rl.MeasureText(NAME_DEFAULT, fsize)
		nx := i32(box.x + box.width / 2) - nw / 2
		rl.DrawText(NAME_DEFAULT, nx, cy, fsize, {200, 210, 225, 90})
		if int(g.menu_time * 2) % 2 == 0 {
			rl.DrawRectangle(nx - 8, cy, 3, fsize, MENU_ACCENT)
		}
	}

	// Character budget, tucked under the box.
	counter := rl.TextFormat("%d / %d", i32(g.name_len), i32(NAME_MAX_LEN))
	rl.DrawText(counter, i32(box.x + box.width) - rl.MeasureText(counter, 16), i32(box.y + box.height) + 8, 16, {150, 165, 190, 255})

	draw_menu_button(name_entry_begin_rect(), "Begin", true)

	draw_prompt_hint(
		{{&g.menu_prompts.confirm, "Begin"}, {&g.menu_prompts.back, "Back"}},
	)
	draw_cursor()
}

// --- pause overlay -----------------------------------------------------------

// The pause menu reuses the main-menu button concept but draws as a translucent
// overlay over the frozen, still-visible world (see playing_draw). It's not a
// Game_Screen: it lives inside Playing via g.paused, so the run is never torn down.
pause_menu_items := [4]cstring{"Resume", "Controls", "Options", "Quit to Title"}

pause_menu_item_rect :: proc(i: int) -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	y0 := sh * 0.42
	return {
		sw / 2 - MENU_BTN_W / 2,
		y0 + f32(i) * (MENU_BTN_H + MENU_BTN_GAP),
		MENU_BTN_W,
		MENU_BTN_H,
	}
}

pause_menu_update :: proc() {
	n := len(pause_menu_items)

	// Esc / Start (or B) closes the overlay just like it opened it.
	if input_menu_back() {
		g.paused = false
		return
	}

	if input.device == .Mouse_Keyboard {
		m := rl.GetMousePosition()
		for i in 0 ..< n {
			if rl.CheckCollisionPointRec(m, pause_menu_item_rect(i)) {
				if g.pause_sel != i {
					rl.PlaySound(sfx.ui_nav)
				}
				g.pause_sel = i
				if rl.IsMouseButtonPressed(.LEFT) {
					rl.PlaySound(sfx.ui_confirm)
					pause_menu_activate(i)
					return
				}
			}
		}
	}

	if nav := input_menu_nav_v(); nav != 0 {
		g.pause_sel = (g.pause_sel + nav + n) % n
	}
	if input_menu_confirm() {
		pause_menu_activate(g.pause_sel)
	}
}

pause_menu_activate :: proc(i: int) {
	switch i {
	case 0:
		g.paused = false
	case 1:
		g.menu_return_screen = .Playing
		g.screen = .Controls
	case 2:
		g.menu_return_screen = .Playing
		g.screen = .Options
		g.options_sel = 0
	case 3:
		// Abandon the run and return to the title; restart_game wipes progress and
		// reloads level 1 so a later Play starts clean.
		g.paused = false
		restart_game()
		g.screen = .Main_Menu
		g.menu_sel = 0
		g.menu_intro_t = 0
	}
}

pause_menu_draw :: proc() {
	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()

	// Translucent veil so the frozen world still reads through the overlay.
	rl.DrawRectangle(0, 0, sw, sh, {8, 12, 20, 170})

	title: cstring = "PAUSED"
	tsize: i32 = 72
	tw := rl.MeasureText(title, tsize)
	tx := sw / 2 - tw / 2
	ty := i32(f32(sh) * 0.42) - tsize - 30
	rl.DrawText(title, tx + 3, ty + 3, tsize, {0, 0, 0, 160}) // drop shadow
	rl.DrawText(title, tx, ty, tsize, MENU_TITLE_GREEN)

	for item, i in pause_menu_items {
		draw_menu_button(pause_menu_item_rect(i), item, i == g.pause_sel)
	}

	draw_prompt_hint(
		{
			{&g.menu_prompts.nav_v, "Move"},
			{&g.menu_prompts.confirm, "Select"},
			{&g.menu_prompts.back, "Resume"},
		},
	)
	draw_cursor()
}

// --- game over screen --------------------------------------------------------

// The death screen reuses the menu-button style over a darkened freeze-frame of
// the world. Like the pause overlay it lives inside Playing (via g.game_over), so
// the run isn't torn down until the player picks an option here. Restarting is
// menu-only by design -- there is deliberately no key/button shortcut for it, so
// a stray press can never throw away a death screen the player meant to read.
game_over_menu_items := [3]cstring{"Restart", "Quit to Title", "Quit Game"}

game_over_menu_item_rect :: proc(i: int) -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	y0 := sh * 0.50
	return {
		sw / 2 - MENU_BTN_W / 2,
		y0 + f32(i) * (MENU_BTN_H + MENU_BTN_GAP),
		MENU_BTN_W,
		MENU_BTN_H,
	}
}

game_over_menu_update :: proc() {
	n := len(game_over_menu_items)

	if input.device == .Mouse_Keyboard {
		m := rl.GetMousePosition()
		for i in 0 ..< n {
			if rl.CheckCollisionPointRec(m, game_over_menu_item_rect(i)) {
				if g.game_over_sel != i {
					rl.PlaySound(sfx.ui_nav)
				}
				g.game_over_sel = i
				if rl.IsMouseButtonPressed(.LEFT) {
					rl.PlaySound(sfx.ui_confirm)
					game_over_menu_activate(i)
					return
				}
			}
		}
	}

	if nav := input_menu_nav_v(); nav != 0 {
		g.game_over_sel = (g.game_over_sel + nav + n) % n
	}
	if input_menu_confirm() {
		game_over_menu_activate(g.game_over_sel)
	}
}

game_over_menu_activate :: proc(i: int) {
	switch i {
	case 0:
		// Start the next run immediately without leaving Playing (both paths clear
		// g.game_over via load_level): resume at the banked checkpoint with progress
		// intact, or wipe and drop back into the base hub when there isn't one.
		if g.checkpoint_set {
			checkpoint_respawn()
		} else {
			restart_game()
		}
	case 1:
		// Abandon the run and return to the title; restart_game wipes progress and
		// reloads the base so a later Play starts clean.
		g.game_over = false
		restart_game()
		g.screen = .Main_Menu
		g.menu_sel = 0
		g.menu_intro_t = 0
	case 2:
		quit_game()
	}
}

game_over_menu_draw :: proc() {
	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()

	// Darkened veil over the frozen world.
	rl.DrawRectangle(0, 0, sw, sh, {0, 0, 0, 170})

	title: cstring = "YOU DIED"
	tsize: i32 = 72
	tw := rl.MeasureText(title, tsize)
	tx := sw / 2 - tw / 2
	ty := i32(f32(sh) * 0.50) - tsize - 30
	rl.DrawText(title, tx + 3, ty + 3, tsize, {0, 0, 0, 160}) // drop shadow
	rl.DrawText(title, tx, ty, tsize, {230, 60, 50, 255})

	for item, i in game_over_menu_items {
		draw_menu_button(game_over_menu_item_rect(i), item, i == g.game_over_sel)
	}

	draw_prompt_hint(
		{{&g.menu_prompts.nav_v, "Move"}, {&g.menu_prompts.confirm, "Select"}},
	)
	draw_cursor()
}

// --- victory screen ----------------------------------------------------------

// Shown once Levera is down. Like the game-over screen it lives inside Playing (via
// g.victory) as a transparent overlay over the frozen, won world; it reports the run
// stats and offers the same two exits.
victory_menu_items := [2]cstring{"Quit to Title", "Quit Game"}

victory_menu_item_rect :: proc(i: int) -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	y0 := sh * 0.58
	return {
		sw / 2 - MENU_BTN_W / 2,
		y0 + f32(i) * (MENU_BTN_H + MENU_BTN_GAP),
		MENU_BTN_W,
		MENU_BTN_H,
	}
}

victory_menu_update :: proc() {
	n := len(victory_menu_items)

	if input.device == .Mouse_Keyboard {
		m := rl.GetMousePosition()
		for i in 0 ..< n {
			if rl.CheckCollisionPointRec(m, victory_menu_item_rect(i)) {
				if g.victory_sel != i {
					rl.PlaySound(sfx.ui_nav)
				}
				g.victory_sel = i
				if rl.IsMouseButtonPressed(.LEFT) {
					rl.PlaySound(sfx.ui_confirm)
					victory_menu_activate(i)
					return
				}
			}
		}
	}

	if nav := input_menu_nav_v(); nav != 0 {
		g.victory_sel = (g.victory_sel + nav + n) % n
	}
	if input_menu_confirm() {
		victory_menu_activate(g.victory_sel)
	}
}

victory_menu_activate :: proc(i: int) {
	switch i {
	case 0:
		// Back to the title; restart_game wipes the run (clearing g.victory) and reloads
		// level 1 so a later Play starts clean.
		restart_game()
		g.screen = .Main_Menu
		g.menu_sel = 0
		g.menu_intro_t = 0
	case 1:
		quit_game()
	}
}

victory_menu_draw :: proc() {
	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()

	// Transparent veil so the won world still reads through the overlay.
	rl.DrawRectangle(0, 0, sw, sh, {10, 20, 14, 150})

	title: cstring = "VICTORY"
	tsize: i32 = 80
	tw := rl.MeasureText(title, tsize)
	tx := sw / 2 - tw / 2
	ty := i32(f32(sh) * 0.30)
	rl.DrawText(title, tx + 3, ty + 3, tsize, {0, 0, 0, 160}) // drop shadow
	rl.DrawText(title, tx, ty, tsize, MENU_TITLE_GREEN)

	// Run stats: completion time and total kills, centered under the title.
	ssize: i32 = 30
	sy := ty + tsize + 24
	time_line := rl.TextFormat("Time   %s", format_run_time(g.run_time))
	kills_line := rl.TextFormat("Enemies Slain   %d", i32(g.enemies_killed))
	for line in ([2]cstring{time_line, kills_line}) {
		lw := rl.MeasureText(line, ssize)
		lx := sw / 2 - lw / 2
		rl.DrawText(line, lx + 2, sy + 2, ssize, {0, 0, 0, 160})
		rl.DrawText(line, lx, sy, ssize, rl.RAYWHITE)
		sy += ssize + 10
	}

	for item, i in victory_menu_items {
		draw_menu_button(victory_menu_item_rect(i), item, i == g.victory_sel)
	}

	draw_prompt_hint(
		{{&g.menu_prompts.nav_v, "Move"}, {&g.menu_prompts.confirm, "Select"}},
	)
	draw_cursor()
}

// --- controls screen ---------------------------------------------------------

// One row of the controls list: an action and the glyph(s) that trigger it on each
// device. kb2 is an optional second key (e.g. A + D for move); its texture id is 0
// when unused.
Control_Row :: struct {
	action: cstring,
	kb:     rl.Texture2D,
	kb2:    rl.Texture2D,
	pad:    rl.Texture2D,
}

KB_DIR :: "assets/sprites/input_prompts/keyboard_and_mouse/"
PAD_DIR :: "assets/sprites/input_prompts/Gamepad/"

// Build the controls table, mirroring the mappings in input.odin. Textures are
// freed in controls_destroy.
controls_load :: proc() -> []Control_Row {
	rows := make([]Control_Row, 8)
	rows[0] = {
		"Move",
		rl.LoadTexture(KB_DIR + "keyboard_a.png"),
		rl.LoadTexture(KB_DIR + "keyboard_d.png"),
		rl.LoadTexture(PAD_DIR + "xbox_stick_l.png"),
	}
	rows[1] = {"Aim", rl.LoadTexture(KB_DIR + "mouse.png"), {}, rl.LoadTexture(PAD_DIR + "xbox_stick_r.png")}
	rows[2] = {"Fire", rl.LoadTexture(KB_DIR + "mouse_left.png"), {}, rl.LoadTexture(PAD_DIR + "xbox_rt.png")}
	rows[3] = {"Special", rl.LoadTexture(KB_DIR + "mouse_right.png"), {}, rl.LoadTexture(PAD_DIR + "xbox_lt.png")}
	rows[4] = {"Jump", rl.LoadTexture(KB_DIR + "keyboard_space.png"), {}, rl.LoadTexture(PAD_DIR + "xbox_button_a.png")}
	rows[5] = {"Dash", rl.LoadTexture(KB_DIR + "keyboard_shift.png"), {}, rl.LoadTexture(PAD_DIR + "xbox_button_b.png")}
	rows[6] = {
		"Talk",
		rl.LoadTexture(KB_DIR + "keyboard_e.png"),
		{},
		rl.LoadTexture(PAD_DIR + "xbox_button_x.png"),
	}
	rows[7] = {
		"Upgrade Menu",
		rl.LoadTexture(KB_DIR + "keyboard_q.png"),
		{},
		rl.LoadTexture(PAD_DIR + "xbox_button_back.png"),
	}
	return rows
}

controls_destroy :: proc(rows: []Control_Row) {
	for r in rows {
		rl.UnloadTexture(r.kb)
		if r.kb2.id != 0 {
			rl.UnloadTexture(r.kb2)
		}
		rl.UnloadTexture(r.pad)
	}
	delete(rows)
}

controls_back_rect :: proc() -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	return {sw / 2 - 110, sh - 96, 220, 48}
}

controls_update :: proc() {
	if input_menu_back() || input_menu_confirm() {
		g.screen = g.menu_return_screen
		return
	}
	if input.device == .Mouse_Keyboard {
		m := rl.GetMousePosition()
		if rl.CheckCollisionPointRec(m, controls_back_rect()) && rl.IsMouseButtonPressed(.LEFT) {
			rl.PlaySound(sfx.ui_back)
			g.screen = g.menu_return_screen
		}
	}
}

controls_draw :: proc() {
	sw := rl.GetScreenWidth()

	title: cstring = "CONTROLS"
	tsize: i32 = 48
	tw := rl.MeasureText(title, tsize)
	rl.DrawText(title, sw / 2 - tw / 2, 48, tsize, {235, 245, 255, 255})

	block_w: f32 = 560
	x0 := f32(sw) / 2 - block_w / 2
	action_x := i32(x0)
	kb_x := x0 + 280
	pad_x := x0 + 440
	row_h: f32 = 46
	icon_h: f32 = 32
	start_y: f32 = 150

	hcolor := rl.Color{150, 170, 200, 255}
	rl.DrawText("ACTION", action_x, i32(start_y) - 28, 18, hcolor)
	rl.DrawText("KB / MOUSE", i32(kb_x), i32(start_y) - 28, 18, hcolor)
	rl.DrawText("GAMEPAD", i32(pad_x), i32(start_y) - 28, 18, hcolor)

	for r, i in g.control_rows {
		y := start_y + f32(i) * row_h
		rl.DrawText(r.action, action_x, i32(y) + 8, 22, {220, 230, 245, 255})
		ix := kb_x
		ix += draw_icon(r.kb, ix, y, icon_h) + 8
		if r.kb2.id != 0 {
			rl.DrawText("/", i32(ix), i32(y) + 6, 20, hcolor)
			ix += 14
			ix += draw_icon(r.kb2, ix, y, icon_h) + 8
		}
		draw_icon(r.pad, pad_x, y, icon_h)
	}

	draw_menu_button(controls_back_rect(), "Back", true)
	draw_prompt_hint({{&g.menu_prompts.back, "Back"}})
	draw_cursor()
}

// --- options screen ----------------------------------------------------------

OPT_COUNT :: 4 // number of sliders; the Back button is row index OPT_COUNT
OPT_ROW_H :: 60.0
OPT_LABEL_W :: 210.0
OPT_SLIDER_W :: 320.0
OPT_SLIDER_H :: 10.0

// The settings field a slider drives, plus its range and label. Returns the value
// by pointer so the menu writes settings directly.
options_slider :: proc(i: int) -> (val: ^f32, vmin: f32, vmax: f32, label: cstring) {
	switch i {
	case 0:
		return &settings.master_volume, 0, 1, "Master Volume"
	case 1:
		return &settings.music_volume, 0, 1, "Music Volume"
	case 2:
		return &settings.sfx_volume, 0, 1, "SFX Volume"
	case 3:
		return &settings.aim_deadzone, AIM_DEADZONE_MIN, AIM_DEADZONE_MAX, "Aim Dead Zone"
	}
	return nil, 0, 1, ""
}

options_block_top :: proc() -> f32 {
	return f32(rl.GetScreenHeight()) * 0.30
}

options_row_rect :: proc(i: int) -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	w: f32 = OPT_LABEL_W + 30 + OPT_SLIDER_W + 90 // label + slider + value readout
	return {sw / 2 - w / 2, options_block_top() + f32(i) * OPT_ROW_H, w, OPT_ROW_H}
}

options_slider_rect :: proc(i: int) -> rl.Rectangle {
	row := options_row_rect(i)
	return {row.x + OPT_LABEL_W + 30, row.y + OPT_ROW_H / 2 - OPT_SLIDER_H / 2, OPT_SLIDER_W, OPT_SLIDER_H}
}

options_back_rect :: proc() -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	y := options_block_top() + f32(OPT_COUNT) * OPT_ROW_H + 28
	return {sw / 2 - 110, y, 220, 48}
}

options_update :: proc(dt: f32) {
	rows := OPT_COUNT + 1 // sliders + Back

	if nav := input_menu_nav_v(); nav != 0 {
		g.options_sel = (g.options_sel + nav + rows) % rows
	}

	// Mouse: hovering a row selects it, dragging across a slider sets its value.
	if input.device == .Mouse_Keyboard {
		m := rl.GetMousePosition()
		for i in 0 ..< OPT_COUNT {
			if rl.CheckCollisionPointRec(m, options_row_rect(i)) {
				if g.options_sel != i {
					rl.PlaySound(sfx.ui_nav)
				}
				g.options_sel = i
			}
		}
		if rl.CheckCollisionPointRec(m, options_back_rect()) {
			if g.options_sel != OPT_COUNT {
				rl.PlaySound(sfx.ui_nav)
			}
			g.options_sel = OPT_COUNT
		}
		if rl.IsMouseButtonDown(.LEFT) {
			for i in 0 ..< OPT_COUNT {
				track := options_slider_rect(i)
				hit := track
				hit.y -= 14
				hit.height += 28 // fatten the grab band so the thin track is easy to hit
				if rl.CheckCollisionPointRec(m, hit) {
					val, vmin, vmax, _ := options_slider(i)
					t := clamp((m.x - track.x) / track.width, 0, 1)
					val^ = vmin + t * (vmax - vmin)
					g.options_sel = i
				}
			}
		}
	}

	// Keyboard / gamepad: left-right adjusts the highlighted slider.
	if g.options_sel < OPT_COUNT {
		if adj := input_menu_adjust(); adj != 0 {
			val, vmin, vmax, _ := options_slider(g.options_sel)
			rate := (vmax - vmin) * 0.7 // ~1.4s to sweep the full range held
			val^ = clamp(val^ + adj * rate * dt, vmin, vmax)
		}
	}

	settings_apply_audio() // volumes take effect live as the sliders move

	// Confirm on Back, or back out from anywhere.
	if g.options_sel == OPT_COUNT && input_menu_confirm() {
		g.screen = g.menu_return_screen
		return
	}
	if input.device == .Mouse_Keyboard {
		m := rl.GetMousePosition()
		if rl.CheckCollisionPointRec(m, options_back_rect()) && rl.IsMouseButtonPressed(.LEFT) {
			rl.PlaySound(sfx.ui_back)
			g.screen = g.menu_return_screen
			return
		}
	}
	if input_menu_back() {
		g.screen = g.menu_return_screen
	}
}

options_draw :: proc() {
	sw := rl.GetScreenWidth()

	title: cstring = "OPTIONS"
	tsize: i32 = 48
	tw := rl.MeasureText(title, tsize)
	rl.DrawText(title, sw / 2 - tw / 2, 48, tsize, {235, 245, 255, 255})

	for i in 0 ..< OPT_COUNT {
		val, vmin, vmax, label := options_slider(i)
		row := options_row_rect(i)
		selected := g.options_sel == i

		if selected {
			rl.DrawRectangleRec(row, {255, 255, 255, 16})
		}
		lcolor := selected ? rl.Color{255, 245, 220, 255} : rl.Color{205, 215, 230, 255}
		rl.DrawText(label, i32(row.x) + 6, i32(row.y + OPT_ROW_H / 2) - 11, 22, lcolor)

		track := options_slider_rect(i)
		draw_slider(track, val^, vmin, vmax, selected)

		// Percentage readout to the right of the track (dead zone reads as a % of
		// stick travel too, which is intuitive enough for the knob).
		pct := i32(val^ * 100 + 0.5)
		rl.DrawText(
			rl.TextFormat("%d%%", pct),
			i32(track.x + track.width) + 16,
			i32(track.y + track.height / 2) - 9,
			18,
			{220, 230, 245, 255},
		)
	}

	draw_menu_button(options_back_rect(), "Back", g.options_sel == OPT_COUNT)
	draw_prompt_hint(
		{
			{&g.menu_prompts.nav_v, "Select"},
			{&g.menu_prompts.nav_h, "Adjust"},
			{&g.menu_prompts.back, "Back"},
		},
	)
	draw_cursor()
}

// --- shared widgets ----------------------------------------------------------

draw_menu_button :: proc(rect: rl.Rectangle, label: cstring, selected: bool) {
	bg := selected ? rl.Color{40, 55, 80, 255} : rl.Color{24, 30, 44, 235}
	border := selected ? MENU_ACCENT : rl.Color{90, 110, 140, 255}
	rl.DrawRectangleRec(rect, bg)
	rl.DrawRectangleLinesEx(rect, selected ? 3 : 2, border)

	fsize: i32 = 28
	tw := rl.MeasureText(label, fsize)
	color := selected ? rl.Color{255, 245, 220, 255} : rl.Color{200, 210, 225, 255}
	rl.DrawText(label, i32(rect.x + rect.width / 2) - tw / 2, i32(rect.y + rect.height / 2) - fsize / 2, fsize, color)
}

// Draw a horizontal slider: track, filled portion, and a knob at the value. `t` is
// the normalized fill. The accent color marks the selected slider.
draw_slider :: proc(track: rl.Rectangle, value, vmin, vmax: f32, selected: bool) {
	t := clamp((value - vmin) / (vmax - vmin), 0, 1)

	rl.DrawRectangleRec(track, {30, 38, 54, 255})
	rl.DrawRectangleLinesEx(track, 1, {90, 110, 140, 255})

	fill := track
	fill.width = track.width * t
	fcolor := selected ? MENU_ACCENT : rl.Color{120, 160, 210, 255}
	rl.DrawRectangleRec(fill, fcolor)

	knob := rl.Vector2{track.x + track.width * t, track.y + track.height / 2}
	kr: f32 = selected ? 9 : 7
	rl.DrawCircleV(knob, kr, fcolor)
	rl.DrawCircleV(knob, kr - 2.5, {20, 26, 38, 255})
}

// The drawn width of an input glyph scaled to height `h` (preserving aspect). A
// zeroed texture measures 0. Lets the hint line size itself before laying icons out.
icon_width :: proc(tex: rl.Texture2D, h: f32) -> f32 {
	if tex.id == 0 || tex.height == 0 {
		return 0
	}
	return f32(tex.width) * (h / f32(tex.height))
}

// Draw an input glyph at height `h` (preserving aspect), returning its drawn width
// so callers can lay icons out in a row. A zeroed texture draws nothing.
draw_icon :: proc(tex: rl.Texture2D, x, y, h: f32) -> f32 {
	w := icon_width(tex, h)
	if w == 0 {
		return 0
	}
	src := rl.Rectangle{0, 0, f32(tex.width), f32(tex.height)}
	dst := rl.Rectangle{x, y, w, h}
	rl.DrawTexturePro(tex, src, dst, {0, 0}, 0, rl.WHITE)
	return w
}

// --- prompt hint line --------------------------------------------------------

// A glyph that has a keyboard/mouse face and a gamepad face. The hint line picks
// whichever matches the device the player is currently driving (see input.device),
// so prompts read as the actual key on KB/M and the actual button on a pad.
Menu_Glyph :: struct {
	kb:  rl.Texture2D,
	pad: rl.Texture2D,
}

// The glyph set used by the menu hint lines: vertical/horizontal navigation, confirm
// and back. Loaded once in init (g.menu_prompts), freed in shutdown.
Menu_Prompts :: struct {
	nav_v:   Menu_Glyph,
	nav_h:   Menu_Glyph,
	confirm: Menu_Glyph,
	back:    Menu_Glyph,
}

menu_prompts_load :: proc() -> Menu_Prompts {
	return Menu_Prompts {
		nav_v = {
			rl.LoadTexture(KB_DIR + "keyboard_arrows_vertical.png"),
			rl.LoadTexture(PAD_DIR + "xbox_dpad_vertical.png"),
		},
		nav_h = {
			rl.LoadTexture(KB_DIR + "keyboard_arrows_horizontal.png"),
			rl.LoadTexture(PAD_DIR + "xbox_dpad_horizontal.png"),
		},
		confirm = {
			rl.LoadTexture(KB_DIR + "keyboard_enter.png"),
			rl.LoadTexture(PAD_DIR + "xbox_button_a.png"),
		},
		back = {
			rl.LoadTexture(KB_DIR + "keyboard_escape.png"),
			rl.LoadTexture(PAD_DIR + "xbox_button_b.png"),
		},
	}
}

menu_prompts_destroy :: proc(p: Menu_Prompts) {
	for gl in ([]Menu_Glyph{p.nav_v, p.nav_h, p.confirm, p.back}) {
		rl.UnloadTexture(gl.kb)
		rl.UnloadTexture(gl.pad)
	}
}

// One glyph + label pair in a hint line, e.g. (nav_v, "Move").
Hint_Item :: struct {
	glyph: ^Menu_Glyph,
	label: cstring,
}

// The face of `gl` for the active device.
menu_glyph_tex :: proc(gl: ^Menu_Glyph) -> rl.Texture2D {
	return input.device == .Gamepad ? gl.pad : gl.kb
}

// Instruction line centered along the bottom of a menu screen, built from real input
// glyphs followed by their action labels. The glyphs track the active device so the
// hint always shows the control the player is actually holding.
draw_prompt_hint :: proc(items: []Hint_Item) {
	glyph_h: f32 = 24
	fsize: i32 = 16
	icon_pad: f32 = 6 // glyph -> its label
	group_gap: f32 = 26 // one (glyph,label) -> the next
	color := rl.Color{150, 165, 190, 255}

	total: f32 = 0
	for it, i in items {
		total += icon_width(menu_glyph_tex(it.glyph), glyph_h) + icon_pad + f32(rl.MeasureText(it.label, fsize))
		if i < len(items) - 1 {
			total += group_gap
		}
	}

	x := f32(rl.GetScreenWidth()) / 2 - total / 2
	y := f32(rl.GetScreenHeight()) - 42
	for it in items {
		x += draw_icon(menu_glyph_tex(it.glyph), x, y, glyph_h) + icon_pad
		rl.DrawText(it.label, i32(x), i32(y + (glyph_h - f32(fsize)) / 2), fsize, color)
		x += f32(rl.MeasureText(it.label, fsize)) + group_gap
	}
}
