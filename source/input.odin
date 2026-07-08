// Input abstraction: merges keyboard/mouse with a gamepad so the rest of the
// game asks "is jump pressed?" / "where am I aiming?" without caring about the
// device. The right stick drives a twin-stick-shooter aim: push it to point the
// rifle and (past a threshold) auto-fire in that direction.
//
// Aim follows a "last device wins" model: we track which device the player most
// recently used and read aim/fire from only that one. This avoids the classic
// bug where a controller's resting stick drift fights the mouse cursor for the
// crosshair. Movement and the discrete action buttons stay live on both devices
// at once -- there the deadzone (sticks) and edge detection (buttons) already
// keep idle hardware quiet, so there's nothing to arbitrate.

package game

import "core:log"
import "core:strings"
import rl "vendor:raylib"

// We only ever read player one's controller.
GAMEPAD_ID :: 0

// Below this, a stick reading is treated as centered (noise/rest drift). The
// movement stick uses a fixed per-axis floor; the aim stick uses a *radial* dead
// zone (see input_aim_point) whose size is player-adjustable via
// `settings.aim_deadzone`, so the rifle doesn't twitch toward resting drift.
MOVE_DEADZONE :: 0.20
// Analog triggers read 0..1; past this they count as a digital press.
TRIGGER_THRESHOLD :: 0.5
// How far out along the right stick we project the aim point. Only the direction
// matters to the aim code, so any positive distance past the barrel works.
AIM_PROJECT_DIST :: 200.0

// Which physical device the player is currently driving. The aim/fire path reads
// from whichever this names; it flips the instant the other device sees real
// input (see input_begin_frame). Mouse_Keyboard is the zero value, so that's the
// default before anything is touched.
Input_Device :: enum {
	Mouse_Keyboard,
	Gamepad,
}

Input :: struct {
	device:       Input_Device,
	special_held: bool, // last frame's left-trigger state, for special-attack edge detection
}

input: Input

// Load third-party controller mappings (SDL_GameControllerDB format) so a wide
// range of pads report standard button/axis layouts. Built-in raylib mappings
// still cover common pads if this file is missing.
input_init :: proc() {
	data, ok := read_entire_file("assets/gamecontrollerdb.txt", context.temp_allocator)
	if !ok {
		log.warn("gamecontrollerdb.txt not found; using built-in gamepad mappings only")
		return
	}
	mappings := strings.clone_to_cstring(string(data), context.temp_allocator)
	rl.SetGamepadMappings(mappings)
}

// Re-evaluate the active device for this frame. Switch to whichever device shows
// genuine input; if neither does, keep the last one (so a momentary lull doesn't
// reset the crosshair). Call once at the top of the frame, before any input is
// read. Gamepad is checked first so that on a true tie it wins -- a thumb on a
// stick is a clearer "I'm on the pad" signal than a resting key.
input_begin_frame :: proc() {
	if gamepad_input_active() {
		input.device = .Gamepad
	} else if mouse_kb_input_active() {
		input.device = .Mouse_Keyboard
	}
}

// Horizontal move intent in [-1, 1]. Keyboard (full tilt) wins when held; else
// the left stick gives analog control. The deadzone is rescaled so the value
// eases up from 0 instead of snapping to the floor. Stays live on both devices:
// the deadzone already silences a resting stick, so there's nothing to arbitrate.
input_move_x :: proc() -> f32 {
	dir: f32 = 0
	if rl.IsKeyDown(.LEFT) || rl.IsKeyDown(.A) {
		dir -= 1
	}
	if rl.IsKeyDown(.RIGHT) || rl.IsKeyDown(.D) {
		dir += 1
	}
	if dir != 0 {
		return dir
	}
	return apply_deadzone(rl.GetGamepadAxisMovement(GAMEPAD_ID, .LEFT_X), MOVE_DEADZONE)
}

// Jump edge: keyboard or the gamepad's bottom face button (A / cross).
input_jump_pressed :: proc() -> bool {
	if rl.IsKeyPressed(.SPACE) || rl.IsKeyPressed(.UP) || rl.IsKeyPressed(.W) {
		return true
	}
	return rl.IsGamepadButtonPressed(GAMEPAD_ID, .RIGHT_FACE_DOWN)
}

// Dash edge: shift, or the right face button (B / circle) -- reachable with the
// thumb still resting near the face buttons for a quick dodge flick.
input_dash_pressed :: proc() -> bool {
	if rl.IsKeyPressed(.LEFT_SHIFT) || rl.IsKeyPressed(.RIGHT_SHIFT) {
		return true
	}
	return rl.IsGamepadButtonPressed(GAMEPAD_ID, .RIGHT_FACE_RIGHT)
}

// Special-attack edge (fireball): right mouse button, or the gamepad's left
// trigger. The trigger is an analog axis, so we edge-detect it ourselves against
// last frame's state (the mouse button is already edge-detected by raylib).
input_special_pressed :: proc() -> bool {
	pressed := rl.IsMouseButtonPressed(.RIGHT)
	down := rl.GetGamepadAxisMovement(GAMEPAD_ID, .LEFT_TRIGGER) > TRIGGER_THRESHOLD
	if down && !input.special_held {
		pressed = true
	}
	input.special_held = down
	return pressed
}

// Edge for claiming an offered upgrade from the HUD prompt: the Q key, or the
// gamepad's back/select button (the left-of-center menu button).
input_upgrade_pressed :: proc() -> bool {
	if rl.IsKeyPressed(.Q) {
		return true
	}
	return rl.IsGamepadButtonPressed(GAMEPAD_ID, .MIDDLE_LEFT)
}

// Pause toggle edge for live play: Escape, or the gamepad's start button. The same
// press resumes from the pause menu (input_menu_back also covers Escape/B there).
input_pause_pressed :: proc() -> bool {
	return rl.IsKeyPressed(.ESCAPE) || rl.IsGamepadButtonPressed(GAMEPAD_ID, .MIDDLE_RIGHT)
}

// Interact edge: talk to an NPC the player is standing next to. E, or the
// gamepad's left face button of the right cluster (X / square).
input_interact_pressed :: proc() -> bool {
	if rl.IsKeyPressed(.E) {
		return true
	}
	return rl.IsGamepadButtonPressed(GAMEPAD_ID, .RIGHT_FACE_LEFT)
}

// Advance edge for an open dialogue box: complete the reveal / step to the next
// line. The interact button again, plus the menu confirm faces -- but read raw
// (no ui_confirm click) so paging through a conversation stays quiet under the
// voice blips.
input_dialogue_advance :: proc() -> bool {
	return(
		rl.IsKeyPressed(.E) ||
		rl.IsKeyPressed(.ENTER) ||
		rl.IsKeyPressed(.SPACE) ||
		rl.IsGamepadButtonPressed(GAMEPAD_ID, .RIGHT_FACE_DOWN) ||
		rl.IsGamepadButtonPressed(GAMEPAD_ID, .RIGHT_FACE_LEFT) \
	)
}

// --- menu navigation (used by the upgrade choice screen) ---------------------
//
// Each of these is read once per frame by whichever menu is active, so they double
// as the one place to play the menu feedback clicks: the cue belongs with the edge
// that triggered it, and every menu inherits it for free.

// Horizontal menu step this frame: -1 (left) or +1 (right) on a fresh press of the
// arrow/WASD keys or the D-pad, else 0. Edge-detected so the highlight moves one
// card per tap rather than racing across.
input_menu_nav :: proc() -> int {
	if rl.IsKeyPressed(.LEFT) ||
	   rl.IsKeyPressed(.A) ||
	   rl.IsGamepadButtonPressed(GAMEPAD_ID, .LEFT_FACE_LEFT) {
		rl.PlaySound(sfx.ui_nav)
		return -1
	}
	if rl.IsKeyPressed(.RIGHT) ||
	   rl.IsKeyPressed(.D) ||
	   rl.IsGamepadButtonPressed(GAMEPAD_ID, .LEFT_FACE_RIGHT) {
		rl.PlaySound(sfx.ui_nav)
		return 1
	}
	return 0
}

// Confirm edge for a menu selection: Enter/Space, or the gamepad's bottom face
// button (A / cross).
input_menu_confirm :: proc() -> bool {
	if rl.IsKeyPressed(.ENTER) ||
	   rl.IsKeyPressed(.SPACE) ||
	   rl.IsGamepadButtonPressed(GAMEPAD_ID, .RIGHT_FACE_DOWN) {
		rl.PlaySound(sfx.ui_confirm)
		return true
	}
	return false
}

// A number-key shortcut (1..3) pressed this frame, or 0 if none -- lets the player
// jump straight to a menu entry.
input_menu_index :: proc() -> int {
	if rl.IsKeyPressed(.ONE) {
		return 1
	}
	if rl.IsKeyPressed(.TWO) {
		return 2
	}
	if rl.IsKeyPressed(.THREE) {
		return 3
	}
	return 0
}

// Vertical menu step this frame: -1 (up) or +1 (down) on a fresh press of the
// arrow/WS keys or the D-pad, else 0. Edge-detected so the highlight moves one row
// per tap. Used by the main menu and options list.
input_menu_nav_v :: proc() -> int {
	if rl.IsKeyPressed(.UP) ||
	   rl.IsKeyPressed(.W) ||
	   rl.IsGamepadButtonPressed(GAMEPAD_ID, .LEFT_FACE_UP) {
		rl.PlaySound(sfx.ui_nav)
		return -1
	}
	if rl.IsKeyPressed(.DOWN) ||
	   rl.IsKeyPressed(.S) ||
	   rl.IsGamepadButtonPressed(GAMEPAD_ID, .LEFT_FACE_DOWN) {
		rl.PlaySound(sfx.ui_nav)
		return 1
	}
	return 0
}

// Analog adjust intent for a slider in [-1, 1]: held left/right keys or D-pad give
// full tilt, else the left stick eases it. Held (not edge-detected) so dragging a
// slider with the stick is smooth; the caller scales by dt.
input_menu_adjust :: proc() -> f32 {
	dir: f32 = 0
	if rl.IsKeyDown(.LEFT) || rl.IsKeyDown(.A) || rl.IsGamepadButtonDown(GAMEPAD_ID, .LEFT_FACE_LEFT) {
		dir -= 1
	}
	if rl.IsKeyDown(.RIGHT) || rl.IsKeyDown(.D) || rl.IsGamepadButtonDown(GAMEPAD_ID, .LEFT_FACE_RIGHT) {
		dir += 1
	}
	if dir != 0 {
		return dir
	}
	return apply_deadzone(rl.GetGamepadAxisMovement(GAMEPAD_ID, .LEFT_X), MOVE_DEADZONE)
}

// Back/cancel edge for a menu: Escape, or the gamepad's right face button (B /
// circle). Escape no longer closes the window (see SetExitKey in init), so it's
// free to mean "back" here.
input_menu_back :: proc() -> bool {
	if rl.IsKeyPressed(.ESCAPE) || rl.IsGamepadButtonPressed(GAMEPAD_ID, .RIGHT_FACE_RIGHT) {
		rl.PlaySound(sfx.ui_back)
		return true
	}
	return false
}

// World point the rifle should aim at, plus whether there's fresh aim input to
// apply. On mouse this is always the cursor (ok = true). On gamepad it's a point
// projected along the right stick -- but only when the stick is pushed past its
// deadzone; a centered stick returns ok = false so the caller holds the last aim
// angle instead of snapping the rifle to some default.
//
// The dead zone here is RADIAL: we test the stick vector's magnitude and, past it,
// keep the raw direction. Dead-zoning each axis on its own (the old behavior) warps
// the angle -- it zeroes the smaller component, snapping aim to horizontal/vertical
// and bending diagonals toward the dominant axis. Radial keeps "the rifle points
// exactly where the thumb points," with a clean circular dead spot in the middle.
//
// strength is how far past the dead zone the stick is pushed, remapped to 0..1
// (dead-zone edge = 0, full deflection = 1). Direction alone decides *where* the
// aim points; strength lets the caller decide *how urgently* to follow it, so a
// grazed stick nudges the rifle instead of whipping it. Mouse is always 1.
input_aim_point :: proc(pivot: rl.Vector2, camera: rl.Camera2D) -> (point: rl.Vector2, strength: f32, ok: bool) {
	if input.device == .Gamepad {
		v := rl.Vector2 {
			rl.GetGamepadAxisMovement(GAMEPAD_ID, .RIGHT_X),
			rl.GetGamepadAxisMovement(GAMEPAD_ID, .RIGHT_Y),
		}
		dz := settings.aim_deadzone
		mag := rl.Vector2Length(v)
		if mag < dz { 	// inside the radius: centered
			return {}, 0, false
		}
		strength = clamp((mag - dz) / (1 - dz), 0, 1)
		return pivot + v * AIM_PROJECT_DIST, strength, true
	}
	return rl.GetScreenToWorld2D(rl.GetMousePosition(), camera), 1, true
}

// Whether the fire input is held this frame, read from the active device: the
// mouse button, or the right trigger on the gamepad. Aiming the right stick only
// points the rifle -- it never fires on its own; you pull the trigger to shoot.
input_fire_down :: proc() -> bool {
	if input.device == .Gamepad {
		return rl.GetGamepadAxisMovement(GAMEPAD_ID, .RIGHT_TRIGGER) > TRIGGER_THRESHOLD
	}
	return rl.IsMouseButtonDown(.LEFT)
}

// Fire edge, mouse only: used purely for the stand-still turn-around when the
// cursor is behind the player. Stick aim handles its own facing continuously.
input_fire_pressed :: proc() -> bool {
	return rl.IsMouseButtonPressed(.LEFT)
}

// True if the gamepad produced real input this frame: a stick off-center, a
// trigger squeezed, or one of our mapped buttons held.
@(private = "file")
gamepad_input_active :: proc() -> bool {
	if !rl.IsGamepadAvailable(GAMEPAD_ID) {
		return false
	}
	rx := rl.GetGamepadAxisMovement(GAMEPAD_ID, .RIGHT_X)
	ry := rl.GetGamepadAxisMovement(GAMEPAD_ID, .RIGHT_Y)
	dz := settings.aim_deadzone
	if abs(rl.GetGamepadAxisMovement(GAMEPAD_ID, .LEFT_X)) > MOVE_DEADZONE ||
	   abs(rl.GetGamepadAxisMovement(GAMEPAD_ID, .LEFT_Y)) > MOVE_DEADZONE ||
	   rx * rx + ry * ry > dz * dz {
		return true
	}
	if rl.GetGamepadAxisMovement(GAMEPAD_ID, .LEFT_TRIGGER) > TRIGGER_THRESHOLD ||
	   rl.GetGamepadAxisMovement(GAMEPAD_ID, .RIGHT_TRIGGER) > TRIGGER_THRESHOLD {
		return true
	}
	// The buttons we actually map. An unmapped button won't steal focus from the
	// mouse, which is fine -- it does nothing in-game anyway.
	return(
		rl.IsGamepadButtonDown(GAMEPAD_ID, .RIGHT_FACE_DOWN) ||
		rl.IsGamepadButtonDown(GAMEPAD_ID, .RIGHT_FACE_RIGHT) ||
		rl.IsGamepadButtonDown(GAMEPAD_ID, .MIDDLE_RIGHT) ||
		rl.IsGamepadButtonDown(GAMEPAD_ID, .MIDDLE_LEFT) \
	)
}

// True if the mouse or keyboard produced real input this frame: the mouse moved,
// a mouse button is held, or one of our mapped keys is held.
@(private = "file")
mouse_kb_input_active :: proc() -> bool {
	delta := rl.GetMouseDelta()
	if delta.x != 0 || delta.y != 0 {
		return true
	}
	if rl.IsMouseButtonDown(.LEFT) || rl.IsMouseButtonDown(.RIGHT) {
		return true
	}
	return(
		rl.IsKeyDown(.LEFT) ||
		rl.IsKeyDown(.RIGHT) ||
		rl.IsKeyDown(.A) ||
		rl.IsKeyDown(.D) ||
		rl.IsKeyDown(.SPACE) ||
		rl.IsKeyDown(.UP) ||
		rl.IsKeyDown(.DOWN) ||
		rl.IsKeyDown(.W) ||
		rl.IsKeyDown(.S) ||
		rl.IsKeyDown(.LEFT_SHIFT) ||
		rl.IsKeyDown(.RIGHT_SHIFT) ||
		rl.IsKeyDown(.R) ||
		rl.IsKeyDown(.Q) ||
		rl.IsKeyDown(.E) ||
		rl.IsKeyDown(.ENTER) ||
		rl.IsKeyDown(.ESCAPE) \
	)
}

// Collapse a raw axis reading to 0 inside the deadzone, then rescale the live
// range [dz, 1] back to [0, 1] so output eases up from the edge of the zone.
@(private = "file")
apply_deadzone :: proc(v, dz: f32) -> f32 {
	a := abs(v)
	if a < dz {
		return 0
	}
	scaled := (a - dz) / (1 - dz)
	return v < 0 ? -scaled : scaled
}
