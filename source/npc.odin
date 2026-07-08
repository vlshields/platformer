// NPCs: friendly characters placed as Tiled "NPC" point objects (currently just
// Vermus in the base hub). Each idles its animation loop at its spawn point, and
// standing inside one's talk range raises an interact prompt -- pressing it opens
// the Vermus dialogue scene (see dialogue.odin). Like the player spawn, the Tiled
// point marks where the character's feet rest.

package game

import rl "vendor:raylib"

NPC_FRAME :: 64 // square frame size on the sheet, px
NPC_FRAMES :: 12 // idle loop length (vermus.png is a 768x64 strip)
NPC_FPS :: 8.0 // gentle idle pace
NPC_INTERACT_PADDING :: 10.0 // world px the talk range extends past the frame

Npc :: struct {
	pos:       rl.Vector2, // feet position (Tiled point), in world pixels
	anim_time: f32,
}

// The sheet is shared across instances, so it lives in one holder like the
// enemies' assets.
Npc_Assets :: struct {
	vermus: rl.Texture2D,
}

npc_assets_load :: proc() -> Npc_Assets {
	return {vermus = rl.LoadTexture("assets/sprites/npcs/vermus.png")}
}

npc_assets_destroy :: proc(assets: ^Npc_Assets) {
	rl.UnloadTexture(assets.vermus)
}

npcs_spawn :: proc(spawns: []rl.Vector2, allocator := context.allocator) -> []Npc {
	npcs := make([]Npc, len(spawns), allocator)
	for s, i in spawns {
		npcs[i] = Npc {
			pos = s,
		}
	}
	return npcs
}

npcs_update :: proc(npcs: []Npc, dt: f32) {
	for &n in npcs {
		n.anim_time += dt
	}
}

// The talk range: the sprite's frame plus a little padding on every side, so the
// player only has to stand next to the NPC, not inside them.
npc_interact_rect :: proc(n: Npc) -> rl.Rectangle {
	return {
		n.pos.x - NPC_FRAME / 2 - NPC_INTERACT_PADDING,
		n.pos.y - NPC_FRAME - NPC_INTERACT_PADDING,
		NPC_FRAME + NPC_INTERACT_PADDING * 2,
		NPC_FRAME + NPC_INTERACT_PADDING * 2,
	}
}

// True if the player's collision box is inside any NPC's talk range.
npc_player_in_talk_range :: proc(npcs: []Npc, player_box: rl.Rectangle) -> bool {
	for n in npcs {
		if rl.CheckCollisionRecs(player_box, npc_interact_rect(n)) {
			return true
		}
	}
	return false
}

// Draw each NPC's idle loop with the frame's bottom-center on the spawn point --
// the art's feet sit flush with the frame's bottom edge. An NPC whose talk range
// holds the player gets a small interact glyph + TALK tag floated over its head --
// but only while interacting would actually open a scene (never over an open box,
// and not once the scene's triggers have retired).
npcs_draw :: proc(npcs: []Npc, assets: Npc_Assets) {
	for n in npcs {
		frame := int(n.anim_time * NPC_FPS) % NPC_FRAMES
		src := rl.Rectangle{f32(frame * NPC_FRAME), 0, NPC_FRAME, NPC_FRAME}
		dst := rl.Rectangle{n.pos.x - NPC_FRAME / 2, n.pos.y - NPC_FRAME, NPC_FRAME, NPC_FRAME}
		rl.DrawTexturePro(assets.vermus, src, dst, {}, 0, rl.WHITE)

		if dialogue_interact_available(&g.dialogue) &&
		   rl.CheckCollisionRecs(g.player.box, npc_interact_rect(n)) {
			npc_draw_talk_prompt(n)
		}
	}
}

// The interact prompt, drawn in world space just above the sprite: the device's
// interact glyph (E / X) with a "TALK" tag beside it. World-space pixels are
// scaled 3x by the camera, so the sizes here are small.
@(private = "file")
npc_draw_talk_prompt :: proc(n: Npc) {
	tex := input.device == .Gamepad ? g.dialogue.glyph_pad : g.dialogue.glyph_kb
	glyph_h: f32 = 12
	fsize: i32 = 10
	gap: f32 = 3
	label: cstring = "TALK"
	total := icon_width(tex, glyph_h) + gap + f32(rl.MeasureText(label, fsize))
	x := n.pos.x - total / 2
	y := n.pos.y - NPC_FRAME - glyph_h - 4
	x += draw_icon(tex, x, y, glyph_h) + gap
	ty := i32(y + (glyph_h - f32(fsize)) / 2)
	rl.DrawText(label, i32(x) + 1, ty + 1, fsize, rl.BLACK)
	rl.DrawText(label, i32(x), ty, fsize, rl.WHITE)
}
