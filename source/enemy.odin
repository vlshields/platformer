package game

import "core:math"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

// The Hellbot: a mid-range pursuer. Once it spots the player it closes to a
// preferred firing distance (~200px, jittered per spawn so a pack doesn't stack
// on one spot) and hoses the player with a flamethrower. The flame is a particle
// spray drawn with rlgl in additive blend so overlapping embers glow.

HELLBOT_FRAME :: 32 // sprite sheets are 32x32 frames
HELLBOT_HITBOX_W :: 18
HELLBOT_HITBOX_H :: 22
HELLBOT_OFFSET_X :: (HELLBOT_FRAME - HELLBOT_HITBOX_W) / 2 // 7: box centered in frame
HELLBOT_OFFSET_Y :: HELLBOT_FRAME - HELLBOT_HITBOX_H // 10: feet on the frame's bottom edge

HELLBOT_MOVE_FRAMES :: 8
HELLBOT_MOVE_FPS :: 10.0
HELLBOT_ATTACK_FRAMES :: 2
HELLBOT_ATTACK_FPS :: 10.0

// Movement: a steady ground walk under the same gravity/collision as the player.
HELLBOT_MOVE_SPEED :: 55.0
HELLBOT_GRAVITY :: 900.0
HELLBOT_MAX_FALL :: 600.0

// Aggro is sticky: once the player crosses SIGHT_RANGE the bot commits to the
// chase. ATTACK_RANGE is the preferred standoff distance, randomized per spawn by
// +/- RANGE_JITTER so multiple bots fan out instead of overlapping.
HELLBOT_SIGHT_RANGE :: 320.0
HELLBOT_ATTACK_RANGE :: 200.0
HELLBOT_RANGE_JITTER :: 40 // +/- pixels

// An attack is a fixed burst of flame followed by a reload. The bot plants while
// it fires; the burst commits even if the player slips out of range mid-spray.
HELLBOT_ATTACK_DURATION :: 1.0 // seconds of continuous flame
HELLBOT_ATTACK_COOLDOWN :: 1.1 // seconds before the next burst

// Flamethrower particles. Speed and life are tuned so the spray reaches roughly
// ATTACK_RANGE before it burns out; buoyancy lets the tips curl upward and drag
// bleeds off speed so the flame fattens and stalls as it ages.
HELLBOT_MAX_FLAMES :: 96
HELLBOT_FLAME_RATE :: 120.0 // particles/sec while firing
HELLBOT_FLAME_SPEED :: 340.0
HELLBOT_FLAME_SPREAD :: 16 // degrees, half-cone of the spray
HELLBOT_FLAME_LIFE :: 0.7
HELLBOT_FLAME_SIZE :: 6.0
HELLBOT_FLAME_BUOYANCY :: 50.0 // px/s^2 upward drift
HELLBOT_FLAME_DRAG :: 0.5 // velocity damping per second

Hellbot_State :: enum {
	Idle, // no target acquired
	Chase, // closing on the player
	Attack, // planted and spraying flame
}

// One flamethrower ember. `max_life` is kept so draw can fade/grow it by age.
Flame :: struct {
	pos:      rl.Vector2,
	vel:      rl.Vector2,
	life:     f32,
	max_life: f32,
	size:     f32,
}

Hellbot :: struct {
	box:           rl.Rectangle, // collision box, in world pixels
	vel:           rl.Vector2,
	on_ground:     bool,
	facing_left:   bool,
	state:         Hellbot_State,
	anim_time:     f32,
	aggro:         bool,
	attack_range:  f32, // this bot's randomized preferred firing distance
	attack_timer:  f32, // > 0 while a flame burst is active
	fire_cooldown: f32, // > 0 while another burst is locked out
	flames:        [HELLBOT_MAX_FLAMES]Flame,
	flame_emit:    f32, // accumulates dt to pace particle emission
}

// Textures are shared across every hellbot, so they live in one holder rather
// than being reloaded per instance.
Hellbot_Assets :: struct {
	move:   rl.Texture2D,
	attack: rl.Texture2D,
}

hellbot_assets_load :: proc() -> Hellbot_Assets {
	return {
		move = rl.LoadTexture("assets/sprites/enemies/enemy_hellbot_move.png"),
		attack = rl.LoadTexture("assets/sprites/enemies/enemy_hellbot_attack.png"),
	}
}

hellbots_spawn :: proc(spawns: []rl.Vector2, allocator := context.allocator) -> []Hellbot {
	hbs := make([]Hellbot, len(spawns), allocator)
	for s, i in spawns {
		jitter := f32(rl.GetRandomValue(-HELLBOT_RANGE_JITTER, HELLBOT_RANGE_JITTER))
		hbs[i] = Hellbot {
			// Spawn point is a Tiled "point": place the box so its feet rest there.
			box          = {s.x - HELLBOT_HITBOX_W / 2, s.y - HELLBOT_HITBOX_H, HELLBOT_HITBOX_W, HELLBOT_HITBOX_H},
			attack_range = HELLBOT_ATTACK_RANGE + jitter,
			// Desync packs so they don't all fire on the same frame.
			fire_cooldown = f32(rl.GetRandomValue(0, 100)) / 100 * HELLBOT_ATTACK_COOLDOWN,
			state        = .Idle,
		}
	}
	return hbs
}

hellbots_destroy :: proc(hbs: []Hellbot, assets: ^Hellbot_Assets) {
	rl.UnloadTexture(assets.move)
	rl.UnloadTexture(assets.attack)
	delete(hbs)
}

hellbot_update :: proc(hb: ^Hellbot, target: rl.Vector2, tm: Tilemap, dt: f32) {
	hb.fire_cooldown = max(0, hb.fire_cooldown - dt)
	hb.attack_timer = max(0, hb.attack_timer - dt)

	center := hellbot_center(hb^)
	to_target := target - center
	dist_sq := to_target.x * to_target.x + to_target.y * to_target.y

	if !hb.aggro && dist_sq <= HELLBOT_SIGHT_RANGE * HELLBOT_SIGHT_RANGE {
		hb.aggro = true
	}

	attacking := hb.attack_timer > 0

	// Decide horizontal intent: close the gap, or plant and start a burst.
	move_dir: f32 = 0
	if hb.aggro {
		hb.facing_left = to_target.x < 0
		if !attacking {
			if abs(to_target.x) > hb.attack_range {
				move_dir = to_target.x < 0 ? -1 : 1
			} else if hb.fire_cooldown <= 0 {
				hb.attack_timer = HELLBOT_ATTACK_DURATION
				// Lock the next burst out until this one finishes plus the reload.
				hb.fire_cooldown = HELLBOT_ATTACK_DURATION + HELLBOT_ATTACK_COOLDOWN
				attacking = true
			}
		}
	}

	// Physics: gravity, then sweep the box against the tilemap.
	hb.vel.x = move_dir * HELLBOT_MOVE_SPEED
	hb.vel.y = min(hb.vel.y + HELLBOT_GRAVITY * dt, HELLBOT_MAX_FALL)
	hb.on_ground = tilemap_move_box(&hb.box, &hb.vel, tm, dt)

	// Animation: only restart the clip when the sprite sheet actually changes
	// (to/from Attack), so toggling Idle<->Chase doesn't stutter the walk cycle.
	new_state := hellbot_pick_state(attacking, hb.aggro)
	if (new_state == .Attack) != (hb.state == .Attack) {
		hb.anim_time = 0
	}
	hb.state = new_state
	hb.anim_time += dt

	if attacking {
		hellbot_emit_flames(hb, target, dt)
	}
	hellbot_update_flames(hb, dt)
}

@(private = "file")
hellbot_pick_state :: proc(attacking, aggro: bool) -> Hellbot_State {
	if attacking {
		return .Attack
	}
	if aggro {
		return .Chase
	}
	return .Idle
}

// Spew embers from the muzzle toward the player, paced to a steady rate. The
// cone is centered on the line to the player so the flame tracks even when the
// player is above or below the bot.
@(private = "file")
hellbot_emit_flames :: proc(hb: ^Hellbot, target: rl.Vector2, dt: f32) {
	muzzle := hellbot_muzzle(hb^)
	to_target := target - muzzle
	base := math.atan2(to_target.y, to_target.x)

	hb.flame_emit += dt
	interval := f32(1.0) / HELLBOT_FLAME_RATE
	for hb.flame_emit >= interval {
		hb.flame_emit -= interval
		spread := math.to_radians(f32(rl.GetRandomValue(-HELLBOT_FLAME_SPREAD, HELLBOT_FLAME_SPREAD)))
		ang := base + spread
		speed := HELLBOT_FLAME_SPEED * f32(rl.GetRandomValue(75, 110)) / 100
		life := HELLBOT_FLAME_LIFE * f32(rl.GetRandomValue(70, 110)) / 100
		vel := rl.Vector2{math.cos(ang), math.sin(ang)} * speed
		hellbot_add_flame(hb, muzzle, vel, life)
	}
}

// Drop an ember into a free pool slot, or, if the pool is saturated, recycle the
// one closest to burning out.
@(private = "file")
hellbot_add_flame :: proc(hb: ^Hellbot, pos, vel: rl.Vector2, life: f32) {
	ember := Flame {
		pos      = pos,
		vel      = vel,
		life     = life,
		max_life = life,
		size     = HELLBOT_FLAME_SIZE * f32(rl.GetRandomValue(70, 120)) / 100,
	}
	oldest := 0
	for &f, i in hb.flames {
		if f.life <= 0 {
			f = ember
			return
		}
		if f.life < hb.flames[oldest].life {
			oldest = i
		}
	}
	hb.flames[oldest] = ember
}

@(private = "file")
hellbot_update_flames :: proc(hb: ^Hellbot, dt: f32) {
	for &f in hb.flames {
		if f.life <= 0 {
			continue
		}
		f.life -= dt
		f.vel.y -= HELLBOT_FLAME_BUOYANCY * dt // hot gas rises, curling the tips up
		f.vel = f.vel * (1 - HELLBOT_FLAME_DRAG * dt) // bleed off speed so it fattens
		f.pos += f.vel * dt
	}
}

hellbots_draw :: proc(hbs: []Hellbot, assets: Hellbot_Assets) {
	for hb in hbs {
		attacking := hb.state == .Attack
		tex := attacking ? assets.attack : assets.move
		frames := attacking ? HELLBOT_ATTACK_FRAMES : HELLBOT_MOVE_FRAMES
		fps: f32 = attacking ? HELLBOT_ATTACK_FPS : HELLBOT_MOVE_FPS
		frame := int(hb.anim_time * fps) % frames

		src := rl.Rectangle{f32(frame * HELLBOT_FRAME), 0, HELLBOT_FRAME, HELLBOT_FRAME}
		if hb.facing_left {
			src.width = -HELLBOT_FRAME
		}
		dst := rl.Rectangle {
			hb.box.x - HELLBOT_OFFSET_X,
			hb.box.y - HELLBOT_OFFSET_Y,
			HELLBOT_FRAME,
			HELLBOT_FRAME,
		}
		rl.DrawTexturePro(tex, src, dst, {}, 0, rl.WHITE)
	}
}

// Draw every bot's flame in one additive-blended rlgl batch. Each ember is a hot
// core quad over a wider translucent glow quad; additive blending lets the dense
// near-muzzle embers pile up into white-hot fire that cools to red at the edges.
hellbots_draw_flames :: proc(hbs: []Hellbot) {
	rl.BeginBlendMode(.ADDITIVE)
	rlgl.SetTexture(rlgl.GetTextureIdDefault())
	rlgl.Begin(rlgl.QUADS)
	for hb in hbs {
		for f in hb.flames {
			if f.life <= 0 {
				continue
			}
			t := f.life / f.max_life // 1 newborn (hot) -> 0 dying
			size := f.size * (1.6 - t) // swells as it ages
			glow := flame_color(t)
			glow.a = u8(f32(glow.a) * 0.35)
			flame_quad(f.pos, size * 1.8, glow)
			flame_quad(f.pos, size, flame_color(t))
		}
	}
	rlgl.End()
	rlgl.SetTexture(0)
	rl.EndBlendMode()
}

// Color ramp by remaining life: white-yellow when fresh, sliding through orange
// to a dim deep red as it dies. Alpha fades with age so old embers add little.
@(private = "file")
flame_color :: proc(t: f32) -> rl.Color {
	g := math.lerp(f32(40), f32(230), clamp(t * 1.3, 0, 1))
	b := math.lerp(f32(0), f32(190), clamp(t * 1.6 - 0.6, 0, 1))
	a := 255 * clamp(t, 0, 1)
	return {255, u8(g), u8(b), u8(a)}
}

// One screen-aligned quad, fed into the open rlgl QUADS batch. Texcoords map the
// default white texture so the color comes through flat.
@(private = "file")
flame_quad :: proc(center: rl.Vector2, size: f32, col: rl.Color) {
	h := size * 0.5
	rlgl.Color4ub(col.r, col.g, col.b, col.a)
	rlgl.TexCoord2f(0, 0)
	rlgl.Vertex2f(center.x - h, center.y - h)
	rlgl.TexCoord2f(0, 1)
	rlgl.Vertex2f(center.x - h, center.y + h)
	rlgl.TexCoord2f(1, 1)
	rlgl.Vertex2f(center.x + h, center.y + h)
	rlgl.TexCoord2f(1, 0)
	rlgl.Vertex2f(center.x + h, center.y - h)
}

hellbot_center :: proc(hb: Hellbot) -> rl.Vector2 {
	return {hb.box.x + hb.box.width / 2, hb.box.y + hb.box.height / 2}
}

// The flamethrower nozzle: just ahead of the bot's leading edge, a touch above
// center so the spray issues from the gun rather than the feet.
@(private = "file")
hellbot_muzzle :: proc(hb: Hellbot) -> rl.Vector2 {
	dir: f32 = hb.facing_left ? -1 : 1
	return {
		hb.box.x + hb.box.width / 2 + dir * (hb.box.width / 2 + 1),
		hb.box.y + hb.box.height * 0.4,
	}
}
