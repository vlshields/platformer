// Checkpoint: a Tiled "checkpoint" point object (currently the arena). The post
// sits dark until the room's waves are all wiped out; touching it then plays its
// power-on animation once and banks the room as the run's respawn point -- dying
// resumes there (room already cleared, progress intact) instead of wiping the run
// back to the base hub. Session-only by design: quitting to the title, starting a
// new run, or relaunching forgets it (it is never saved).

package game

import "core:strings"
import rl "vendor:raylib"

CHECKPOINT_FRAME_W :: 16
CHECKPOINT_FRAME_H :: 19
CHECKPOINT_FRAMES :: 15 // checkpoint.png is a 240x19 strip
CHECKPOINT_FPS :: 12.0 // power-on plays once, then holds the lit last frame

// The touch zone: the sprite's frame, bottom-centered on the Tiled point.
checkpoint_rect :: proc(tm: Tilemap) -> rl.Rectangle {
	return {
		tm.checkpoint_pos.x - CHECKPOINT_FRAME_W / 2,
		tm.checkpoint_pos.y - CHECKPOINT_FRAME_H,
		CHECKPOINT_FRAME_W,
		CHECKPOINT_FRAME_H,
	}
}

// Light the room's checkpoint once the last wave is down and the player touches
// it: the power-on clip starts and this room becomes the run's respawn point.
checkpoint_update :: proc(dt: f32) {
	if !g.tilemap.has_checkpoint {
		return
	}
	if g.checkpoint_lit {
		g.checkpoint_anim_t += dt
		return
	}
	if g.wave < g.max_wave || enemies_alive() > 0 {
		return
	}
	if !rl.CheckCollisionRecs(g.player.box, checkpoint_rect(g.tilemap)) {
		return
	}
	g.checkpoint_lit = true
	g.checkpoint_anim_t = 0
	g.checkpoint_set = true
	delete(g.checkpoint_level)
	g.checkpoint_level = strings.clone(g.level_name)
	rl.PlaySound(sfx.ui_confirm)
}

checkpoint_draw :: proc() {
	if !g.tilemap.has_checkpoint {
		return
	}
	frame := 0
	if g.checkpoint_lit {
		frame = min(int(g.checkpoint_anim_t * CHECKPOINT_FPS), CHECKPOINT_FRAMES - 1)
	}
	src := rl.Rectangle{f32(frame * CHECKPOINT_FRAME_W), 0, CHECKPOINT_FRAME_W, CHECKPOINT_FRAME_H}
	rl.DrawTexturePro(g.checkpoint_tex, src, checkpoint_rect(g.tilemap), {}, 0, rl.WHITE)
}

// Resume a dead run at the checkpoint: reload its room already cleared (every
// wave spent, no enemies) and refill health. Unlike restart_game nothing else is
// reset -- Hol, upgrades, kills, and the run timer all carry on.
checkpoint_respawn :: proc() {
	load_level(g.checkpoint_level)
	for &hb in g.hellbots {
		hb.active = false
	}
	for &wb in g.weelbots {
		wb.active = false
	}
	for &it in g.insects {
		it.active = false
	}
	g.wave = g.max_wave
	g.player.hp = player_max_hp(g.player)
}
