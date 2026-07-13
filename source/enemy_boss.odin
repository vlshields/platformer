package game

import "core:math"
import "core:strings"
import rl "vendor:raylib"

// Levera Bugatha -- the queen of the insects and the first boss. She hovers over
// the arena and cycles through telegraphed attacks: a dense bullet-hell venom
// spray, and a charged venom beam she stands still to fire (her opening for the
// player to punish). At 0 HP her bar regenerates and phase 2 begins: she summons
// a brood of seven flybots and gains a venom-pool attack that floods the platform
// under the player, forcing a jump to another ledge. Zeroing the bar again opens
// phase 3: the same rotation with the spray tightened into a five-armed spiral,
// and she summons her three healing bugs (a one-time brood -- see
// enemy_healing_bug.odin) that beam her health back until they're shot down.
//
// Player offense against the boss lives in player.odin (bullet/fireball/reflect
// vs boss.box), mirroring how the regular enemies resolve. This file owns her AI
// and her offense against the player (boss_hit_player), mirroring insects.

BOSS_NAME :: "Levera Bugatha"

BOSS_FRAME :: 64 // sprite sheet cell, px, drawn at native size
BOSS_FLAP_FRAMES :: 8
BOSS_FLAP_FPS :: 12.0
BOSS_DEATH_CELL_W :: 90 // death sheet cell, px (wider than the body: the debris spreads)
BOSS_DEATH_CELL_H :: 55
BOSS_DEATH_FRAMES :: 12
BOSS_DEATH_FPS :: 12.0
BOSS_SPAWN_FRAMES :: 8
// The spawn cinematic's length: the 8 frames are stretched across all of it
// (deliberately slow), and it covers the audible span of the boss_spawn sfx --
// the wav rings out by ~6s (the rest of the file is silence).
BOSS_SPAWN_DUR :: 6.0
BOSS_HITBOX_W :: 52
BOSS_HITBOX_H :: 48
BOSS_OFFSET_X :: (BOSS_FRAME - BOSS_HITBOX_W) / 2 // 6: box centered in frame
BOSS_OFFSET_Y :: (BOSS_FRAME - BOSS_HITBOX_H) / 2 // 8

BOSS_MAX_HP :: 200
BOSS_FLASH_TIME :: 0.10

// Hovering flight: she eases toward a hover point above the arena, no gravity.
BOSS_SPEED :: 95.0
BOSS_STEER_DAMP :: 3.0
BOSS_BOB_AMP :: 6.0
BOSS_BOB_FREQ :: 2.0
// The playable platforms span the central tower (x~480) to the rightmost ledge
// (x~1110); keep her centered over that band so attacks stay reachable.
BOSS_ARENA_MIN_X :: 540.0
BOSS_ARENA_MAX_X :: 1080.0

// Attack scheduling. The hover gap between attacks is the breather the player
// gets to reposition and return fire.
BOSS_ATTACK_GAP :: 1.6

// Bullet hell: rings of venom globs fired on an interval, each ring rotated a
// touch so the spray winds into a spiral. The pool is sized for the whole burst.
BOSS_MAX_VENOM :: 256
BOSS_HELL_DURATION :: 2.4
BOSS_HELL_RING :: 16 // globs per ring
BOSS_HELL_INTERVAL :: 0.20 // seconds between rings
BOSS_HELL_SPIN :: 0.32 // radians the ring rotates each wave (the spiral)
BOSS_VENOM_SPEED :: 90.0

// Phase 3 swaps the rings for a true spiral: five continuous streams, a small
// volley on a fast interval with the arms winding between volleys.
BOSS_HELL3_STREAMS :: 5
BOSS_HELL3_INTERVAL :: 0.07
BOSS_HELL3_SPIN :: 0.24 // radians the arms advance each volley

// Charged beam: a stationary wind-up (the punish window) then a venom lance fired
// along the direction locked at the end of the charge. The lance stops at the
// first platform tile it hits (BOSS_BEAM_LEN is only the unobstructed maximum),
// splashing venom off the surface while it grinds there.
BOSS_BEAM_CHARGE :: 1.4 // stationary telegraph
BOSS_BEAM_FIRE :: 0.8 // seconds the beam stays out
BOSS_BEAM_LEN :: 1000.0
BOSS_BEAM_WIDTH :: 12.0
BOSS_BEAM_HALF :: BOSS_BEAM_WIDTH / 2
BOSS_BEAM_TICK :: 0.20 // venom application interval while the player is in the beam
BOSS_BEAM_STEP :: 4.0 // march granularity when clipping the beam against tiles, px
BOSS_BEAM_SPLASH_INTERVAL :: 0.06 // splash emission pacing while the beam grinds a tile

// Impact splash (the shared venom_splash_* droplets in enemy_insect.odin): thrown
// off a platform tile when a glob or the live beam strikes it. The pool is sized
// for a whole bullet-hell burst breaking on the terrain at once.
BOSS_MAX_SPLASH :: 128

// Venom pool (phase 2): a brief cast, then the platform under the player turns to
// poison for a while, biting anyone who lingers on it. Unlike her other attacks it
// runs on its own parallel track: she casts it while hovering, spraying, or
// beaming, starting the moment phase 2 begins.
BOSS_POOL_CAST :: 0.6 // wind-up (telegraphed on the target platform) before the pool forms
BOSS_POOL_DURATION :: 4.5
BOSS_POOL_RISE :: 12.0 // how far the puddle stands above the platform surface, px
BOSS_POOL_TICK :: 0.5 // venom interval while the player stands in it
BOSS_POOL_COOLDOWN :: 6.0 // placement-to-next-cast; leaves a short pool-free breather

// Phase transition: the bar refills (she's invulnerable through it), then she
// summons the brood.
BOSS_REGEN_TIME :: 1.6 // seconds the HP bar takes to refill
BOSS_SUMMON_POSE :: 0.8 // summon hold before resuming
BOSS_SUMMON_COUNT :: 7

Boss_State :: enum {
	Hover, // repositioning, counting down to the next attack
	Bullet_Hell,
	Beam_Charge, // stationary telegraph
	Beam_Fire,
	Phase_Change, // HP bar regenerates between phases (invulnerable)
	Summon, // brief pose while the brood is spawned
	Spawn, // materialize cinematic on waking: invulnerable, no attacks, music paused
}

Boss :: struct {
	box:             rl.Rectangle,
	home:            rl.Vector2, // spawn anchor; the hover height keys off it
	vel:             rl.Vector2,
	facing_left:     bool,
	active:          bool, // alive and fighting
	dying:           bool, // playing the death clip, then gone
	death_time:      f32,
	hp:              int,
	flash:           f32, // 1 on a hit, decays (white flash)
	phase:           int, // 1..3
	anim_time:       f32,
	bob_phase:       f32,
	state:           Boss_State,
	state_time:      f32, // time spent in the current state
	poison_timer:    f32, // > 0 while the poison cocktail's DOT is ticking down
	poison_tick:     f32, // counts down between poison damage ticks
	next_attack:     int, // rotates through the phase's attack list
	summon_pending:  bool, // raised on entering Summon; the game spawns the brood and clears it
	spawn_finished:  bool, // raised when the spawn cinematic ends; the game resumes the music and clears it
	// Bullet hell.
	venom:           [BOSS_MAX_VENOM]Bullet,
	hell_ring_timer: f32, // counts down to the next ring
	hell_spin:       f32, // accumulates to wind the spiral
	// Beam.
	beam_dir:        rl.Vector2, // unit heading, locked when the beam fires
	beam_tick:       f32, // counts down between venom bites while firing
	beam_len:        f32, // current length, clipped against platform tiles
	beam_hit:        bool, // true when the clip ended on a tile (not off-map)
	beam_splash:     f32, // counts down between splash bursts while grinding a tile
	// Impact splash droplets (globs and beam vs platform tiles).
	splash:          [BOSS_MAX_SPLASH]Spark,
	// Venom pool (phase 2, runs in parallel with the main state machine).
	pool:            rl.Rectangle,
	pool_t:          f32, // > 0 while a pool is live
	pool_tick:       f32, // counts down between venom bites while stood in
	pool_cast:       f32, // > 0 while the cast is winding up
	pool_cooldown:   f32, // counts down to the next cast
	pool_target:     rl.Rectangle, // platform footprint the telegraph tracks mid-cast
	pool_target_ok:  bool, // false while the player is airborne over a gap
	// Healing bugs (phase 3): summoned once, then only whittled down.
	bugs:            [HEALBUG_COUNT]Healing_Bug,
	heal_acc:        f32, // fractional hp banked by the bugs' beams
}

Boss_Assets :: struct {
	flap:         rl.Texture2D,
	spawn:        rl.Texture2D,
	death:        rl.Texture2D,
	bug_flap:     rl.Texture2D, // healing bug sheets live here: the bugs are hers
	bug_death:    rl.Texture2D,
	flash_shader: rl.Shader, // shared with the bugs (uniform set per draw)
	flash_loc:    i32,
}

boss_assets_load :: proc() -> Boss_Assets {
	// Reuse the shared hit-flash shader source (blends toward white by `flash`).
	shader := rl.LoadShaderFromMemory(nil, strings.clone_to_cstring(HELLBOT_FLASH_FS, context.temp_allocator))
	return {
		flap = rl.LoadTexture("assets/sprites/enemies/bosses/boss1_giant_insect.png"),
		spawn = rl.LoadTexture("assets/sprites/enemies/bosses/boss1_giant_insect-spawn.png"),
		death = rl.LoadTexture("assets/sprites/enemies/bosses/boss1_giant_insect_death.png"),
		bug_flap = rl.LoadTexture("assets/sprites/enemies/enemy_healing_bug_idle_and_move_and_healing.png"),
		bug_death = rl.LoadTexture("assets/sprites/enemies/enemy_healing_bug_death.png"),
		flash_shader = shader,
		flash_loc = rl.GetShaderLocation(shader, "flash"),
	}
}

boss_assets_destroy :: proc(assets: ^Boss_Assets) {
	rl.UnloadTexture(assets.flap)
	rl.UnloadTexture(assets.spawn)
	rl.UnloadTexture(assets.death)
	rl.UnloadTexture(assets.bug_flap)
	rl.UnloadTexture(assets.bug_death)
	rl.UnloadShader(assets.flash_shader)
}

// Wake the boss at her spawn point in phase 1, full health, opening on the
// materialize cinematic (the fight proper begins when it ends).
boss_spawn :: proc(b: ^Boss, at: rl.Vector2) {
	b^ = Boss {
		box    = {at.x - BOSS_HITBOX_W / 2, at.y - BOSS_HITBOX_H / 2, BOSS_HITBOX_W, BOSS_HITBOX_H},
		home   = at,
		active = true,
		hp     = BOSS_MAX_HP,
		phase  = 1,
		state  = .Spawn,
	}
	rl.PlaySound(sfx.boss_spawn)
}

// Fully retire the boss (level load / restart). Leaves her inactive and silent.
boss_deactivate :: proc(b: ^Boss) {
	b^ = Boss{}
}

boss_center :: proc(b: Boss) -> rl.Vector2 {
	return {b.box.x + b.box.width / 2, b.box.y + b.box.height / 2}
}

// True while she can be hit and should be drawn / resolved against.
boss_is_engaged :: proc(b: ^Boss) -> bool {
	return b != nil && (b.active || b.dying)
}

// Knock `amount` off her health. Before phase 3, hitting zero doesn't kill -- it
// kicks off the regenerating-bar transition into the next phase. In phase 3, zero
// is death, and any healing bugs still up burst with her. Damage is ignored
// mid-transition (the bar is refilling), through the spawn cinematic, and once
// dead/dying.
// Returns true only on the true (phase 3) killing blow, for the Hol payout.
boss_damage :: proc(b: ^Boss, amount: int) -> (killed: bool) {
	if !b.active || b.dying || b.state == .Phase_Change || b.state == .Spawn {
		return false
	}
	b.hp -= amount
	b.flash = 1
	if b.hp <= 0 {
		b.hp = 0
		if b.phase < 3 {
			boss_enter_state(b, .Phase_Change)
		} else {
			b.active = false
			b.dying = true
			rl.PlaySound(sfx.enemy_dies)
			b.death_time = 0
			b.vel = {}
			for &bug in b.bugs {
				healbug_kill(&bug)
			}
			killed = true
		}
	}
	return
}

@(private = "file")
boss_enter_state :: proc(b: ^Boss, s: Boss_State) {
	b.state = s
	b.state_time = 0
	switch s {
	case .Bullet_Hell:
		b.hell_ring_timer = 0
		b.hell_spin = 0
		rl.PlaySound(sfx.enemy_boss)
	case .Summon:
		// Phase 2's flybot brood lives game-side (the insects slice), so it's
		// spawned via the pending flag; the phase-3 healing bugs are hers.
		if b.phase >= 3 {
			healbugs_spawn(b)
		} else {
			b.summon_pending = true
		}
		rl.PlaySound(sfx.enemy_boss)
	case .Beam_Charge:
		// Roar as the telegraphed wind-up begins (the player's cue to reposition).
		rl.PlaySound(sfx.enemy_boss)
	case .Hover, .Beam_Fire, .Phase_Change, .Spawn:
	// no attack cue
	}
}

boss_update :: proc(b: ^Boss, p: ^Player, tm: Tilemap, dt: f32) {
	// Globs, splash droplets, and a live pool outlive the boss, so always tick
	// them; the bugs' death bursts likewise need to keep playing under her own.
	boss_update_venom(b, tm, dt)
	venom_splash_update(b.splash[:], dt)
	healbugs_update(b, dt)
	if b.pool_t > 0 {
		b.pool_t = max(0, b.pool_t - dt)
	}

	if !b.active {
		if b.dying {
			b.death_time += dt
			if b.death_time >= f32(BOSS_DEATH_FRAMES) / BOSS_DEATH_FPS {
				b.dying = false
			}
		}
		return
	}

	b.flash = max(0, b.flash - dt / BOSS_FLASH_TIME)
	b.anim_time += dt
	b.bob_phase += dt
	b.state_time += dt

	target := player_center(p^)
	if b.state != .Spawn {
		// Facing is frozen through the spawn cinematic; a mid-materialize flip
		// as the player crosses under her would break the shot.
		b.facing_left = target.x < boss_center(b^).x
	}

	switch b.state {
	case .Hover:
		boss_fly_to(b, boss_hover_point(b^, target), tm, dt)
		if b.state_time >= BOSS_ATTACK_GAP {
			boss_enter_state(b, boss_pick_attack(b))
		}

	case .Bullet_Hell:
		// Hold roughly in place and wind out spiralling rings of venom
		// (phase 3: five continuous spiral arms).
		boss_fly_to(b, {boss_center(b^).x, b.home.y}, tm, dt)
		b.hell_ring_timer -= dt
		if b.hell_ring_timer <= 0 {
			boss_fire_ring(b)
			b.hell_ring_timer = b.phase >= 3 ? BOSS_HELL3_INTERVAL : BOSS_HELL_INTERVAL
		}
		if b.state_time >= BOSS_HELL_DURATION {
			boss_enter_state(b, .Hover)
		}

	case .Beam_Charge:
		// Stationary: the punish window. Track the aim so the telegraph follows.
		b.vel = {}
		dir := target - boss_center(b^)
		mag := math.sqrt(dir.x * dir.x + dir.y * dir.y)
		b.beam_dir = mag > 0.001 ? dir / mag : rl.Vector2{0, 1}
		b.beam_len, b.beam_hit = boss_beam_clip(boss_center(b^), b.beam_dir, tm)
		if b.state_time >= BOSS_BEAM_CHARGE {
			boss_enter_state(b, .Beam_Fire) // beam_dir is now locked
		}

	case .Beam_Fire:
		b.vel = {}
		b.beam_len, b.beam_hit = boss_beam_clip(boss_center(b^), b.beam_dir, tm)
		if b.beam_hit {
			// The lance grinds against a platform: spray venom back off the surface.
			b.beam_splash -= dt
			if b.beam_splash <= 0 {
				venom_splash_spawn(b.splash[:], boss_center(b^) + b.beam_dir * b.beam_len, b.beam_dir)
				b.beam_splash = BOSS_BEAM_SPLASH_INTERVAL
			}
		}
		if b.state_time >= BOSS_BEAM_FIRE {
			boss_enter_state(b, .Hover)
		}

	case .Phase_Change:
		// The bar refills, then she rears into the next phase and summons its brood.
		b.vel = {}
		b.hp = int(min(f32(BOSS_MAX_HP), f32(BOSS_MAX_HP) * (b.state_time / BOSS_REGEN_TIME)))
		if b.state_time >= BOSS_REGEN_TIME {
			b.hp = BOSS_MAX_HP
			b.phase += 1
			b.next_attack = 0
			boss_enter_state(b, .Summon)
		}

	case .Summon:
		b.vel = {}
		if b.state_time >= BOSS_SUMMON_POSE {
			boss_enter_state(b, .Hover)
		}

	case .Spawn:
		b.vel = {}
		if b.state_time >= BOSS_SPAWN_DUR {
			b.spawn_finished = true
			boss_enter_state(b, .Hover)
		}
	}

	// The venom pool runs on its own track alongside the state machine, so it
	// overlaps the spray and the beam. The cooldown starts at zero when phase 2
	// flips, so the first cast begins immediately (during the summon pose).
	if b.phase >= 2 && b.state != .Phase_Change {
		if b.pool_cast > 0 {
			b.pool_cast -= dt
			b.pool_target, b.pool_target_ok = boss_pool_footprint(p^, tm)
			if b.pool_cast <= 0 {
				boss_place_pool(b, p^, tm)
				b.pool_cooldown = BOSS_POOL_COOLDOWN
			}
		} else {
			b.pool_cooldown -= dt
			if b.pool_cooldown <= 0 {
				b.pool_cast = BOSS_POOL_CAST
				rl.PlaySound(sfx.enemy_boss)
			}
		}
	}
}

// Both phases alternate the spray and the beam; phase 2's venom pool doesn't sit
// in this rotation -- it fires on its own parallel track (see boss_update).
@(private = "file")
boss_pick_attack :: proc(b: ^Boss) -> Boss_State {
	attacks := [?]Boss_State{.Bullet_Hell, .Beam_Charge}
	attack := attacks[b.next_attack % len(attacks)]
	b.next_attack += 1
	return attack
}

// The point she eases toward while hovering: above the player, but reined into the
// arena so she stays over the reachable platforms, with a gentle bob.
@(private = "file")
boss_hover_point :: proc(b: Boss, target: rl.Vector2) -> rl.Vector2 {
	x := clamp(target.x, BOSS_ARENA_MIN_X, BOSS_ARENA_MAX_X)
	y := b.home.y + math.sin(b.bob_phase * BOSS_BOB_FREQ) * BOSS_BOB_AMP
	return {x, y}
}

// Ease velocity toward a course for the hover point and sweep against the world
// (no gravity), exactly like the insect's free flight.
@(private = "file")
boss_fly_to :: proc(b: ^Boss, point: rl.Vector2, tm: Tilemap, dt: f32) {
	to := point - boss_center(b^)
	gap := math.sqrt(to.x * to.x + to.y * to.y)
	desired := rl.Vector2{}
	if gap > 0.001 {
		desired = to / gap * BOSS_SPEED
	}
	b.vel = math.lerp(b.vel, desired, min(BOSS_STEER_DAMP * dt, 1))
	tilemap_move_box(&b.box, &b.vel, tm, dt)
}

// Spit one volley of venom globs evenly around the boss, rotated by the running
// spin so successive volleys wind into a spiral. Phases 1-2 fire dense rings on a
// slow cadence; phase 3 fires five globs on a fast one, so the arms read as
// continuous spiral streams.
@(private = "file")
boss_fire_ring :: proc(b: ^Boss) {
	globs := BOSS_HELL_RING
	spin := f32(BOSS_HELL_SPIN)
	if b.phase >= 3 {
		globs = BOSS_HELL3_STREAMS
		spin = BOSS_HELL3_SPIN
	}
	origin := boss_center(b^)
	for i in 0 ..< globs {
		ang := b.hell_spin + f32(i) * (2 * math.PI / f32(globs))
		dir := rl.Vector2{math.cos(ang), math.sin(ang)}
		boss_add_venom(b, origin, dir * BOSS_VENOM_SPEED)
	}
	b.hell_spin += spin
}

@(private = "file")
boss_add_venom :: proc(b: ^Boss, pos, vel: rl.Vector2) {
	for &v in b.venom {
		if !v.alive {
			v = {pos = pos, vel = vel, alive = true}
			return
		}
	}
}

// The venom pool's footprint: the contiguous run of solid surface tiles under the
// player's feet. ok is false while they're airborne over a gap (the cast whiffs).
@(private = "file")
boss_pool_footprint :: proc(p: Player, tm: Tilemap) -> (rect: rl.Rectangle, ok: bool) {
	feet_y := p.box.y + p.box.height + 1
	row := int(feet_y / f32(tm.tile_h))
	col := int((p.box.x + p.box.width / 2) / f32(tm.tile_w))
	if !tilemap_is_solid(tm, col, row) {
		return
	}
	c0 := col
	for tilemap_is_solid(tm, c0 - 1, row) {
		c0 -= 1
	}
	c1 := col
	for tilemap_is_solid(tm, c1 + 1, row) {
		c1 += 1
	}
	surface_y := f32(row * tm.tile_h)
	rect = {
		f32(c0 * tm.tile_w),
		surface_y - BOSS_POOL_RISE,
		f32((c1 - c0 + 1) * tm.tile_w),
		BOSS_POOL_RISE,
	}
	return rect, true
}

// Flood the platform the player is standing on with a venom puddle.
@(private = "file")
boss_place_pool :: proc(b: ^Boss, p: Player, tm: Tilemap) {
	rect, ok := boss_pool_footprint(p, tm)
	if !ok {
		return // airborne over a gap: the cast whiffs
	}
	b.pool = rect
	b.pool_t = BOSS_POOL_DURATION
	b.pool_tick = 0
}

// Advance every live glob, retiring it on a solid tile (with a splash of droplets
// back off the surface) or silently off the map. Reflected globs (bounced by a
// Daring Dash) keep flying; player.odin resolves their hits.
@(private = "file")
boss_update_venom :: proc(b: ^Boss, tm: Tilemap, dt: f32) {
	map_w := tilemap_pixel_width(tm)
	map_h := tilemap_pixel_height(tm)
	for &v in b.venom {
		if !v.alive {
			continue
		}
		v.pos += v.vel * dt
		tx := int(math.floor(v.pos.x / f32(tm.tile_w)))
		ty := int(math.floor(v.pos.y / f32(tm.tile_h)))
		if tilemap_is_solid(tm, tx, ty) {
			v.alive = false
			venom_splash_spawn(b.splash[:], v.pos, v.vel)
		} else if v.pos.x < 0 || v.pos.y < 0 || v.pos.x > map_w || v.pos.y > map_h {
			v.alive = false
		}
	}
}

// March along the beam's heading until it buries into a solid tile, returning the
// clipped length. hit is false when it ran its full length unobstructed.
@(private = "file")
boss_beam_clip :: proc(origin, dir: rl.Vector2, tm: Tilemap) -> (length: f32, hit: bool) {
	length = BOSS_BEAM_STEP
	for length < BOSS_BEAM_LEN {
		pt := origin + dir * length
		tx := int(math.floor(pt.x / f32(tm.tile_w)))
		ty := int(math.floor(pt.y / f32(tm.tile_h)))
		if tilemap_is_solid(tm, tx, ty) {
			return length, true
		}
		length += BOSS_BEAM_STEP
	}
	return BOSS_BEAM_LEN, false
}

// Resolve the boss's offense against the player: venom globs on contact, the live
// beam, and a venom pool underfoot. Kept game-side and decoupled, mirroring
// insects_hit_player. `dt` drives the beam/pool damage intervals.
boss_hit_player :: proc(b: ^Boss, p: ^Player, dt: f32) {
	// Venom globs.
	for &v in b.venom {
		if !v.alive || v.reflected {
			continue
		}
		if rl.CheckCollisionPointRec(v.pos, p.box) {
			if player_try_reflect(p, &v) {
				continue
			}
			player_hit_by_venom(p)
			v.alive = false
		}
	}

	// Charged beam: a venom lance that bites on an interval while the player stands
	// in it. Only live during the fire window.
	if b.active && b.state == .Beam_Fire {
		b.beam_tick = max(0, b.beam_tick - dt)
		a := boss_center(b^)
		end := a + b.beam_dir * b.beam_len
		if seg_hits_rect(a, end, p.box, BOSS_BEAM_HALF) && b.beam_tick <= 0 {
			player_hit_by_venom(p)
			b.beam_tick = BOSS_BEAM_TICK
		}
	}

	// Venom pool: poisons anyone lingering on the flooded platform.
	if b.pool_t > 0 {
		b.pool_tick = max(0, b.pool_tick - dt)
		if rl.CheckCollisionRecs(p.box, b.pool) && b.pool_tick <= 0 {
			player_hit_by_venom(p)
			b.pool_tick = BOSS_POOL_TICK
		}
	}
}

// Segment vs axis-aligned rect, with the rect fattened by `pad` to stand in for the
// beam's half-width. Endpoints-inside or any edge crossing counts as a hit.
@(private = "file")
seg_hits_rect :: proc(a, c: rl.Vector2, rect: rl.Rectangle, pad: f32) -> bool {
	r := rl.Rectangle{rect.x - pad, rect.y - pad, rect.width + 2 * pad, rect.height + 2 * pad}
	if rl.CheckCollisionPointRec(a, r) || rl.CheckCollisionPointRec(c, r) {
		return true
	}
	tl := rl.Vector2{r.x, r.y}
	tr := rl.Vector2{r.x + r.width, r.y}
	br := rl.Vector2{r.x + r.width, r.y + r.height}
	bl := rl.Vector2{r.x, r.y + r.height}
	pt: rl.Vector2
	return(
		rl.CheckCollisionLines(a, c, tl, tr, &pt) ||
		rl.CheckCollisionLines(a, c, tr, br, &pt) ||
		rl.CheckCollisionLines(a, c, br, bl, &pt) ||
		rl.CheckCollisionLines(a, c, bl, tl, &pt) \
	)
}

boss_draw :: proc(b: Boss, assets: Boss_Assets) {
	// Local copy: the by-value parameter's array isn't addressable for slicing.
	splash := b.splash
	if !b.active && !b.dying {
		// Globs and splash may still be settling after a kill; draw those, nothing else.
		for v in b.venom {
			if v.alive {
				boss_draw_venom(v)
			}
		}
		venom_splash_draw(splash[:])
		return
	}

	// Pool sits on the platform, under everything. While a cast winds up, its
	// telegraph pulses on the platform it's tracking (she keeps moving, so this
	// outline is the player's warning).
	if b.pool_t > 0 {
		boss_draw_pool(b)
	}
	if b.active && b.pool_cast > 0 && b.pool_target_ok {
		boss_draw_pool_telegraph(b)
	}

	for v in b.venom {
		if v.alive {
			boss_draw_venom(v)
		}
	}
	venom_splash_draw(splash[:])

	// Healing bugs sit under her sprite (their beams run into her core), and their
	// death bursts must keep playing through her own death clip.
	bugs := b.bugs
	healbugs_draw(bugs[:], b.active, boss_center(b), assets)

	// Slain: the death clip plays her bursting into husk debris that dissolves to
	// nothing (the sheet fades itself out; no tint needed). Its cells are wider than
	// the body, so center the frame on her core.
	if b.dying {
		frame := min(int(b.death_time * BOSS_DEATH_FPS), BOSS_DEATH_FRAMES - 1)
		src := rl.Rectangle{f32(frame * BOSS_DEATH_CELL_W), 0, BOSS_DEATH_CELL_W, BOSS_DEATH_CELL_H}
		if b.facing_left {
			src.width = -BOSS_DEATH_CELL_W
		}
		w := f32(BOSS_DEATH_CELL_W)
		h := f32(BOSS_DEATH_CELL_H)
		c := boss_center(b)
		rl.DrawTexturePro(assets.death, src, {c.x - w / 2, c.y - h / 2, w, h}, {}, 0, rl.WHITE)
		return
	}

	// Spawn cinematic: the materialize sheet replaces the flap cycle, its frames
	// spread across the whole duration.
	if b.active && b.state == .Spawn {
		progress := clamp(b.state_time / BOSS_SPAWN_DUR, 0, 1)
		sframe := min(int(progress * BOSS_SPAWN_FRAMES), BOSS_SPAWN_FRAMES - 1)
		ssrc := rl.Rectangle{f32(sframe * BOSS_FRAME), 0, BOSS_FRAME, BOSS_FRAME}
		if b.facing_left {
			ssrc.width = -BOSS_FRAME
		}
		sdst := rl.Rectangle{b.box.x - BOSS_OFFSET_X, b.box.y - BOSS_OFFSET_Y, BOSS_FRAME, BOSS_FRAME}
		rl.DrawTexturePro(assets.spawn, ssrc, sdst, {}, 0, rl.WHITE)
		return
	}

	// Body.
	frame := int(b.anim_time * BOSS_FLAP_FPS) % BOSS_FLAP_FRAMES
	src := rl.Rectangle{f32(frame * BOSS_FRAME), 0, BOSS_FRAME, BOSS_FRAME}
	if b.facing_left {
		src.width = -BOSS_FRAME
	}
	dst := rl.Rectangle{b.box.x - BOSS_OFFSET_X, b.box.y - BOSS_OFFSET_Y, BOSS_FRAME, BOSS_FRAME}

	if b.flash > 0 {
		flash := b.flash
		rl.SetShaderValue(assets.flash_shader, assets.flash_loc, &flash, .FLOAT)
		rl.BeginShaderMode(assets.flash_shader)
		rl.DrawTexturePro(assets.flap, src, dst, {}, 0, rl.WHITE)
		rl.EndShaderMode()
	} else if poison_overlay_begin(b.poison_timer) {
		rl.DrawTexturePro(assets.flap, src, dst, {}, 0, rl.WHITE)
		rl.EndShaderMode()
	} else {
		rl.DrawTexturePro(assets.flap, src, dst, {}, 0, rl.WHITE)
	}

	// Beam / its telegraph draws over the body, emanating from her core. Only while
	// she's alive and casting -- never trailing out of the death clip.
	if b.active {
		if b.state == .Beam_Charge {
			boss_draw_beam_charge(b)
		} else if b.state == .Beam_Fire {
			boss_draw_beam(b)
		}
	}
}

// A venom glob: a hot chartreuse core in a translucent glow with a short travel
// streak. Reflected globs glow warm and fly faster, so the streak is normalized.
@(private = "file")
boss_draw_venom :: proc(v: Bullet) {
	spd := BOSS_VENOM_SPEED * (v.reflected ? f32(REFLECT_SPEED_BOOST) : 1)
	dir := v.vel / spd
	tail := v.pos - dir * LASER_LEN
	glow := v.reflected ? REFLECT_GLOW_COLOR : INSECT_VENOM_GLOW_COLOR
	core := v.reflected ? REFLECT_CORE_COLOR : INSECT_VENOM_CORE_COLOR
	rl.DrawLineEx(tail, v.pos, LASER_GLOW_W, glow)
	rl.DrawCircleV(v.pos, 2.4, glow)
	rl.DrawCircleV(v.pos, 1.5, core)
}

// The charge telegraph: a thin, pulsing aim line so the player can read where the
// lance will land and step off it.
@(private = "file")
boss_draw_beam_charge :: proc(b: Boss) {
	a := boss_center(b)
	end := a + b.beam_dir * b.beam_len
	pulse := 0.5 + 0.5 * math.sin(b.state_time * 22)
	col := INSECT_VENOM_GLOW_COLOR
	col.a = u8(60 + 120 * pulse)
	rl.DrawLineEx(a, end, 2, col)
	// A gathering bead at the muzzle that swells as the charge completes.
	r := 2 + 5 * clamp(b.state_time / BOSS_BEAM_CHARGE, 0, 1)
	rl.DrawCircleV(a, r, INSECT_VENOM_CORE_COLOR)
}

// The fired lance: a fat translucent venom beam with a bright core line.
@(private = "file")
boss_draw_beam :: proc(b: Boss) {
	a := boss_center(b)
	end := a + b.beam_dir * b.beam_len
	rl.DrawLineEx(a, end, BOSS_BEAM_WIDTH, INSECT_VENOM_GLOW_COLOR)
	rl.DrawLineEx(a, end, BOSS_BEAM_WIDTH * 0.45, INSECT_VENOM_CORE_COLOR)
}

// The cast telegraph: a pulsing outline over the platform the pool will flood,
// mirroring the beam's pulsing aim line.
@(private = "file")
boss_draw_pool_telegraph :: proc(b: Boss) {
	pulse := 0.5 + 0.5 * math.sin((BOSS_POOL_CAST - b.pool_cast) * 22)
	col := INSECT_VENOM_GLOW_COLOR
	col.a = u8(60 + 120 * pulse)
	rl.DrawRectangleLinesEx(b.pool_target, 1, col)
}

// The venom pool: a translucent puddle on the platform that fades as it expires,
// with a brighter rim so it reads as a wet hazard.
@(private = "file")
boss_draw_pool :: proc(b: Boss) {
	frac := clamp(b.pool_t / BOSS_POOL_DURATION, 0, 1)
	fill := INSECT_VENOM_GLOW_COLOR
	fill.a = u8(140 * (0.4 + 0.6 * frac))
	rl.DrawRectangleRec(b.pool, fill)
	rim := INSECT_VENOM_CORE_COLOR
	rim.a = u8(200 * frac)
	rl.DrawRectangleLinesEx(b.pool, 1, rim)
}
