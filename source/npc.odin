// NPCs: friendly characters placed as Tiled "NPC" point objects (currently just
// Vermus in the base hub). Purely decorative for now -- each idles its animation
// loop at its spawn point; dialogue and interaction come later. Like the player
// spawn, the Tiled point marks where the character's feet rest.

package game

import rl "vendor:raylib"

NPC_FRAME :: 64 // square frame size on the sheet, px
NPC_FRAMES :: 12 // idle loop length (vermus.png is a 768x64 strip)
NPC_FPS :: 8.0 // gentle idle pace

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

// Draw each NPC's idle loop with the frame's bottom-center on the spawn point --
// the art's feet sit flush with the frame's bottom edge.
npcs_draw :: proc(npcs: []Npc, assets: Npc_Assets) {
	for n in npcs {
		frame := int(n.anim_time * NPC_FPS) % NPC_FRAMES
		src := rl.Rectangle{f32(frame * NPC_FRAME), 0, NPC_FRAME, NPC_FRAME}
		dst := rl.Rectangle{n.pos.x - NPC_FRAME / 2, n.pos.y - NPC_FRAME, NPC_FRAME, NPC_FRAME}
		rl.DrawTexturePro(assets.vermus, src, dst, {}, 0, rl.WHITE)
	}
}
