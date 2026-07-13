package game

import "core:math"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

// The sprite sheets are 32x32 frames, but the character only fills part of each
// frame. The collision box is the tighter silhouette of the standing poses
// (~14 wide x 24 tall), with the feet sitting on the bottom edge of the frame.
// Drawing offsets map the box back onto the full frame.
FRAME_SIZE :: 32
HITBOX_W :: 14
HITBOX_H :: 24
HITBOX_OFFSET_X :: (FRAME_SIZE - HITBOX_W) / 2 // 9: box is horizontally centered in the frame
HITBOX_OFFSET_Y :: FRAME_SIZE - HITBOX_H // 8: feet on the frame's bottom edge

// Tuned in pixels/second; 1 world unit == 1 pixel, tiles are 16px.
MOVE_SPEED :: 250.0
GRAVITY :: 800.0
JUMP_SPEED :: 295.0 // ~3 tiles of jump height
MAX_FALL_SPEED :: 600.0
MAX_JUMPS :: 2 // ground jump + one air (double) jump
LAND_MIN_SPEED :: 200.0 // impact speed below which we skip the landing recovery
FOOTSTEP_INTERVAL :: 0.28 // seconds between footfall sfx while running

PLAYER_MAX_HP :: 175 // base ceiling; the Vitality upgrade raises it (see player_max_hp)
VITALITY_HP_BONUS :: 45 // extra max HP granted by the Vitality upgrade
BULLET_DAMAGE :: 4 // each laser bolt's bite out of an enemy's health
CRIT_CHANCE :: 3 // percent chance a Mission Critical bullet crits
CRIT_MULTIPLIER :: 3 // a crit deals this many times the base bullet damage
MAX_CRIT_LABELS :: 16
CRIT_LABEL_LIFE :: 0.7 // seconds a floating "CRIT!" label lingers
CRIT_LABEL_RISE :: 30.0 // px/s a "CRIT!" label drifts upward as it fades

// Aura shield: a regenerating buffer that soaks damage before it reaches HP.
// Overflow past the aura spills into HP. HP itself never regenerates -- only the
// aura does, after a quiet spell with no incoming damage. The recharge delay is
// longer when a hit drops the aura all the way to empty (a "break").
AURA_MAX :: 50
EXTRA_AURA_BONUS :: 10 // extra aura cap granted by the Extra Aura upgrade
AURA_REGEN_RATE :: 25.0 // aura points restored per second once recharging
AURA_REGEN_DELAY :: 2.0 // seconds of no damage before a partial aura recharges
AURA_BROKEN_DELAY :: 4.0 // seconds before a fully-broken aura recharges

// Melee: an enemy at point-blank sits inside a bolt's spawn point, so shots
// whiff straight through it. When anything live is within the swing's reach and
// fire is held or pressed, the trigger swaps to a two-hit knife swing instead
// (cf. Metal Slug): the rifle is holstered for the animation and each
// connecting slash bites every enemy in the zone. The sheet's frames are 48
// wide rather than 32 -- the body sits in the usual columns, the extra 16px
// reaching in front for the slash -- anchored between the player's feet.
MELEE_DAMAGE :: 4 // per landed slash; a full swing lands two
MELEE_HITS :: 2
MELEE_HIT_FRAME_1 :: 1 // the horizontal slash
MELEE_HIT_FRAME_2 :: 3 // the vertical follow-up
MELEE_REACH :: 28.0 // swing reach in front of the feet-center, world px
MELEE_BACK :: 2.0 // slight reach behind center so a dead-on overlap still counts

// Dash: a brief horizontal burst that grants invulnerability for its whole
// duration, then locks out behind a cooldown. The dash is flat -- gravity is
// suspended while it runs -- so it reads as a clean lunge in air or on ground.
DASH_SPEED :: 510.0 // px/s, ~3.3x walk speed
DASH_DURATION :: 0.26 // seconds the burst (and its i-frames) lasts
DASH_COOLDOWN :: 0.7 // seconds before another dash is allowed

// Daring Dash upgrade: a dash that bounces enemy projectiles back at the pack.
// The reflected shot reverses course (with a speed boost) and deals a flat bite
// to the first enemy it strikes, paying out Hol on a kill like any other.
REFLECT_SPEED_BOOST :: 1.4 // multiplier on the bounced projectile's speed
REFLECT_DAMAGE :: 12 // damage a reflected projectile deals to an enemy
// A reflected shot recolors to a warm palette so it reads as "yours" streaking
// back at the pack, regardless of the enemy color it came from.
REFLECT_GLOW_COLOR :: rl.Color{255, 150, 40, 120}
REFLECT_CORE_COLOR :: rl.Color{255, 240, 170, 255}

Anim_State :: enum {
	Idle,
	Run,
	Jump,
	Fall,
	Land,
	Dash,
	Melee,
}

Animation :: struct {
	texture: rl.Texture2D,
	frames:  int,
	fps:     f32,
	loop:    bool,
}

Bullet :: struct {
	pos:          rl.Vector2,
	vel:          rl.Vector2,
	alive:        bool,
	reflected:    bool, // an enemy shot bounced back by a Daring Dash; now hits enemies
	bounces_left: int, // Bounce Around: ricochets remaining after striking an enemy
	last_hit:     rawptr, // the enemy struck last, skipped so a ricochet can't double-tap it
}

// The special attack: a giant fireball lobbed along the aim. It barrels through
// enemy fire, snuffing out any projectile it overlaps, and bursts on the first
// enemy or wall it reaches -- a heavy hit for a limited stock of charges.
Fireball :: struct {
	pos:       rl.Vector2,
	vel:       rl.Vector2,
	anim_time: f32, // drives the looping flame animation
	alive:     bool,
	poison:    bool, // a venom bottle (Poison Cocktail) rather than the default fireball
}

// A spark thrown off when a laser splashes against a solid tile. `life` counts
// down; the spark is free when it reaches zero.
Spark :: struct {
	pos:  rl.Vector2,
	vel:  rl.Vector2,
	life: f32,
}

// A mote of Hol -- the game's currency -- shaken loose when an enemy dies. It
// pops outward from the kill, then homes in on the player and is banked on
// contact. `active` marks a live mote; a spent slot is reused for the next kill.
Hol_Orb :: struct {
	pos:    rl.Vector2,
	vel:    rl.Vector2,
	active: bool,
}

// A floating "CRIT!" label spawned where a Mission Critical bullet lands, drawn
// for debugging. `life` counts down; the label is free when it reaches zero.
Crit_Label :: struct {
	pos:  rl.Vector2,
	life: f32,
}

// A frozen echo of the player sprite, dropped along the dash path. Each one
// fades from a cool tint to nothing over its `life`, forming the dash trail.
Afterimage :: struct {
	texture:     rl.Texture2D,
	frame:       int,
	pos:         rl.Vector2, // draw top-left, already in frame space
	facing_left: bool,
	life:        f32,
}

Player :: struct {
	box:           rl.Rectangle, // collision box, in world pixels
	spawn:         rl.Vector2, // respawn point (feet), in world pixels
	hp:            int,
	aura:          f32, // shield buffer, 0..AURA_MAX; soaks damage before HP
	aura_delay:    f32, // > 0 while the aura is locked out of recharging
	burn_tick:     f32, // counts down between flamethrower damage ticks
	venom_timer:   f32, // > 0 while insect poison is ticking down
	venom_tick:    f32, // counts down between poison damage ticks
	vel:           rl.Vector2,
	on_ground:     bool,
	facing_left:   bool,
	jumps_left:    int,
	state:         Anim_State,
	anim_time:     f32,
	footstep_timer: f32, // counts down between footfall sfx while running
	anims:         [Anim_State]Animation,
	rifle:         rl.Texture2D,
	aim_angle:     f32, // degrees, screen-space (0 = right, +90 = down); derived each frame
	aim_vert:      f32, // held aim as a tilt off forward (+ = up), clamped to the arc
	fire_timer:    f32,
	gun_recoil:    f32, // 0..1 rifle recoil, spikes on fire and decays
	bullets:       [MAX_BULLETS]Bullet,
	fireballs:      [MAX_FIREBALLS]Fireball,
	fireballs_left: int, // remaining special-attack charges
	fireball_tex:   rl.Texture2D,
	venom_tex:      rl.Texture2D, // poison-bottle special sheet (Poison Cocktail)
	fire_particles: [MAX_FIRE_PARTICLES]Spark, // embers from fireball detonations
	venom_particles: [MAX_VENOM_PARTICLES]Spark, // green droplets from venom-bottle shatters
	sparks:        [MAX_SPARKS]Spark,
	crit_labels:   [MAX_CRIT_LABELS]Crit_Label, // floating "CRIT!" debug text from crits
	melee_hits:    int, // slashes already landed this swing (of MELEE_HITS)
	dash_timer:    f32, // > 0 while the dash burst is active
	dash_cooldown: f32, // > 0 while the dash is locked out
	dash_dir:      f32, // -1 or +1, the locked direction of the active dash
	invuln_timer:  f32, // > 0 while the player cannot take damage
	afterimages:   [MAX_AFTERIMAGES]Afterimage,
	afterimage_t:  f32, // counts down to the next trail echo while dashing
	hol:           int, // total Hol currency banked, shown on the HUD
	hol_orbs:      [MAX_HOL_ORBS]Hol_Orb, // motes in flight from kills to the player
	upgrades:      [Upgrade]bool, // permanent powerups the player has earned
	flashbang_t:   f32, // > 0 while the flashbang's white screen-flash fades out
	sniper_charge: f32, // Sniper: 0..SNIPER_CHARGE_TIME while fire is held
	sniper_mote_t: f32, // counts down between charge motes while charging
	sniper_particles: [MAX_SNIPER_PARTICLES]Spark, // motes converging on the muzzle
	tracer_to:     rl.Vector2, // charge tracer endpoint, clipped to the first wall
	beam_from:     rl.Vector2, // fired beam endpoints, for the fading draw
	beam_to:       rl.Vector2,
	beam_timer:    f32, // > 0 while the fired beam is still drawn
}

// Rifle overlay: pivot is on the frame's center column at the gun's centerline
// (measured from the sprite's opaque pixels, which span y[20..24]). It sits
// between the frame's mid-center (16,16) and bottom-center (16,32). The muzzle
// is at the right edge of the opaque pixels, so the barrel reaches ~12px out.
RIFLE_PIVOT_X :: 16
RIFLE_PIVOT_Y :: 22
RIFLE_BARREL_LEN :: 12
// Aim arc, measured from straight-forward. Total sweep is 2*AIM_LIMIT, kept
// just under 180 degrees so the gun never spins all the way around.
AIM_LIMIT :: 85.0
// How far off the vertical the aim must lean before it commits to a left/right
// facing. Expressed as |horizontal| / |vertical|: tan(10deg) ~= 0.176, so within a
// ~10deg cone of straight up/down a tiny horizontal wobble won't mirror the body.
FACING_FLIP_TAN :: 0.176
// Gamepad aim smoothing: how fast the held aim eases toward the stick direction,
// per second (higher = snappier, lower = floatier). Easing instead of snapping
// filters thumb jitter so a near-horizontal or near-vertical hold settles cleanly
// instead of twitching, which makes aiming straight forward or up much easier.
// Mouse aim stays 1:1 -- a lagging cursor would feel worse, not better.
//
// The rate scales with stick deflection: SOFT at the dead-zone edge, RATE at full
// tilt. A grazed stick drifts the aim gently instead of whipping it at flick
// speed, while a committed full push stays as responsive as before. RATE also
// drives the ease-to-cardinal snap when the stick is released.
AIM_SMOOTH_RATE :: 18.0
AIM_SMOOTH_SOFT :: 5.0

MAX_BULLETS :: 64
BULLET_SPEED :: 460.0
FIRE_COOLDOWN :: 0.14 // seconds between shots
BOUNCE_MAX :: 2 // Bounce Around: ricochets a shot makes to nearby enemies

// Sniper upgrade: the rifle stops autofiring; holding fire instead builds a
// charge, and releasing looses an instant piercing beam along the aim -- but
// only from a full charge; an early release dumps what was banked. The beam is
// a hitscan ray marched in small steps so hits land in distance order: it bites
// every enemy it crosses once, splashes on the first solid tile, and only the
// boss is dense enough to stop it early.
SNIPER_DAMAGE :: 16 // base damage per enemy pierced
SNIPER_CHARGE_TIME :: 0.75 // seconds of held fire to loose a beam
SNIPER_BEAM_RANGE :: 520.0 // max beam reach, world px
SNIPER_BEAM_STEP :: 4.0 // ray-march step, under every enemy hitbox's size
SNIPER_BEAM_STEPS :: int(SNIPER_BEAM_RANGE / SNIPER_BEAM_STEP)
SNIPER_BEAM_LIFE :: 0.22 // seconds the fired beam lingers on screen
SNIPER_MAX_HITS :: 24 // enemies one beam can pierce (skip-list capacity)
SNIPER_SHAKE_MAG :: 2.5 // screenshake kick when the beam fires
SNIPER_SHAKE_DUR :: 0.12

// The fired beam draws as three additive layers -- a wide menacing red sheath
// over a hot orange body over a white core -- all fading with beam_timer.
SNIPER_BEAM_GLOW_W :: 7.0
SNIPER_BEAM_MID_W :: 3.4
SNIPER_BEAM_CORE_W :: 1.4
SNIPER_GLOW_COLOR :: rl.Color{255, 40, 40, 110}
SNIPER_MID_COLOR :: rl.Color{255, 120, 90, 200}
SNIPER_CORE_COLOR :: rl.Color{255, 245, 230, 255}

// Charge-up effect (primitive particles, like every other effect here): red
// motes spawn on a ring around the muzzle and fly straight inward, each timed
// to die on arrival, so the charge reads as energy drawn into the barrel. A
// dim tracer telegraphs the shot line and a muzzle glow swells with the charge.
MAX_SNIPER_PARTICLES :: 48
SNIPER_PARTICLE_INTERVAL :: 0.03 // seconds between motes while charging
SNIPER_PARTICLE_RADIUS :: 18.0 // spawn ring radius around the muzzle
SNIPER_PARTICLE_SPEED :: 90.0 // px/s inward
SNIPER_PARTICLE_SIZE :: 1.5 // mote radius, world px
SNIPER_MOTE_COLOR :: rl.Color{255, 80, 60, 220}
SNIPER_TRACER_COLOR :: rl.Color{255, 60, 50, 90} // alpha scaled by charge

// Fireball special: a 16x16 flame sprite (4 frames) that flies along the aim,
// cancels enemy projectiles it passes over, and detonates for FIREBALL_DAMAGE on
// the first enemy or solid tile. The player carries a small stock of charges.
FIREBALL_START_AMMO :: 6
FIREBALL_DAMAGE :: 20
MAX_FIREBALLS :: 4 // in-flight fireballs (stock is the real limit; this caps overlap)
FIREBALL_SPEED :: 300.0
FIREBALL_SIZE :: 16.0 // the sprite (and collision box) is 16x16 world px

// Flashbang upgrade: the special becomes a flash grenade that detonates on the
// spot, stunning every on-screen enemy and whiting out the view. The screen flash
// is kept deliberately mild (a soft peak, a single smooth fade, no strobe) so it
// stays comfortable for light-sensitive players.
FLASHBANG_STUN :: 5.0 // seconds enemies in sight are frozen
FLASHBANG_FLASH_TIME :: 1.1 // seconds the white overlay takes to fade out
FLASHBANG_FLASH_PEAK :: 165 // peak overlay alpha (well under full white)
FIREBALL_HALF :: FIREBALL_SIZE / 2
FIREBALL_FRAMES :: 4
FIREBALL_FPS :: 14.0

// Fireball detonation burst: a spray of fat, fiery embers thrown out when a
// fireball bursts on an enemy or wall. Bigger and longer-lived than the laser's
// impact sparks, and lobbed in all directions from the point of impact.
MAX_FIRE_PARTICLES :: 96
FIRE_BURST_COUNT :: 16 // embers per detonation
FIRE_PARTICLE_SPEED :: 160.0 // px/s, scaled by a random 0.3..1.0 per ember
FIRE_PARTICLE_LIFE :: 0.5 // seconds, scaled by a random 0.6..1.0 per ember
FIRE_PARTICLE_GRAVITY :: 220.0 // px/s^2, so embers arc down as they fade
FIRE_PARTICLE_DRAG :: 3.0 // velocity damping/sec, gives the burst a puffed-out feel
FIRE_PARTICLE_SIZE :: 3.6 // base ember radius (laser sparks are ~1.6), world px
FIRE_GLOW_COLOR :: rl.Color{255, 110, 30, 130} // translucent outer flame
FIRE_CORE_COLOR :: rl.Color{255, 225, 130, 255} // hot inner core

// Poison Cocktail upgrade: the special becomes a venom bottle that flies along the
// aim like the fireball, shatters on the first enemy or wall for POISON_IMPACT
// damage, and -- on an enemy that survives the hit -- leaves a poison DOT that bleeds
// POISON_DOT_TOTAL more damage over POISON_DOT_DURATION. The bottle sheet is a
// 7-frame tumble (112x16), so it animates without rotating to its heading.
POISON_IMPACT_DAMAGE :: 15
POISON_DOT_TOTAL :: 11 // total DOT damage dealt over the duration
POISON_DOT_DURATION :: 4.0 // seconds the poison lingers
POISON_DOT_DAMAGE :: 1 // damage bitten off per tick
POISON_DOT_INTERVAL :: POISON_DOT_DURATION / f32(POISON_DOT_TOTAL) // 11 ticks of 1
POISON_BOMB_FRAMES :: 7 // frames in the poison-bottle sheet (112/16)

// Venom shatter burst: green droplets flung from a bottle's impact, with a smaller
// drip shed at a poisoned enemy on each DOT tick. Mirrors the fire ember burst but
// heavier and slower, so it reads as splashing liquid rather than flying embers.
MAX_VENOM_PARTICLES :: 96
VENOM_BURST_COUNT :: 18 // droplets per bottle shatter
VENOM_TICK_DRIP_COUNT :: 3 // droplets shed at a poisoned enemy each tick
VENOM_PARTICLE_SPEED :: 150.0 // px/s, scaled by a random 0.3..1.0 per droplet
VENOM_PARTICLE_LIFE :: 0.55 // seconds, scaled by a random 0.6..1.0 per droplet
VENOM_PARTICLE_GRAVITY :: 260.0 // px/s^2, so droplets fall as they fade
VENOM_PARTICLE_DRAG :: 2.5 // velocity damping/sec
VENOM_PARTICLE_SIZE :: 3.2 // base droplet radius, world px
VENOM_GLOW_COLOR :: rl.Color{120, 230, 60, 120} // translucent outer splash
VENOM_CORE_COLOR :: rl.Color{200, 255, 130, 255} // bright inner droplet

// Hol drops: every kill sheds HOL_PER_KILL white motes at the corpse. Each pops
// outward, then accelerates toward the player like a magnet and banks one Hol on
// contact -- so the HUD total ticks up as the motes stream in.
HOL_PER_KILL :: 5
MAX_HOL_ORBS :: 128 // pool cap; comfortably over a few simultaneous kills
HOL_ORB_POP_SPEED :: 95.0 // initial outward burst, px/s (scaled 0.4..1.0 per mote)
HOL_ORB_DRAG :: 2.2 // bleeds the outward pop so the homing pull takes over
HOL_ORB_ACCEL :: 1000.0 // homing acceleration toward the player, px/s^2
HOL_ORB_MAX_SPEED :: 540.0 // terminal homing speed, px/s
HOL_ORB_COLLECT_DIST :: 6.0 // within this of the player center, the mote is banked
HOL_ORB_SIZE :: 2.6 // core radius, world px (glow is wider)
HOL_GLOW_COLOR :: rl.Color{170, 215, 255, 70} // soft cool-white halo
HOL_CORE_COLOR :: rl.Color{255, 255, 255, 255} // bright white core

// Each shot kicks the rifle: a normalized 0..1 recoil that spikes to 1 on fire
// and decays, driving a barrel-ward pushback and an upward muzzle climb in draw.
GUN_RECOIL_KICK :: 3.0 // peak pushback along the barrel, world px
GUN_RECOIL_ANGLE :: 11.0 // peak muzzle climb, degrees
GUN_RECOIL_DAMP :: 16.0 // higher == recoil settles faster

// Bullets render as glowing laser streaks (raylib has no particle system, so we
// draw a beam with line primitives): a translucent outer glow over a hot core.
LASER_LEN :: 9.0 // streak length trailing the bullet, world px
LASER_CORE_W :: 1.6
LASER_GLOW_W :: 3.5
LASER_GLOW_COLOR :: rl.Color{255, 90, 40, 90}
LASER_CORE_COLOR :: rl.Color{255, 230, 140, 255}

// Aiming aid: a thin guide line from the muzzle along the current aim, capped
// with a reticle ring. Shown for both mouse and gamepad (it replaces the OS
// cursor entirely) so the player always reads the rifle's heading the same way.
AIM_AID_LEN :: 100.0 // guide-line length out from the muzzle, world px
AIM_AID_COLOR :: rl.Color{255, 230, 140, 120} // dim tint of the laser core
AIM_RETICLE_R :: 4.0 // reticle ring radius, world px

// Impact sparks: a quick burst sprayed back off the tile a laser hits.
MAX_SPARKS :: 128
SPARKS_PER_HIT :: 6
SPARK_SPEED :: 130.0 // px/s, scaled by a random 0.4..1.0 per spark
SPARK_LIFE :: 0.35 // seconds, scaled by a random 0.6..1.0 per spark
SPARK_SPREAD :: 60 // degrees either side of the rebound direction
SPARK_GRAVITY :: 420.0 // px/s^2, so sparks arc downward as they fade

// Dash trail: echoes of the player sprite spaced along the lunge, each fading
// from a cool tint to clear. Raylib has no particle system, so these are just
// faded re-draws of the current animation frame (cf. the laser/spark code).
MAX_AFTERIMAGES :: 24
AFTERIMAGE_LIFE :: 0.26 // seconds an echo takes to fade out
AFTERIMAGE_INTERVAL :: 0.02 // seconds between echoes while dashing
AFTERIMAGE_TINT :: rl.Color{120, 200, 255, 170} // peak (cool blue) tint, scaled by life

// While the landing crouch plays, the rifle dips with the body and eases back up.
RIFLE_LAND_DROP :: 4.0 // peak downward offset, world px

player_init :: proc(p: ^Player, spawn: rl.Vector2) {
	p.anims[.Idle] = {rl.LoadTexture("assets/sprites/player/player_idle.png"), 8, 8, true}
	p.anims[.Run] = {rl.LoadTexture("assets/sprites/player/player_run.png"), 8, 12, true}
	p.anims[.Jump] = {rl.LoadTexture("assets/sprites/player/player_jump.png"), 4, 12, false}
	p.anims[.Fall] = {rl.LoadTexture("assets/sprites/player/player_falling.png"), 4, 10, false}
	p.anims[.Land] = {rl.LoadTexture("assets/sprites/player/player_land.png"), 12, 24, false}
	// 8 frames played once across the dash burst: 8 / DASH_DURATION ~= 30.8 fps, so
	// the clip lands on its final pose right as the burst ends.
	p.anims[.Dash] = {rl.LoadTexture("assets/sprites/player/player_dash.png"), 8, 31, false}
	p.anims[.Melee] = {rl.LoadTexture("assets/sprites/player/player_melee_attack.png"), 6, 14, false}
	p.rifle = rl.LoadTexture("assets/sprites/player/player_rifle.png")
	p.fireball_tex = rl.LoadTexture("assets/sprites/player/player_base_special_attack.png")
	p.venom_tex = rl.LoadTexture("assets/sprites/player/player_poison_bomb_special.png")

	// Spawn point is a Tiled "point": place the box so its feet rest there.
	p.spawn = spawn
	p.box = {spawn.x - HITBOX_W / 2, spawn.y - HITBOX_H, HITBOX_W, HITBOX_H}
	p.hp = player_max_hp(p^)
	p.aura = player_aura_max(p^)
	p.fireballs_left = FIREBALL_START_AMMO
	p.state = .Idle
}

// Restore the player to a clean starting state at the spawn point: full health,
// no in-flight bullets/sparks/trail, all timers cleared. Used to (re)start a run.
player_reset :: proc(p: ^Player) {
	p.box = {p.spawn.x - HITBOX_W / 2, p.spawn.y - HITBOX_H, HITBOX_W, HITBOX_H}
	p.vel = {}
	p.hp = player_max_hp(p^)
	p.aura = player_aura_max(p^)
	p.aura_delay = 0
	p.burn_tick = 0
	p.venom_timer = 0
	p.venom_tick = 0
	p.state = .Idle
	p.jumps_left = MAX_JUMPS
	p.melee_hits = 0
	p.fire_timer = 0
	p.gun_recoil = 0
	p.dash_timer = 0
	p.dash_cooldown = 0
	p.invuln_timer = 0
	p.afterimage_t = 0
	p.bullets = {}
	p.fireballs = {}
	p.fireballs_left = FIREBALL_START_AMMO
	p.fire_particles = {}
	p.venom_particles = {}
	p.sparks = {}
	p.crit_labels = {}
	p.afterimages = {}
	// Banked Hol persists across a reset; only the in-flight motes (which point at
	// the old world) are cleared.
	p.hol_orbs = {}
	p.flashbang_t = 0
	p.sniper_charge = 0
	p.sniper_mote_t = 0
	p.sniper_particles = {}
	p.beam_timer = 0
}

// Take a hit. Damage is ignored while invulnerable (e.g. mid-dash). The aura
// shield soaks the blow first; only what spills past it bites into HP, which
// clamps down to zero (the game-over check in update() acts on the death). Any
// damage stalls the aura's recharge -- longer if this hit broke it outright.
player_damage :: proc(p: ^Player, amount: int) {
	if player_is_invulnerable(p^) {
		return
	}
	remaining := f32(amount)
	absorbed := min(p.aura, remaining)
	p.aura -= absorbed
	remaining -= absorbed
	if remaining > 0 {
		p.hp = max(0, p.hp - int(remaining))
	}
	p.aura_delay = p.aura <= 0 ? AURA_BROKEN_DELAY : AURA_REGEN_DELAY
}

// Tick the aura's recharge. After AURA_*_DELAY seconds clear of damage, the aura
// refills at a steady rate up to its cap. HP is never touched here.
player_update_aura :: proc(p: ^Player, dt: f32) {
	if p.aura_delay > 0 {
		p.aura_delay = max(0, p.aura_delay - dt)
		return
	}
	cap := player_aura_max(p^)
	if p.aura < cap {
		p.aura = min(cap, p.aura + AURA_REGEN_RATE * dt)
	}
}

player_is_dead :: proc(p: Player) -> bool {
	return p.hp <= 0
}

// The player's current HP ceiling: the base, plus any owned max-HP upgrades.
player_max_hp :: proc(p: Player) -> int {
	hp := PLAYER_MAX_HP
	if p.upgrades[.Vitality] {
		hp += VITALITY_HP_BONUS
	}
	return hp
}

// The player's current aura ceiling: the base, plus the Extra Aura upgrade.
player_aura_max :: proc(p: Player) -> f32 {
	cap := f32(AURA_MAX)
	if p.upgrades[.Extra_Aura] {
		cap += EXTRA_AURA_BONUS
	}
	return cap
}

// Apply standing-in-fire damage. While burning (and not shielded), tick a fixed
// bite of damage at a steady interval rather than every frame, so DPS is stable
// regardless of framerate. The timer resets out of the fire so re-entry stings
// immediately.
player_apply_burn :: proc(p: ^Player, burning: bool, dt: f32) {
	if !burning || player_is_invulnerable(p^) {
		p.burn_tick = 0
		return
	}
	p.burn_tick -= dt
	if p.burn_tick <= 0 {
		player_damage(p, HELLBOT_FLAME_TICK_DAMAGE)
		p.burn_tick = HELLBOT_FLAME_TICK_INTERVAL
	}
}

// Take an insect's venom glob. The impact bite is soaked by the aura like any
// hit. The lingering poison, though, only takes hold if the shield was down on
// impact ("if the shield is active, the DOT does not occur") -- a raised aura
// keeps the venom out of the bloodstream entirely. A fresh hit refreshes the
// poison's duration rather than stacking.
player_hit_by_venom :: proc(p: ^Player) {
	if player_is_invulnerable(p^) {
		return
	}
	shielded := p.aura > 0
	player_damage(p, INSECT_VENOM_IMPACT_DAMAGE)
	if !shielded {
		p.venom_timer = INSECT_VENOM_DOT_DURATION
		p.venom_tick = INSECT_VENOM_DOT_INTERVAL
	}
}

// Tick the venom poison. It bites a fixed bite of damage at a steady interval and
// bypasses the aura (it's already in the blood), straight into HP. I-frames (a
// dash) pause the bite but don't cure it. HP never drops the player below the
// game-over check, which acts on the death in update().
player_apply_venom :: proc(p: ^Player, dt: f32) {
	if p.venom_timer <= 0 {
		return
	}
	p.venom_timer = max(0, p.venom_timer - dt)
	if player_is_invulnerable(p^) {
		return
	}
	p.venom_tick -= dt
	if p.venom_tick <= 0 {
		p.hp = max(0, p.hp - INSECT_VENOM_DOT_DAMAGE)
		p.venom_tick = INSECT_VENOM_DOT_INTERVAL
	}
}

player_destroy :: proc(p: ^Player) {
	for anim in p.anims {
		rl.UnloadTexture(anim.texture)
	}
	rl.UnloadTexture(p.rifle)
	rl.UnloadTexture(p.fireball_tex)
	rl.UnloadTexture(p.venom_tex)
}

player_update :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss, camera: rl.Camera2D, dt: f32) {
	ground_at_start := p.on_ground
	if ground_at_start {
		p.jumps_left = MAX_JUMPS
	}

	// --- input ---
	dir := input_move_x() // [-1, 1]; analog from the left stick, full tilt on keys
	// While the landing animation is recovering, plant the player so it doesn't
	// slide. A jump can still cancel out of it (handled below).
	if player_land_active(p^) {
		dir = 0
	}

	// --- dash ---
	dashing := player_update_dash(p, dir, dt)
	if dashing {
		// The dash overrides walk control: a fixed burst along its locked direction.
		p.vel.x = p.dash_dir * DASH_SPEED
		p.facing_left = p.dash_dir < 0
	} else {
		p.vel.x = dir * MOVE_SPEED
		if dir != 0 {
			p.facing_left = dir < 0
		}
	}

	jump_pressed := input_jump_pressed()
	jumped := false
	if jump_pressed && p.jumps_left > 0 && !dashing {
		air_jump := !p.on_ground // a jump taken while already airborne is the double jump
		rl.PlaySound(sfx.player_jump)
		p.vel.y = -JUMP_SPEED
		p.jumps_left -= 1
		p.on_ground = false
		jumped = true
		if air_jump {
			tutorial_notify_double_jump()
		}
	}

	// --- physics ---
	// A dash is flat: gravity is suspended and vertical motion pinned to zero so
	// the lunge holds a straight line in mid-air.
	if dashing {
		p.vel.y = 0
	} else {
		p.vel.y = min(p.vel.y + GRAVITY * dt, MAX_FALL_SPEED)
	}
	was_airborne := !p.on_ground
	impact_speed := p.vel.y // fall speed this frame, before collision zeroes it
	player_move_and_collide(p, tm, dt)
	player_clamp_to_map(p, tm)

	// Rifle recoil bleeds toward zero so each shot's kick is a brief snap.
	p.gun_recoil = math.lerp(p.gun_recoil, f32(0), min(GUN_RECOIL_DAMP * dt, 1))

	// Walking off a ledge spends the ground jump, leaving just the air jump.
	if ground_at_start && !p.on_ground && !jumped {
		p.jumps_left = min(p.jumps_left, MAX_JUMPS - 1)
	}

	// --- animation state ---
	hard_landing := was_airborne && p.on_ground && impact_speed > LAND_MIN_SPEED
	if hard_landing {
		rl.PlaySound(sfx.player_land)
	}
	new_state := player_pick_state(p^, hard_landing, dashing)
	if new_state != p.state {
		p.state = new_state
		p.anim_time = 0
	} else {
		p.anim_time += dt
	}

	// Footsteps tick out while running on the ground. Resetting the timer whenever
	// the player isn't running means the first step lands promptly on the next run.
	if p.state == .Run {
		p.footstep_timer -= dt
		if p.footstep_timer <= 0 {
			rl.PlaySound(sfx.player_footstep)
			p.footstep_timer = FOOTSTEP_INTERVAL
		}
	} else {
		p.footstep_timer = 0
	}

	player_update_trail(p, dashing, dt)
	player_update_aura(p, dt)
	player_update_aim_and_fire(p, tm, hellbots, weelbots, insects, boss, camera, dt)
}

// Advance dash and invulnerability timers and start a new dash on key press.
// Returns whether the dash burst is active this frame. SHIFT dashes along the
// movement input, or the way we face when there's no input; either way the
// direction is locked for the whole burst.
@(private = "file")
player_update_dash :: proc(p: ^Player, dir, dt: f32) -> bool {
	p.dash_cooldown = max(0, p.dash_cooldown - dt)
	p.invuln_timer = max(0, p.invuln_timer - dt)
	p.dash_timer = max(0, p.dash_timer - dt)

	dash_pressed := input_dash_pressed()
	can_dash := p.dash_timer <= 0 && p.dash_cooldown <= 0 && !player_land_active(p^)
	if dash_pressed && can_dash {
		// dir is analog, so snap to a unit direction for the fixed-speed burst.
		p.dash_dir = dir != 0 ? math.sign(dir) : (p.facing_left ? -1 : 1)
		rl.PlaySound(sfx.player_dash)
		p.dash_timer = DASH_DURATION
		p.dash_cooldown = DASH_COOLDOWN
		p.invuln_timer = DASH_DURATION // i-frames last exactly as long as the dash
		p.afterimage_t = 0 // drop the first echo immediately
		tutorial_notify_dash()
	}

	return p.dash_timer > 0
}

// True while the player is shielded from damage (currently only during a dash).
// There's no damage system yet; this is the hook a future one should check.
player_is_invulnerable :: proc(p: Player) -> bool {
	return p.invuln_timer > 0
}

// True while the dash burst is active -- the window in which a Daring Dash can
// reflect projectiles.
player_is_dashing :: proc(p: Player) -> bool {
	return p.dash_timer > 0
}

// If `b` is an enemy projectile the player can reflect this instant -- they're
// mid-dash, own Daring Dash, and the shot hasn't already been bounced -- send it
// back: reverse its heading, give it a speed boost, and flag it so it now bites
// enemies instead of the player. Returns whether the reflection happened.
player_try_reflect :: proc(p: ^Player, b: ^Bullet) -> bool {
	if b.reflected || !player_is_dashing(p^) || !p.upgrades[.Daring_Dash] {
		return false
	}
	b.vel = -b.vel * REFLECT_SPEED_BOOST
	b.reflected = true
	rl.PlaySound(sfx.player_deflect)
	return true
}

// Resolve every reflected enemy projectile against the enemies themselves. A shot
// bounced back by a Daring Dash deals REFLECT_DAMAGE to the first live enemy it
// overlaps, is consumed on the hit, and sheds Hol on a kill -- so a well-timed
// dodge turns the pack's own fire into a payout. The projectiles still live in
// their owners' arrays (advanced/retired by the enemy update); this only adds the
// enemy-collision pass the enemy update deliberately leaves out.
player_reflected_hits_enemies :: proc(p: ^Player, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss) {
	for &wb in weelbots {
		for &b in wb.bullets {
			reflected_bolt_hits_enemy(p, &b, hellbots, weelbots, insects, boss)
		}
	}
	for &it in insects {
		for &b in it.venom {
			reflected_bolt_hits_enemy(p, &b, hellbots, weelbots, insects, boss)
		}
	}
	if boss_is_engaged(boss) {
		for &b in boss.venom {
			reflected_bolt_hits_enemy(p, &b, hellbots, weelbots, insects, boss)
		}
	}
}

// Test one reflected projectile against every live enemy, damaging (and possibly
// killing, for Hol) the first it strikes and consuming it. A no-op for projectiles
// that aren't live and reflected. Mirrors the player-bullet collision order.
@(private = "file")
reflected_bolt_hits_enemy :: proc(p: ^Player, b: ^Bullet, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss) {
	if !b.alive || !b.reflected {
		return
	}
	if boss_is_engaged(boss) {
		for &bug in boss.bugs {
			if !bug.active {
				continue
			}
			if rl.CheckCollisionPointRec(b.pos, bug.box) {
				if healbug_damage(&bug, REFLECT_DAMAGE) {
					spawn_hol_orbs(p, healbug_center(bug))
				}
				b.alive = false
				return
			}
		}
	}
	if boss_is_engaged(boss) && boss.active && rl.CheckCollisionPointRec(b.pos, boss.box) {
		if boss_damage(boss, REFLECT_DAMAGE) {
			spawn_boss_bounty(p, boss_center(boss^))
		}
		b.alive = false
		return
	}
	for &hb in hellbots {
		if !hb.active || hb.state == .Dead {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, hb.box) {
			if hellbot_damage(&hb, REFLECT_DAMAGE) {
				spawn_hol_orbs(p, hellbot_center(hb))
			}
			b.alive = false
			return
		}
	}
	for &wb in weelbots {
		if !wb.active || wb.state == .Dead {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, wb.box) {
			if weelbot_damage(&wb, REFLECT_DAMAGE) {
				spawn_hol_orbs(p, weelbot_center(wb))
			}
			b.alive = false
			return
		}
	}
	for &it in insects {
		if !it.active {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, it.box) {
			if insect_damage(&it, REFLECT_DAMAGE) {
				spawn_hol_orbs(p, insect_center(it))
			}
			b.alive = false
			return
		}
	}
}

// Drop fading echoes of the sprite at a fixed cadence while dashing, and age
// every live echo toward zero.
@(private = "file")
player_update_trail :: proc(p: ^Player, dashing: bool, dt: f32) {
	if dashing {
		p.afterimage_t -= dt
		if p.afterimage_t <= 0 {
			spawn_afterimage(p)
			p.afterimage_t = AFTERIMAGE_INTERVAL
		}
	}
	for &a in p.afterimages {
		if a.life > 0 {
			a.life -= dt
		}
	}
}

// Capture the current sprite frame as a trail echo, reusing a dead slot or, if
// the pool is full, overwriting the faintest (closest to gone) echo.
@(private = "file")
spawn_afterimage :: proc(p: ^Player) {
	img := Afterimage {
		texture     = p.anims[p.state].texture,
		frame       = player_anim_frame(p^),
		pos         = {p.box.x - HITBOX_OFFSET_X, p.box.y - HITBOX_OFFSET_Y},
		facing_left = p.facing_left,
		life        = AFTERIMAGE_LIFE,
	}
	faintest := 0
	for &a, i in p.afterimages {
		if a.life <= 0 {
			a = img
			return
		}
		if a.life < p.afterimages[faintest].life {
			faintest = i
		}
	}
	p.afterimages[faintest] = img
}

@(private = "file")
player_update_aim_and_fire :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss, camera: rl.Camera2D, dt: f32) {
	p.fire_timer -= dt

	pivot := player_rifle_pivot(p^)
	if aim, strength, ok := input_aim_point(pivot, camera); ok {
		// Which way the aim points horizontally. Near straight up/down the
		// horizontal lean is tiny, so a hair of stick drift (or a cursor sitting
		// almost above the pivot) could flip the whole body back and forth. Only
		// commit to a facing once the aim is clearly off the vertical (outside the
		// FACING_FLIP_TAN cone); inside it, hold the current facing.
		want_left := p.facing_left
		dx := aim.x - pivot.x
		dy := aim.y - pivot.y
		if abs(dx) > abs(dy) * FACING_FLIP_TAN {
			want_left = dx < 0
		}

		// Turn the body to face the aim so the rifle stays in its forward arc and
		// never swings past straight up/down -- to shoot behind you, you turn around.
		// Gamepad: the body tracks the stick continuously, even mid-run (twin-stick).
		// Mouse: only on a fire press while standing, so a resting cursor behind us
		// doesn't spin the sprite.
		if want_left != p.facing_left {
			if input.device == .Gamepad {
				p.facing_left = want_left
			} else if p.on_ground && p.vel.x == 0 && input_fire_pressed() {
				p.facing_left = want_left
			}
		}

		// Capture the aim as a vertical tilt off forward (+ = up), clamped to the
		// arc. Storing it relative to forward -- not as an absolute angle -- is what
		// lets the gun mirror cleanly when we turn around (see below).
		forward: f32 = p.facing_left ? 180 : 0
		desired := math.to_degrees(math.atan2(aim.y - pivot.y, aim.x - pivot.x))
		delta := clamp(angle_norm(desired - forward), -AIM_LIMIT, AIM_LIMIT)
		target_vert := p.facing_left ? delta : -delta
		// Ease toward the stick on a pad (jitter filter), faster the harder the
		// stick is pushed; track the cursor exactly on mouse. aim_vert is stored
		// relative to forward, so it stays continuous across a facing flip and the
		// lerp never has to cross the 180deg seam.
		if input.device == .Gamepad {
			rate := math.lerp(f32(AIM_SMOOTH_SOFT), AIM_SMOOTH_RATE, strength)
			p.aim_vert = math.lerp(p.aim_vert, target_vert, min(rate * dt, 1))
		} else {
			p.aim_vert = target_vert
		}
	} else if input.device == .Gamepad {
		// Right stick released: instead of freezing the reticle wherever it last
		// pointed, ease it to the nearest cardinal. The body's facing already fixes
		// left vs. right, so only the vertical tilt is chosen -- forward (level),
		// straight up, or straight down, split at the 45deg midpoints between them.
		rest_vert: f32 = 0 // level along the current facing
		if p.aim_vert > 45 {
			rest_vert = 90 // straight up
		} else if p.aim_vert < -45 {
			rest_vert = -90 // straight down
		}
		p.aim_vert = math.lerp(p.aim_vert, rest_vert, min(AIM_SMOOTH_RATE * dt, 1))
	}

	// Re-derive the absolute aim angle from the held tilt and the *current* facing
	// every frame, even with no fresh aim input. So running the other way (which
	// flips facing via movement) mirrors the rifle into the new forward arc instead
	// of leaving it pinned backwards and drawing upside down.
	forward := p.facing_left ? f32(180) : 0
	p.aim_angle = forward + (p.facing_left ? p.aim_vert : -p.aim_vert)

	// An enemy inside the swing's reach swaps the trigger from rifle to knife:
	// land any pending slashes of the running swing, then start a fresh one if
	// fire is held with a target still at point-blank.
	player_update_melee(p, hellbots, weelbots, insects, boss)
	melee := player_melee_active(p^)
	if !melee && !player_is_dashing(p^) && input_fire_down() && player_melee_target_near(p^, hellbots, weelbots, insects, boss) {
		p.state = .Melee
		p.anim_time = 0
		p.melee_hits = 0
		p.sniper_charge = 0 // the knife dumps any banked beam charge
		rl.PlaySound(sfx.player_melee)
		melee = true
	}

	// Shooting works anywhere -- standing, jumping, or falling. With the Sniper
	// upgrade the trigger charges a piercing beam instead of autofiring. A melee
	// swing owns the trigger for its duration.
	if melee {
		// The knife owns the trigger, but a fired beam keeps fading and any
		// charge motes already in flight keep falling in.
		p.beam_timer = max(0, p.beam_timer - dt)
		player_age_sniper_motes(p, dt)
	} else if p.upgrades[.Sniper] {
		player_update_sniper(p, tm, hellbots, weelbots, insects, boss, dt)
	} else if input_fire_down() && p.fire_timer <= 0 {
		player_fire(p)
		rl.PlaySound(sfx.player_fire)
		p.fire_timer = FIRE_COOLDOWN
		tutorial_notify_fire()
	}

	// The special fires on press from a limited stock, in air or on ground. An
	// upgrade can swap the lobbed fireball for a different payload: the Poison
	// Cocktail's venom bottle, or the Flashbang's on-the-spot flash grenade.
	if input_special_pressed() && p.fireballs_left > 0 {
		switch {
		case p.upgrades[.Poison_Cocktail]:
			player_fire_venom_bottle(p)
			rl.PlaySound(sfx.player_poison)
		case p.upgrades[.Flashbang]:
			player_throw_flashbang(p, hellbots, weelbots, insects, camera)
			rl.PlaySound(sfx.player_flash)
		case:
			player_fire_fireball(p)
			rl.PlaySound(sfx.player_special)
		}
		p.fireballs_left -= 1
		tutorial_notify_special()
	}

	// Fade the flashbang's white screen-flash (drawn by the HUD layer in game.odin).
	p.flashbang_t = max(0, p.flashbang_t - dt)

	player_update_bullets(p, tm, hellbots, weelbots, insects, boss, camera, dt)
	player_update_fireballs(p, tm, hellbots, weelbots, insects, boss, dt)
	player_tick_enemy_poison(p, hellbots, weelbots, insects, boss, dt)
	player_update_hol_orbs(p, dt)
}

// The swing's strike zone, anchored between the player's feet: from just behind
// the feet-center out to MELEE_REACH in front, covering the collision box's full
// height. Doubles as the proximity test that swaps the trigger from rifle to
// knife, so a swing only starts when it would connect.
@(private = "file")
player_melee_box :: proc(p: Player) -> rl.Rectangle {
	center := p.box.x + p.box.width / 2
	x := p.facing_left ? center - MELEE_REACH : center - MELEE_BACK
	return {x, p.box.y, MELEE_BACK + MELEE_REACH, p.box.height}
}

// Whether any live enemy is inside the swing's reach -- the "very near" test
// that auto-swaps the trigger to the knife.
@(private = "file")
player_melee_target_near :: proc(p: Player, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss) -> bool {
	box := player_melee_box(p)
	for hb in hellbots {
		if hb.active && hb.state != .Dead && rl.CheckCollisionRecs(box, hb.box) {
			return true
		}
	}
	for wb in weelbots {
		if wb.active && wb.state != .Dead && rl.CheckCollisionRecs(box, wb.box) {
			return true
		}
	}
	for it in insects {
		if it.active && rl.CheckCollisionRecs(box, it.box) {
			return true
		}
	}
	if boss_is_engaged(boss) {
		for bug in boss.bugs {
			if bug.active && rl.CheckCollisionRecs(box, bug.box) {
				return true
			}
		}
		if boss.active && rl.CheckCollisionRecs(box, boss.box) {
			return true
		}
	}
	return false
}

// Land the swing's pending slashes as the animation crosses their frames. The
// loop (rather than an if) keeps a slow frame from skipping a slash outright.
@(private = "file")
player_update_melee :: proc(p: ^Player, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss) {
	if p.state != .Melee {
		return
	}
	frame := player_anim_frame(p^)
	for p.melee_hits < MELEE_HITS {
		next := p.melee_hits == 0 ? MELEE_HIT_FRAME_1 : MELEE_HIT_FRAME_2
		if frame < next {
			break
		}
		player_melee_strike(p, hellbots, weelbots, insects, boss)
		p.melee_hits += 1
	}
}

// One connecting slash: bite every live enemy inside the strike zone (a cleave,
// unlike a bullet's single target -- the swing is the surrounded-player answer),
// spraying sparks at each wound and shedding Hol on kills.
@(private = "file")
player_melee_strike :: proc(p: ^Player, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss) {
	box := player_melee_box(p^)
	swing := rl.Vector2{p.facing_left ? -1 : 1, 0}
	for &hb in hellbots {
		if !hb.active || hb.state == .Dead || !rl.CheckCollisionRecs(box, hb.box) {
			continue
		}
		if hellbot_damage(&hb, MELEE_DAMAGE) {
			spawn_hol_orbs(p, hellbot_center(hb))
		}
		spawn_impact_sparks(p, hellbot_center(hb), swing)
	}
	for &wb in weelbots {
		if !wb.active || wb.state == .Dead || !rl.CheckCollisionRecs(box, wb.box) {
			continue
		}
		if weelbot_damage(&wb, MELEE_DAMAGE) {
			spawn_hol_orbs(p, weelbot_center(wb))
		}
		spawn_impact_sparks(p, weelbot_center(wb), swing)
	}
	for &it in insects {
		if !it.active || !rl.CheckCollisionRecs(box, it.box) {
			continue
		}
		if insect_damage(&it, MELEE_DAMAGE) {
			spawn_hol_orbs(p, insect_center(it))
		}
		spawn_impact_sparks(p, insect_center(it), swing)
	}
	if boss_is_engaged(boss) {
		for &bug in boss.bugs {
			if !bug.active || !rl.CheckCollisionRecs(box, bug.box) {
				continue
			}
			if healbug_damage(&bug, MELEE_DAMAGE) {
				spawn_hol_orbs(p, healbug_center(bug))
			}
			spawn_impact_sparks(p, healbug_center(bug), swing)
		}
		if boss.active && rl.CheckCollisionRecs(box, boss.box) {
			if boss_damage(boss, MELEE_DAMAGE) {
				spawn_boss_bounty(p, boss_center(boss^))
			}
			spawn_impact_sparks(p, player_center(p^) + swing * MELEE_REACH * 0.7, swing)
		}
	}
}

// Launch a fireball from the muzzle along the current aim, reusing the first free
// slot in the pool. (The real cap on output is the player's charge stock.)
@(private = "file")
player_fire_fireball :: proc(p: ^Player) {
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	muzzle := player_rifle_pivot(p^) + dir * RIFLE_BARREL_LEN
	for &f in p.fireballs {
		if !f.alive {
			f = {pos = muzzle, vel = dir * FIREBALL_SPEED, alive = true}
			return
		}
	}
}

// Lob a venom bottle from the muzzle along the aim, reusing the special pool with
// the `poison` flag set so it shatters (rather than bursts into flame) and salts a
// surviving target with a poison DOT. (Same flight as the fireball; only the
// payload differs -- see player_update_fireballs and draw_venom_bottle.)
@(private = "file")
player_fire_venom_bottle :: proc(p: ^Player) {
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	muzzle := player_rifle_pivot(p^) + dir * RIFLE_BARREL_LEN
	for &f in p.fireballs {
		if !f.alive {
			f = {pos = muzzle, vel = dir * FIREBALL_SPEED, alive = true, poison = true}
			return
		}
	}
}

// Detonate a flash grenade on the spot: kick off the white screen-flash and stun
// every live enemy currently on screen ("in sight") for FLASHBANG_STUN seconds.
// Visibility is the camera view -- the same test the bots use to gate their own
// aggro -- so anything the player can see is dazed. Hellbots also have their flame
// cone cut so a frozen bot stops burning. Flames, bolts, and globs already in the
// air keep going; this only freezes the enemies themselves.
@(private = "file")
player_throw_flashbang :: proc(p: ^Player, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, cam: rl.Camera2D) {
	p.flashbang_t = FLASHBANG_FLASH_TIME
	view := camera_view_bounds(cam)
	for &hb in hellbots {
		if hb.active && hb.state != .Dead && rl.CheckCollisionRecs(hb.box, view) {
			hb.stun = FLASHBANG_STUN
			hb.attack_timer = 0 // cut any active flame cone
		}
	}
	for &wb in weelbots {
		if wb.active && wb.state != .Dead && rl.CheckCollisionRecs(wb.box, view) {
			wb.stun = FLASHBANG_STUN
		}
	}
	for &it in insects {
		if it.active && rl.CheckCollisionRecs(it.box, view) {
			it.stun = FLASHBANG_STUN
		}
	}
}

// Advance every live fireball. Along the way it snuffs out any enemy projectile it
// overlaps (without spending itself), and it bursts -- dealing FIREBALL_DAMAGE --
// on the first enemy it strikes or the first solid tile, also expiring off-map.
@(private = "file")
player_update_fireballs :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss, dt: f32) {
	map_w := tilemap_pixel_width(tm)
	map_h := tilemap_pixel_height(tm)
	for &f in p.fireballs {
		if !f.alive {
			continue
		}
		f.anim_time += dt
		f.pos += f.vel * dt
		box := rl.Rectangle{f.pos.x - FIREBALL_HALF, f.pos.y - FIREBALL_HALF, FIREBALL_SIZE, FIREBALL_SIZE}

		// Cancel enemy fire caught in the special's footprint; it lives on.
		fireball_cancel_projectiles(box, weelbots, insects, boss)

		// Detonate on the first enemy hit, throwing the burst at the impact. A venom
		// bottle hits softer but leaves a poison DOT on a target that survives.
		damage := f.poison ? POISON_IMPACT_DAMAGE : FIREBALL_DAMAGE
		if fireball_hits_enemy(p, box, f.poison, damage, hellbots, weelbots, insects, boss) {
			fireball_burst(p, f)
			f.alive = false
			continue
		}

		tx := tile_floor(f.pos.x, f32(tm.tile_w))
		ty := tile_floor(f.pos.y, f32(tm.tile_h))
		if tilemap_is_solid(tm, tx, ty) {
			fireball_burst(p, f)
			f.alive = false
		} else if f.pos.x < -FIREBALL_SIZE ||
		   f.pos.y < -FIREBALL_SIZE ||
		   f.pos.x > map_w + FIREBALL_SIZE ||
		   f.pos.y > map_h + FIREBALL_SIZE {
			f.alive = false // left the world quietly; no burst off-map
		}
	}
	player_update_fire_particles(p, dt)
	player_update_venom_particles(p, dt)
}

// Burst a special at its position: fiery embers for a fireball, a green liquid
// splash for a venom bottle.
@(private = "file")
fireball_burst :: proc(p: ^Player, f: Fireball) {
	if f.poison {
		spawn_venom_burst(p, f.pos, VENOM_BURST_COUNT)
	} else {
		spawn_fire_burst(p, f.pos)
	}
}

// Throw a ring of fiery embers out from a detonation point, each at a random
// angle, speed, and lifetime so the burst looks chaotic rather than uniform.
@(private = "file")
spawn_fire_burst :: proc(p: ^Player, at: rl.Vector2) {
	spawned := 0
	for &s in p.fire_particles {
		if s.life > 0 {
			continue
		}
		ang := math.to_radians(f32(rl.GetRandomValue(0, 359)))
		spd := FIRE_PARTICLE_SPEED * f32(rl.GetRandomValue(30, 100)) / 100
		s = {
			pos  = at,
			vel  = {math.cos(ang), math.sin(ang)} * spd,
			life = FIRE_PARTICLE_LIFE * f32(rl.GetRandomValue(60, 100)) / 100,
		}
		spawned += 1
		if spawned >= FIRE_BURST_COUNT {
			break
		}
	}
}

// Age every live ember: drag bleeds its speed, gravity arcs it down, and its life
// counts toward zero (which both retires it and drives its fade/shrink in draw).
@(private = "file")
player_update_fire_particles :: proc(p: ^Player, dt: f32) {
	for &s in p.fire_particles {
		if s.life <= 0 {
			continue
		}
		s.life -= dt
		s.vel *= 1 - min(FIRE_PARTICLE_DRAG * dt, 1)
		s.vel.y += FIRE_PARTICLE_GRAVITY * dt
		s.pos += s.vel * dt
	}
}

// Fling `count` green droplets out from a venom shatter, each at a random angle,
// speed, and lifetime so the splash looks chaotic rather than uniform.
@(private = "file")
spawn_venom_burst :: proc(p: ^Player, at: rl.Vector2, count: int) {
	spawned := 0
	for &s in p.venom_particles {
		if s.life > 0 {
			continue
		}
		ang := math.to_radians(f32(rl.GetRandomValue(0, 359)))
		spd := VENOM_PARTICLE_SPEED * f32(rl.GetRandomValue(30, 100)) / 100
		s = {
			pos  = at,
			vel  = {math.cos(ang), math.sin(ang)} * spd,
			life = VENOM_PARTICLE_LIFE * f32(rl.GetRandomValue(60, 100)) / 100,
		}
		spawned += 1
		if spawned >= count {
			break
		}
	}
}

// Age every live venom droplet: drag bleeds its speed, gravity pulls it down, and
// its life counts toward zero (which retires it and drives its fade/shrink in draw).
@(private = "file")
player_update_venom_particles :: proc(p: ^Player, dt: f32) {
	for &s in p.venom_particles {
		if s.life <= 0 {
			continue
		}
		s.life -= dt
		s.vel *= 1 - min(VENOM_PARTICLE_DRAG * dt, 1)
		s.vel.y += VENOM_PARTICLE_GRAVITY * dt
		s.pos += s.vel * dt
	}
}

// Tick the poison DOT on every enemy salted by a venom bottle: bleed a bite of
// damage at a steady interval (shedding a few drip particles each tick), award Hol
// if a tick lands the kill, and stop once the duration runs out or the enemy dies.
@(private = "file")
player_tick_enemy_poison :: proc(p: ^Player, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss, dt: f32) {
	for &hb in hellbots {
		if hb.poison_timer <= 0 {
			continue
		}
		if !hb.active || hb.state == .Dead {
			hb.poison_timer = 0
			continue
		}
		hb.poison_timer = max(0, hb.poison_timer - dt)
		hb.poison_tick -= dt
		if hb.poison_tick <= 0 {
			hb.poison_tick += POISON_DOT_INTERVAL
			if hellbot_damage(&hb, POISON_DOT_DAMAGE) {
				spawn_hol_orbs(p, hellbot_center(hb))
			}
			spawn_venom_burst(p, hellbot_center(hb), VENOM_TICK_DRIP_COUNT)
		}
	}
	for &wb in weelbots {
		if wb.poison_timer <= 0 {
			continue
		}
		if !wb.active || wb.state == .Dead {
			wb.poison_timer = 0
			continue
		}
		wb.poison_timer = max(0, wb.poison_timer - dt)
		wb.poison_tick -= dt
		if wb.poison_tick <= 0 {
			wb.poison_tick += POISON_DOT_INTERVAL
			if weelbot_damage(&wb, POISON_DOT_DAMAGE) {
				spawn_hol_orbs(p, weelbot_center(wb))
			}
			spawn_venom_burst(p, weelbot_center(wb), VENOM_TICK_DRIP_COUNT)
		}
	}
	for &it in insects {
		if it.poison_timer <= 0 {
			continue
		}
		if !it.active {
			it.poison_timer = 0
			continue
		}
		it.poison_timer = max(0, it.poison_timer - dt)
		it.poison_tick -= dt
		if it.poison_tick <= 0 {
			it.poison_tick += POISON_DOT_INTERVAL
			if insect_damage(&it, POISON_DOT_DAMAGE) {
				spawn_hol_orbs(p, insect_center(it))
			}
			spawn_venom_burst(p, insect_center(it), VENOM_TICK_DRIP_COUNT)
		}
	}
	for &bug in boss.bugs {
		if bug.poison_timer <= 0 {
			continue
		}
		if !bug.active {
			bug.poison_timer = 0
			continue
		}
		bug.poison_timer = max(0, bug.poison_timer - dt)
		bug.poison_tick -= dt
		if bug.poison_tick <= 0 {
			bug.poison_tick += POISON_DOT_INTERVAL
			if healbug_damage(&bug, POISON_DOT_DAMAGE) {
				spawn_hol_orbs(p, healbug_center(bug))
			}
			spawn_venom_burst(p, healbug_center(bug), VENOM_TICK_DRIP_COUNT)
		}
	}
	if boss.poison_timer > 0 {
		if !boss_is_engaged(boss) || !boss.active {
			boss.poison_timer = 0
		} else {
			boss.poison_timer = max(0, boss.poison_timer - dt)
			boss.poison_tick -= dt
			if boss.poison_tick <= 0 {
				boss.poison_tick += POISON_DOT_INTERVAL
				if boss_damage(boss, POISON_DOT_DAMAGE) {
					spawn_boss_bounty(p, boss_center(boss^))
				}
				spawn_venom_burst(p, boss_center(boss^), VENOM_TICK_DRIP_COUNT)
			}
		}
	}
}

// Shed a small burst of Hol motes at a kill site -- one per Hol the kill is
// worth. Each pops off in a random direction; the homing in player_update_hol_orbs
// then reels them into the player. Excess spawns (pool full) are simply dropped.
// Counts as one enemy kill on the run tally; the boss bounty pops orbs directly via
// pop_hol_orbs so it tallies as a single kill rather than one per burst.
@(private = "file")
spawn_hol_orbs :: proc(p: ^Player, at: rl.Vector2) {
	g.enemies_killed += 1
	pop_hol_orbs(p, at)
}

@(private = "file")
pop_hol_orbs :: proc(p: ^Player, at: rl.Vector2) {
	spawned := 0
	for &o in p.hol_orbs {
		if o.active {
			continue
		}
		ang := math.to_radians(f32(rl.GetRandomValue(0, 359)))
		spd := HOL_ORB_POP_SPEED * f32(rl.GetRandomValue(40, 100)) / 100
		o = {
			pos    = at,
			vel    = {math.cos(ang), math.sin(ang)} * spd,
			active = true,
		}
		spawned += 1
		if spawned >= HOL_PER_KILL {
			break
		}
	}
}

// A boss is worth a heap of Hol: shed several kills' worth of motes at once. Tallies
// as a single kill and flags the defeat that arms the victory screen.
BOSS_BOUNTY_KILLS :: 8
spawn_boss_bounty :: proc(p: ^Player, at: rl.Vector2) {
	g.enemies_killed += 1
	g.boss_defeated = true
	for _ in 0 ..< BOSS_BOUNTY_KILLS {
		pop_hol_orbs(p, at)
	}
}

// Reel every live Hol mote toward the player: drag bleeds the initial pop while a
// steady acceleration pulls it inward (capped at a terminal speed), so motes arc
// out then home in. A mote that reaches the player is banked (+1 Hol) and freed.
@(private = "file")
player_update_hol_orbs :: proc(p: ^Player, dt: f32) {
	center := player_center(p^)
	for &o in p.hol_orbs {
		if !o.active {
			continue
		}
		dx := center.x - o.pos.x
		dy := center.y - o.pos.y
		dist := math.sqrt(dx * dx + dy * dy)
		if dist <= HOL_ORB_COLLECT_DIST {
			o.active = false
			p.hol += 1
			continue
		}
		o.vel *= 1 - min(HOL_ORB_DRAG * dt, 1)
		o.vel += rl.Vector2{dx, dy} / dist * HOL_ORB_ACCEL * dt
		spd := math.sqrt(o.vel.x * o.vel.x + o.vel.y * o.vel.y)
		if spd > HOL_ORB_MAX_SPEED {
			o.vel *= HOL_ORB_MAX_SPEED / spd
		}
		o.pos += o.vel * dt
	}
}

// Snuff out every enemy projectile (weelbot bolts, insect venom) overlapping the
// fireball's box. The fireball passes through unharmed; the projectiles just die.
@(private = "file")
fireball_cancel_projectiles :: proc(box: rl.Rectangle, weelbots: []Weelbot, insects: []Insect, boss: ^Boss) {
	for &wb in weelbots {
		for &b in wb.bullets {
			if b.alive && rl.CheckCollisionPointRec(b.pos, box) {
				b.alive = false
			}
		}
	}
	for &it in insects {
		for &b in it.venom {
			if b.alive && rl.CheckCollisionPointRec(b.pos, box) {
				b.alive = false
			}
		}
	}
	if boss_is_engaged(boss) {
		for &b in boss.venom {
			if b.alive && !b.reflected && rl.CheckCollisionPointRec(b.pos, box) {
				b.alive = false
			}
		}
	}
}

// Damage the first live enemy the special overlaps, returning whether it hit (so
// the caller can burst it). Mirrors the bullet/enemy collision order. A venom bottle
// (`poison`) salts a target that survives the impact with the poison DOT.
@(private = "file")
fireball_hits_enemy :: proc(p: ^Player, box: rl.Rectangle, poison: bool, damage: int, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss) -> bool {
	for &hb in hellbots {
		if !hb.active || hb.state == .Dead {
			continue
		}
		if rl.CheckCollisionRecs(box, hb.box) {
			if hellbot_damage(&hb, damage) {
				spawn_hol_orbs(p, hellbot_center(hb))
			} else if poison {
				hb.poison_timer = POISON_DOT_DURATION
				hb.poison_tick = POISON_DOT_INTERVAL
			}
			return true
		}
	}
	for &wb in weelbots {
		if !wb.active || wb.state == .Dead {
			continue
		}
		if rl.CheckCollisionRecs(box, wb.box) {
			if weelbot_damage(&wb, damage) {
				spawn_hol_orbs(p, weelbot_center(wb))
			} else if poison {
				wb.poison_timer = POISON_DOT_DURATION
				wb.poison_tick = POISON_DOT_INTERVAL
			}
			return true
		}
	}
	for &it in insects {
		if !it.active {
			continue
		}
		if rl.CheckCollisionRecs(box, it.box) {
			if insect_damage(&it, damage) {
				spawn_hol_orbs(p, insect_center(it))
			} else if poison {
				it.poison_timer = POISON_DOT_DURATION
				it.poison_tick = POISON_DOT_INTERVAL
			}
			return true
		}
	}
	if boss_is_engaged(boss) {
		for &bug in boss.bugs {
			if !bug.active {
				continue
			}
			if rl.CheckCollisionRecs(box, bug.box) {
				if healbug_damage(&bug, damage) {
					spawn_hol_orbs(p, healbug_center(bug))
				} else if poison {
					bug.poison_timer = POISON_DOT_DURATION
					bug.poison_tick = POISON_DOT_INTERVAL
				}
				return true
			}
		}
	}
	if boss_is_engaged(boss) && boss.active && rl.CheckCollisionRecs(box, boss.box) {
		if boss_damage(boss, damage) {
			spawn_boss_bounty(p, boss_center(boss^))
		} else if poison {
			boss.poison_timer = POISON_DOT_DURATION
			boss.poison_tick = POISON_DOT_INTERVAL
		}
		return true
	}
	return false
}

// World-space rifle pivot: the gun's centerline at the player's hands. During the
// landing crouch the pivot dips so the gun rides down with the compressed sprite.
@(private = "file")
player_rifle_pivot :: proc(p: Player) -> rl.Vector2 {
	return {
		p.box.x - HITBOX_OFFSET_X + RIFLE_PIVOT_X,
		p.box.y - HITBOX_OFFSET_Y + RIFLE_PIVOT_Y + player_rifle_land_drop(p),
	}
}

// Downward rifle offset over the landing animation: a single ease-in/out dip
// (sine bump) that mirrors the body compressing on impact and springing back.
@(private = "file")
player_rifle_land_drop :: proc(p: Player) -> f32 {
	if !player_land_active(p) {
		return 0
	}
	land := p.anims[.Land]
	t := p.anim_time / (f32(land.frames) / land.fps) // 0..1 across the anim
	return RIFLE_LAND_DROP * math.sin(t * math.PI)
}

@(private = "file")
player_fire :: proc(p: ^Player) {
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	muzzle := player_rifle_pivot(p^) + dir * RIFLE_BARREL_LEN
	p.gun_recoil = 1 // full kick this shot; decays over the next frames
	bounces := p.upgrades[.Bounce_Around] ? BOUNCE_MAX : 0
	for &b in p.bullets {
		if !b.alive {
			b = {pos = muzzle, vel = dir * BULLET_SPEED, alive = true, bounces_left = bounces}
			return
		}
	}
}

// World-space muzzle tip: the rifle pivot pushed out along the current aim.
@(private = "file")
player_muzzle :: proc(p: Player) -> rl.Vector2 {
	rad := math.to_radians(p.aim_angle)
	return player_rifle_pivot(p) + rl.Vector2{math.cos(rad), math.sin(rad)} * RIFLE_BARREL_LEN
}

// Drive the Sniper upgrade's charge-and-release loop. Holding fire builds the
// charge (banked at full until let go), sheds motes into the muzzle, and keeps
// the tracer clipped to the first wall. Only releasing fires -- and only if the
// charge is full; an early release just dumps what was banked.
@(private = "file")
player_update_sniper :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss, dt: f32) {
	p.beam_timer = max(0, p.beam_timer - dt)

	if input_fire_down() {
		p.sniper_charge = min(p.sniper_charge + dt, SNIPER_CHARGE_TIME)
		player_spawn_charge_motes(p, dt)
		p.tracer_to = beam_march_walls(p^, tm)
	} else {
		if p.sniper_charge >= SNIPER_CHARGE_TIME {
			player_fire_sniper_beam(p, tm, hellbots, weelbots, insects, boss)
		}
		p.sniper_charge = 0
	}

	player_age_sniper_motes(p, dt)
}

@(private = "file")
player_age_sniper_motes :: proc(p: ^Player, dt: f32) {
	for &s in p.sniper_particles {
		if s.life <= 0 {
			continue
		}
		s.life -= dt
		s.pos += s.vel * dt
	}
}

// Shed charge motes at a steady cadence while the beam is charging: each spawns
// on a ring around the muzzle and flies straight inward, its life timed to die
// on arrival, so the effect reads as energy being drawn into the barrel.
@(private = "file")
player_spawn_charge_motes :: proc(p: ^Player, dt: f32) {
	p.sniper_mote_t -= dt
	if p.sniper_mote_t > 0 {
		return
	}
	p.sniper_mote_t = SNIPER_PARTICLE_INTERVAL
	muzzle := player_muzzle(p^)
	for &s in p.sniper_particles {
		if s.life > 0 {
			continue
		}
		ang := math.to_radians(f32(rl.GetRandomValue(0, 359)))
		r := SNIPER_PARTICLE_RADIUS * f32(rl.GetRandomValue(60, 100)) / 100
		inward := rl.Vector2{math.cos(ang), math.sin(ang)}
		s = {
			pos  = muzzle + inward * r,
			vel  = -inward * SNIPER_PARTICLE_SPEED,
			life = r / SNIPER_PARTICLE_SPEED,
		}
		return
	}
}

// Where a beam fired right now would end, considering walls only: the aim line
// marched out to the first solid tile or its max range. Keeps the charge tracer
// from shining through walls.
@(private = "file")
beam_march_walls :: proc(p: Player, tm: Tilemap) -> rl.Vector2 {
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	pos := player_muzzle(p)
	for _ in 0 ..< SNIPER_BEAM_STEPS {
		pos += dir * SNIPER_BEAM_STEP
		if tilemap_is_solid(tm, tile_floor(pos.x, f32(tm.tile_w)), tile_floor(pos.y, f32(tm.tile_h))) {
			break
		}
	}
	return pos
}

// Register enemy `e` on the beam's been-hit list, reporting whether it was
// already there -- so a fat hitbox spanning several march steps is bitten once.
@(private = "file")
beam_struck :: proc(hit: ^[SNIPER_MAX_HITS]rawptr, n: ^int, e: rawptr) -> bool {
	for i in 0 ..< n^ {
		if hit[i] == e {
			return true
		}
	}
	if n^ < SNIPER_MAX_HITS {
		hit[n^] = e
		n^ += 1
	}
	return false
}

// Damage one sniper-beam hit deals, honoring the same Mission Critical crit
// roll as the rifle (rolled per enemy pierced).
@(private = "file")
sniper_damage :: proc(p: ^Player, at: rl.Vector2) -> int {
	if p.upgrades[.Mission_Critical] && rl.GetRandomValue(1, 100) <= CRIT_CHANCE {
		spawn_crit_label(p, at)
		return SNIPER_DAMAGE * CRIT_MULTIPLIER
	}
	return SNIPER_DAMAGE
}

// Loose the sniper beam: an instant ray from the muzzle along the aim, marched
// in small steps so hits resolve in distance order. Every enemy crossed is
// bitten once (with impact sparks at the wound); healbugs are checked before
// the boss so a bug hovering over her silhouette is still culled. The boss is
// the one thing the beam cannot pierce; a solid tile also stops it.
@(private = "file")
player_fire_sniper_beam :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss) {
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	muzzle := player_muzzle(p^)

	p.gun_recoil = 1
	rl.PlaySound(sfx.player_fire)
	screen_shake(SNIPER_SHAKE_MAG, SNIPER_SHAKE_DUR)
	tutorial_notify_fire()

	hit: [SNIPER_MAX_HITS]rawptr
	hit_n := 0
	pos := muzzle
	for _ in 0 ..< SNIPER_BEAM_STEPS {
		pos += dir * SNIPER_BEAM_STEP
		if tilemap_is_solid(tm, tile_floor(pos.x, f32(tm.tile_w)), tile_floor(pos.y, f32(tm.tile_h))) {
			spawn_impact_sparks(p, pos, dir)
			break
		}
		for &hb in hellbots {
			if !hb.active || hb.state == .Dead || !rl.CheckCollisionPointRec(pos, hb.box) {
				continue
			}
			if beam_struck(&hit, &hit_n, rawptr(&hb)) {
				continue
			}
			dmg := status_quo_damage(p, sniper_damage(p, pos), hb.stun > 0 || hb.poison_timer > 0)
			if hellbot_damage(&hb, dmg) {
				spawn_hol_orbs(p, hellbot_center(hb))
			}
			spawn_impact_sparks(p, pos, dir)
		}
		for &wb in weelbots {
			if !wb.active || wb.state == .Dead || !rl.CheckCollisionPointRec(pos, wb.box) {
				continue
			}
			if beam_struck(&hit, &hit_n, rawptr(&wb)) {
				continue
			}
			dmg := status_quo_damage(p, sniper_damage(p, pos), wb.stun > 0 || wb.poison_timer > 0)
			if weelbot_damage(&wb, dmg) {
				spawn_hol_orbs(p, weelbot_center(wb))
			}
			spawn_impact_sparks(p, pos, dir)
		}
		for &it in insects {
			if !it.active || !rl.CheckCollisionPointRec(pos, it.box) {
				continue
			}
			if beam_struck(&hit, &hit_n, rawptr(&it)) {
				continue
			}
			dmg := status_quo_damage(p, sniper_damage(p, pos), it.stun > 0 || it.poison_timer > 0)
			if insect_damage(&it, dmg) {
				spawn_hol_orbs(p, insect_center(it))
			}
			spawn_impact_sparks(p, pos, dir)
		}
		if boss_is_engaged(boss) {
			for &bug in boss.bugs {
				if !bug.active || !rl.CheckCollisionPointRec(pos, bug.box) {
					continue
				}
				if beam_struck(&hit, &hit_n, rawptr(&bug)) {
					continue
				}
				dmg := status_quo_damage(p, sniper_damage(p, pos), bug.poison_timer > 0)
				if healbug_damage(&bug, dmg) {
					spawn_hol_orbs(p, healbug_center(bug))
				}
				spawn_impact_sparks(p, pos, dir)
			}
		}
		if boss_is_engaged(boss) && boss.active && rl.CheckCollisionPointRec(pos, boss.box) {
			dmg := status_quo_damage(p, sniper_damage(p, pos), boss.poison_timer > 0)
			if boss_damage(boss, dmg) {
				spawn_boss_bounty(p, boss_center(boss^))
			}
			spawn_impact_sparks(p, pos, dir)
			break
		}
	}

	p.beam_from = muzzle
	p.beam_to = pos
	p.beam_timer = SNIPER_BEAM_LIFE
}

// Nearest live enemy whose box overlaps the viewport, measured from `from` and
// skipping `exclude` (the enemy a ricochet just struck). Returns its center and
// whether anything qualified -- the target for a Bounce Around ricochet.
@(private = "file")
nearest_enemy_in_view :: proc(from: rl.Vector2, view: rl.Rectangle, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss, exclude: rawptr) -> (rl.Vector2, bool) {
	best: rl.Vector2
	best_d := max(f32)
	found := false
	consider :: proc(from, c: rl.Vector2, best: ^rl.Vector2, best_d: ^f32, found: ^bool) {
		d := (c.x - from.x) * (c.x - from.x) + (c.y - from.y) * (c.y - from.y)
		if d < best_d^ {
			best_d^ = d
			best^ = c
			found^ = true
		}
	}
	for &hb in hellbots {
		if !hb.active || hb.state == .Dead || rawptr(&hb) == exclude || !rl.CheckCollisionRecs(hb.box, view) {
			continue
		}
		consider(from, hellbot_center(hb), &best, &best_d, &found)
	}
	for &wb in weelbots {
		if !wb.active || wb.state == .Dead || rawptr(&wb) == exclude || !rl.CheckCollisionRecs(wb.box, view) {
			continue
		}
		consider(from, weelbot_center(wb), &best, &best_d, &found)
	}
	for &it in insects {
		if !it.active || rawptr(&it) == exclude || !rl.CheckCollisionRecs(it.box, view) {
			continue
		}
		consider(from, insect_center(it), &best, &best_d, &found)
	}
	if boss_is_engaged(boss) {
		for &bug in boss.bugs {
			if !bug.active || rawptr(&bug) == exclude || !rl.CheckCollisionRecs(bug.box, view) {
				continue
			}
			consider(from, healbug_center(bug), &best, &best_d, &found)
		}
	}
	if boss_is_engaged(boss) && boss.active && rawptr(boss) != exclude && rl.CheckCollisionRecs(boss.box, view) {
		consider(from, boss_center(boss^), &best, &best_d, &found)
	}
	return best, found
}

@(private = "file")
player_update_bullets :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, boss: ^Boss, camera: rl.Camera2D, dt: f32) {
	map_w := tilemap_pixel_width(tm)
	map_h := tilemap_pixel_height(tm)
	for &b in p.bullets {
		if !b.alive {
			continue
		}
		b.pos += b.vel * dt
		hit: rawptr
		if bullet_hits_hellbot(p, &b, hellbots, &hit) || bullet_hits_weelbot(p, &b, weelbots, &hit) || bullet_hits_insect(p, &b, insects, &hit) || bullet_hits_healbug(p, &b, boss, &hit) || bullet_hits_boss(p, &b, boss, &hit) {
			spawn_impact_sparks(p, b.pos, b.vel)
			// Bounce Around: redirect what's left of the shot at the nearest other
			// enemy still on screen, instead of letting it die on this hit.
			if b.bounces_left > 0 {
				if target, ok := nearest_enemy_in_view(b.pos, camera_view_bounds(camera), hellbots, weelbots, insects, boss, hit); ok {
					dir := target - b.pos
					if d := math.sqrt(dir.x * dir.x + dir.y * dir.y); d > 0 {
						b.vel = dir / d * BULLET_SPEED
						b.bounces_left -= 1
						b.last_hit = hit // don't let the ricochet immediately re-strike this one
						continue
					}
				}
			}
			b.alive = false
			continue
		}
		tx := tile_floor(b.pos.x, f32(tm.tile_w))
		ty := tile_floor(b.pos.y, f32(tm.tile_h))
		if tilemap_is_solid(tm, tx, ty) {
			spawn_impact_sparks(p, b.pos, b.vel)
			b.alive = false
		} else if b.pos.x < 0 || b.pos.y < 0 || b.pos.x > map_w || b.pos.y > map_h {
			b.alive = false
		}
	}
	player_update_sparks(p, dt)
}

// Damage one bullet hit deals to an enemy. With Mission Critical, every hit has a
// small chance to crit for a multiple of the base; a crit drops a "CRIT!" label at
// the impact for debugging.
@(private = "file")
bullet_damage :: proc(p: ^Player, at: rl.Vector2) -> int {
	if p.upgrades[.Mission_Critical] && rl.GetRandomValue(1, 100) <= CRIT_CHANCE {
		spawn_crit_label(p, at)
		return BULLET_DAMAGE * CRIT_MULTIPLIER
	}
	return BULLET_DAMAGE
}

// "Status Quo": with the upgrade, a primary-attack hit lands double on any enemy
// already suffering a status effect (flashbang stun or poison-cocktail DOT). The
// crit roll happens first, so a crit on a statused enemy doubles on top of itself.
@(private = "file")
status_quo_damage :: proc(p: ^Player, base: int, statused: bool) -> int {
	return p.upgrades[.Status_Quo] && statused ? base * 2 : base
}

// Park a "CRIT!" label at the impact point, reusing the first expired slot.
@(private = "file")
spawn_crit_label :: proc(p: ^Player, at: rl.Vector2) {
	for &c in p.crit_labels {
		if c.life <= 0 {
			c = {pos = at, life = CRIT_LABEL_LIFE}
			return
		}
	}
}

// Test a bullet against every live hellbot, damaging the first one it strikes.
// A killing blow sheds Hol motes at the corpse.
@(private = "file")
bullet_hits_hellbot :: proc(p: ^Player, b: ^Bullet, hellbots: []Hellbot, hit: ^rawptr) -> bool {
	for &hb in hellbots {
		if !hb.active || hb.state == .Dead || rawptr(&hb) == b.last_hit {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, hb.box) {
			dmg := status_quo_damage(p, bullet_damage(p, b.pos), hb.stun > 0 || hb.poison_timer > 0)
			if hellbot_damage(&hb, dmg) {
				spawn_hol_orbs(p, hellbot_center(hb))
			}
			hit^ = rawptr(&hb)
			return true
		}
	}
	return false
}

// Test a bullet against every live weelbot, damaging the first one it strikes.
// A killing blow sheds Hol motes at the corpse.
@(private = "file")
bullet_hits_weelbot :: proc(p: ^Player, b: ^Bullet, weelbots: []Weelbot, hit: ^rawptr) -> bool {
	for &wb in weelbots {
		if !wb.active || wb.state == .Dead || rawptr(&wb) == b.last_hit {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, wb.box) {
			dmg := status_quo_damage(p, bullet_damage(p, b.pos), wb.stun > 0 || wb.poison_timer > 0)
			if weelbot_damage(&wb, dmg) {
				spawn_hol_orbs(p, weelbot_center(wb))
			}
			hit^ = rawptr(&wb)
			return true
		}
	}
	return false
}

// Test a bullet against the boss's healing bugs, if she's in play. Checked before
// the boss herself: the bugs hover over her silhouette, and a shot that clips one
// should whittle the healers, not vanish into the bigger target behind them.
@(private = "file")
bullet_hits_healbug :: proc(p: ^Player, b: ^Bullet, boss: ^Boss, hit: ^rawptr) -> bool {
	if !boss_is_engaged(boss) {
		return false
	}
	for &bug in boss.bugs {
		if !bug.active || rawptr(&bug) == b.last_hit {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, bug.box) {
			dmg := status_quo_damage(p, bullet_damage(p, b.pos), bug.poison_timer > 0)
			if healbug_damage(&bug, dmg) {
				spawn_hol_orbs(p, healbug_center(bug))
			}
			hit^ = rawptr(&bug)
			return true
		}
	}
	return false
}

// Test a bullet against the boss, if one is in play. A phase-3 killing blow sheds
// a heap of Hol; earlier "deaths" just roll her into the next phase (no payout).
@(private = "file")
bullet_hits_boss :: proc(p: ^Player, b: ^Bullet, boss: ^Boss, hit: ^rawptr) -> bool {
	if !boss_is_engaged(boss) || !boss.active || rawptr(boss) == b.last_hit {
		return false
	}
	if rl.CheckCollisionPointRec(b.pos, boss.box) {
		dmg := status_quo_damage(p, bullet_damage(p, b.pos), boss.poison_timer > 0)
		if boss_damage(boss, dmg) {
			spawn_boss_bounty(p, boss_center(boss^))
		}
		hit^ = rawptr(boss)
		return true
	}
	return false
}

// Test a bullet against every live insect, damaging the first one it strikes.
// A killing blow sheds Hol motes at the corpse.
@(private = "file")
bullet_hits_insect :: proc(p: ^Player, b: ^Bullet, insects: []Insect, hit: ^rawptr) -> bool {
	for &it in insects {
		if !it.active || rawptr(&it) == b.last_hit {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, it.box) {
			dmg := status_quo_damage(p, bullet_damage(p, b.pos), it.stun > 0 || it.poison_timer > 0)
			if insect_damage(&it, dmg) {
				spawn_hol_orbs(p, insect_center(it))
			}
			hit^ = rawptr(&it)
			return true
		}
	}
	return false
}

// Throw a fan of sparks back off the surface, centered on the laser's rebound
// (the reverse of its travel) and spread to either side.
@(private = "file")
spawn_impact_sparks :: proc(p: ^Player, at, incoming: rl.Vector2) {
	base := math.atan2(-incoming.y, -incoming.x) // rebound direction, radians
	spawned := 0
	for &s in p.sparks {
		if s.life > 0 {
			continue
		}
		ang := base + math.to_radians(f32(rl.GetRandomValue(-SPARK_SPREAD, SPARK_SPREAD)))
		spd := SPARK_SPEED * f32(rl.GetRandomValue(40, 100)) / 100
		s = {
			pos  = at,
			vel  = {math.cos(ang), math.sin(ang)} * spd,
			life = SPARK_LIFE * f32(rl.GetRandomValue(60, 100)) / 100,
		}
		spawned += 1
		if spawned >= SPARKS_PER_HIT {
			break
		}
	}
}

@(private = "file")
player_update_sparks :: proc(p: ^Player, dt: f32) {
	for &s in p.sparks {
		if s.life <= 0 {
			continue
		}
		s.life -= dt
		s.vel.y += SPARK_GRAVITY * dt
		s.pos += s.vel * dt
	}
	// Float each live "CRIT!" label upward as it ages out.
	for &c in p.crit_labels {
		if c.life <= 0 {
			continue
		}
		c.life -= dt
		c.pos.y -= CRIT_LABEL_RISE * dt
	}
}

@(private = "file")
angle_norm :: proc(a: f32) -> f32 {
	r := a
	for r > 180 {
		r -= 360
	}
	for r < -180 {
		r += 360
	}
	return r
}

// Frame index into the current animation, honoring loop vs. one-shot clamping.
// Shared by the draw and by trail-echo capture so they always agree.
@(private = "file")
player_anim_frame :: proc(p: Player) -> int {
	anim := p.anims[p.state]
	frame := int(p.anim_time * anim.fps)
	if anim.loop {
		frame %= anim.frames
	} else {
		frame = min(frame, anim.frames - 1)
	}
	return frame
}

player_draw :: proc(p: Player) {
	// Dash trail sits behind the player so the live sprite reads on top.
	for a in p.afterimages {
		if a.life <= 0 {
			continue
		}
		t := a.life / AFTERIMAGE_LIFE // 1 at spawn, 0 as it expires
		asrc := rl.Rectangle{f32(a.frame * FRAME_SIZE), 0, FRAME_SIZE, FRAME_SIZE}
		if a.facing_left {
			asrc.width = -FRAME_SIZE
		}
		adst := rl.Rectangle{a.pos.x, a.pos.y, FRAME_SIZE, FRAME_SIZE}
		tint := AFTERIMAGE_TINT
		tint.a = u8(f32(AFTERIMAGE_TINT.a) * t)
		rl.DrawTexturePro(a.texture, asrc, adst, {}, 0, tint)
	}

	anim := p.anims[p.state]
	frame := player_anim_frame(p)

	// Frames are square except the melee sheet's, which are wider: the body sits
	// in the same columns as everywhere else, so the extra width is all slash and
	// hangs off the facing side (shifting the top-left when mirrored).
	fw := f32(anim.texture.width) / f32(anim.frames)
	src := rl.Rectangle{f32(frame) * fw, 0, fw, FRAME_SIZE}
	if p.facing_left {
		src.width = -fw
	}
	// Map the collision box back onto the full frame's top-left corner.
	dst := rl.Rectangle {
		p.box.x - HITBOX_OFFSET_X - (p.facing_left ? fw - FRAME_SIZE : 0),
		p.box.y - HITBOX_OFFSET_Y,
		fw,
		FRAME_SIZE,
	}
	// While poisoned, route the body through the shared green poison shader so the
	// venom reads the same on the player as it does on the enemies.
	poisoned := poison_overlay_begin(p.venom_timer)
	rl.DrawTexturePro(anim.texture, src, dst, {}, 0, rl.WHITE)
	if poisoned {
		rl.EndShaderMode()
	}

	// Rifle overlay, rotated to the aim angle about its pivot. When facing left
	// we flip the frame vertically (and mirror the pivot's row) so the gun stays
	// upright instead of hanging upside down. Holstered while the knife is out
	// (the melee frames draw the hands empty); the aim aid stays so the player
	// doesn't lose their crosshair over the brief swing.
	if !player_melee_active(p) {
		rsrc := rl.Rectangle{0, 0, FRAME_SIZE, p.facing_left ? -FRAME_SIZE : FRAME_SIZE}
		rorigin := rl.Vector2 {
			RIFLE_PIVOT_X,
			p.facing_left ? FRAME_SIZE - RIFLE_PIVOT_Y : RIFLE_PIVOT_Y,
		}
		// Recoil: shove the gun back along its barrel and tip the muzzle up. The climb
		// flips sign with facing so the muzzle rises (not dips) on either side.
		rad := math.to_radians(p.aim_angle)
		back := rl.Vector2{math.cos(rad), math.sin(rad)} * (-GUN_RECOIL_KICK * p.gun_recoil)
		climb := (p.facing_left ? GUN_RECOIL_ANGLE : -GUN_RECOIL_ANGLE) * p.gun_recoil
		pivot := player_rifle_pivot(p)
		rdst := rl.Rectangle{pivot.x + back.x, pivot.y + back.y, FRAME_SIZE, FRAME_SIZE}
		rl.DrawTexturePro(p.rifle, rsrc, rdst, rorigin, p.aim_angle + climb, rl.WHITE)
	}

	player_draw_aim_aid(p)

	for b in p.bullets {
		if b.alive {
			draw_bullet_laser(b)
		}
	}

	player_draw_sniper(p)

	for f in p.fireballs {
		if f.alive {
			if f.poison {
				draw_venom_bottle(f, p.venom_tex)
			} else {
				draw_fireball(f, p.fireball_tex)
			}
		}
	}

	// Detonation embers: a fat translucent flame over a hot core, both fading and
	// shrinking as the ember burns out.
	for s in p.fire_particles {
		if s.life <= 0 {
			continue
		}
		t := clamp(s.life / FIRE_PARTICLE_LIFE, 0, 1)
		r := FIRE_PARTICLE_SIZE * (0.4 + 0.6 * t)
		glow := FIRE_GLOW_COLOR
		glow.a = u8(f32(FIRE_GLOW_COLOR.a) * t)
		rl.DrawCircleV(s.pos, r * 1.8, glow)
		core := FIRE_CORE_COLOR
		core.a = u8(255 * t)
		rl.DrawCircleV(s.pos, r, core)
	}

	// Venom shatter droplets: a soft green splash over a brighter bead, both fading
	// and shrinking as the droplet falls away.
	for s in p.venom_particles {
		if s.life <= 0 {
			continue
		}
		t := clamp(s.life / VENOM_PARTICLE_LIFE, 0, 1)
		r := VENOM_PARTICLE_SIZE * (0.4 + 0.6 * t)
		glow := VENOM_GLOW_COLOR
		glow.a = u8(f32(VENOM_GLOW_COLOR.a) * t)
		rl.DrawCircleV(s.pos, r * 1.8, glow)
		core := VENOM_CORE_COLOR
		core.a = u8(255 * t)
		rl.DrawCircleV(s.pos, r, core)
	}

	// Impact sparks fade and shrink as their life runs out.
	for s in p.sparks {
		if s.life <= 0 {
			continue
		}
		t := clamp(s.life / SPARK_LIFE, 0, 1)
		color := LASER_CORE_COLOR
		color.a = u8(255 * t)
		rl.DrawCircleV(s.pos, 0.6 + t, color)
	}

	// Debug "CRIT!" labels: green text that floats up and fades where a crit landed.
	for c in p.crit_labels {
		if c.life <= 0 {
			continue
		}
		t := clamp(c.life / CRIT_LABEL_LIFE, 0, 1)
		col := rl.Color{0, 230, 60, u8(255 * t)}
		rl.DrawText("CRIT!", i32(c.pos.x), i32(c.pos.y), 10, col)
	}

	player_draw_hol_orbs(p)
}

// Draw the in-flight Hol motes as glowing white sparks in one additive rlgl batch
// (a soft cool halo under a hot white core), so streams of them reading toward the
// player pile up into bright trails the way the flamethrower embers do.
@(private = "file")
player_draw_hol_orbs :: proc(p: Player) {
	rl.BeginBlendMode(.ADDITIVE)
	rlgl.SetTexture(rlgl.GetTextureIdDefault())
	rlgl.Begin(rlgl.QUADS)
	for o in p.hol_orbs {
		if !o.active {
			continue
		}
		hol_quad(o.pos, HOL_ORB_SIZE * 2.6, HOL_GLOW_COLOR)
		hol_quad(o.pos, HOL_ORB_SIZE, HOL_CORE_COLOR)
	}
	rlgl.End()
	rlgl.SetTexture(0)
	rl.EndBlendMode()
}

// One screen-aligned quad fed into the open rlgl QUADS batch, mapped onto the
// default white texture so the flat color comes through (cf. the hellbot flames).
@(private = "file")
hol_quad :: proc(center: rl.Vector2, size: f32, col: rl.Color) {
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

// The aiming guide: a fixed-length line out from the muzzle along the aim angle,
// ending in a reticle ring. The same overlay serves mouse and gamepad, so we no
// longer draw the OS cursor (hidden at init) -- this is the only aim indicator.
@(private = "file")
player_draw_aim_aid :: proc(p: Player) {
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	origin := player_rifle_pivot(p) + dir * RIFLE_BARREL_LEN
	end := origin + dir * AIM_AID_LEN
	rl.DrawLineEx(origin, end, 1, AIM_AID_COLOR)
	rl.DrawRing(end, AIM_RETICLE_R - 1, AIM_RETICLE_R, 0, 360, 24, AIM_AID_COLOR)
	rl.DrawCircleV(end, 1, AIM_AID_COLOR)
}

// A laser bolt: a hot core line wrapped in a translucent glow, capped with a
// bright muzzle-side dot. Bullets fly at a fixed speed, so the unit direction is
// just the velocity over that speed.
@(private = "file")
draw_bullet_laser :: proc(b: Bullet) {
	dir := b.vel / BULLET_SPEED
	tail := b.pos - dir * LASER_LEN
	rl.DrawLineEx(tail, b.pos, LASER_GLOW_W, LASER_GLOW_COLOR)
	rl.DrawLineEx(tail, b.pos, LASER_CORE_W, LASER_CORE_COLOR)
	rl.DrawCircleV(b.pos, LASER_CORE_W, rl.WHITE)
}

// Sniper visuals. The fired beam is three additive layers -- a wide red sheath,
// a hot orange body, a white core -- fading and thinning over its short linger.
// While charging: the inward-falling motes, a tracer telegraphing the shot line
// (angrier as the charge builds), a swelling muzzle glow, and a red dial filling
// around the aim reticle so the release moment is readable at a glance.
@(private = "file")
player_draw_sniper :: proc(p: Player) {
	if !p.upgrades[.Sniper] {
		return
	}

	if p.beam_timer > 0 {
		t := p.beam_timer / SNIPER_BEAM_LIFE
		rl.BeginBlendMode(.ADDITIVE)
		glow := SNIPER_GLOW_COLOR
		glow.a = u8(f32(glow.a) * t)
		rl.DrawLineEx(p.beam_from, p.beam_to, SNIPER_BEAM_GLOW_W * t, glow)
		mid := SNIPER_MID_COLOR
		mid.a = u8(f32(mid.a) * t)
		rl.DrawLineEx(p.beam_from, p.beam_to, SNIPER_BEAM_MID_W * t, mid)
		rl.EndBlendMode()
		core := SNIPER_CORE_COLOR
		core.a = u8(255 * t)
		rl.DrawLineEx(p.beam_from, p.beam_to, max(SNIPER_BEAM_CORE_W * t, 0.6), core)
		rl.DrawCircleV(p.beam_to, 2.5 * t, core)
	}

	for s in p.sniper_particles {
		if s.life > 0 {
			rl.DrawCircleV(s.pos, SNIPER_PARTICLE_SIZE, SNIPER_MOTE_COLOR)
		}
	}

	if p.sniper_charge <= 0 {
		return
	}
	c := p.sniper_charge / SNIPER_CHARGE_TIME
	muzzle := player_muzzle(p)
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}

	tracer := SNIPER_TRACER_COLOR
	tracer.a = u8(f32(tracer.a) * c)
	rl.DrawLineEx(muzzle, p.tracer_to, 1, tracer)

	rl.BeginBlendMode(.ADDITIVE)
	rl.DrawCircleV(muzzle, 2 + 6 * c, {255, 50, 40, u8(120 * c)})
	rl.DrawCircleV(muzzle, 1 + 2.5 * c, {255, 200, 180, u8(200 * c)})
	rl.EndBlendMode()

	// The dial flashes white once the shot is banked, cueing the release.
	reticle := muzzle + dir * AIM_AID_LEN
	dial := c >= 1 ? SNIPER_CORE_COLOR : SNIPER_MOTE_COLOR
	rl.DrawRing(reticle, AIM_RETICLE_R + 1, AIM_RETICLE_R + 2.5, 0, 360 * c, 24, dial)
}

// A fireball: the 16x16 flame sprite animated through its frames and rotated to
// point along its travel (the sheet faces right at 0 degrees), drawn centered on
// the projectile's position.
@(private = "file")
draw_fireball :: proc(f: Fireball, tex: rl.Texture2D) {
	frame := int(f.anim_time * FIREBALL_FPS) % FIREBALL_FRAMES
	src := rl.Rectangle{f32(frame) * FIREBALL_SIZE, 0, FIREBALL_SIZE, FIREBALL_SIZE}
	dst := rl.Rectangle{f.pos.x, f.pos.y, FIREBALL_SIZE, FIREBALL_SIZE}
	angle := math.to_degrees(math.atan2(f.vel.y, f.vel.x))
	rl.DrawTexturePro(tex, src, dst, {FIREBALL_HALF, FIREBALL_HALF}, angle, rl.WHITE)
}

// A venom bottle: the 16x16 poison-bottle sheet animated through its frames as it
// tumbles. Unlike the fireball it isn't rotated to its heading -- the sheet already
// reads as a spinning bottle -- so it's drawn upright and centered on the projectile.
@(private = "file")
draw_venom_bottle :: proc(f: Fireball, tex: rl.Texture2D) {
	frame := int(f.anim_time * FIREBALL_FPS) % POISON_BOMB_FRAMES
	src := rl.Rectangle{f32(frame) * FIREBALL_SIZE, 0, FIREBALL_SIZE, FIREBALL_SIZE}
	dst := rl.Rectangle{f.pos.x - FIREBALL_HALF, f.pos.y - FIREBALL_HALF, FIREBALL_SIZE, FIREBALL_SIZE}
	rl.DrawTexturePro(tex, src, dst, {0, 0}, 0, rl.WHITE)
}

player_center :: proc(p: Player) -> rl.Vector2 {
	return {p.box.x + p.box.width / 2, p.box.y + p.box.height / 2}
}

// --- internals ---------------------------------------------------------------

@(private = "file")
player_pick_state :: proc(p: Player, hard_landing: bool, dashing: bool) -> Anim_State {
	// The dash burst owns the sprite for its whole duration, on ground or in air.
	if dashing {
		return .Dash
	}
	// A melee swing likewise plays out wherever it started (movement stays live).
	if player_melee_active(p) {
		return .Melee
	}
	if !p.on_ground {
		return p.vel.y < 0 ? .Jump : .Fall
	}
	// Just touched down hard: begin the (non-looping) landing recovery.
	if hard_landing {
		return .Land
	}
	// Stay in Land until it finishes (movement is frozen meanwhile), then settle.
	if player_land_active(p) {
		return .Land
	}
	return p.vel.x != 0 ? .Run : .Idle
}

@(private = "file")
player_land_active :: proc(p: Player) -> bool {
	if p.state != .Land {
		return false
	}
	land := p.anims[.Land]
	return p.anim_time < f32(land.frames) / land.fps
}

// True while a melee swing is playing out -- the window in which the rifle is
// holstered and the trigger can't fire or charge.
player_melee_active :: proc(p: Player) -> bool {
	if p.state != .Melee {
		return false
	}
	anim := p.anims[.Melee]
	return p.anim_time < f32(anim.frames) / anim.fps
}

@(private = "file")
player_move_and_collide :: proc(p: ^Player, tm: Tilemap, dt: f32) {
	p.on_ground = tilemap_move_box(&p.box, &p.vel, tm, dt)
}

@(private = "file")
player_clamp_to_map :: proc(p: ^Player, tm: Tilemap) {
	p.box.x = clamp(p.box.x, 0, tilemap_pixel_width(tm) - p.box.width)
	if p.box.y > tilemap_pixel_height(tm) {
		// Fell out of the world: that counts as a death.
		p.hp = 0
	}
}

@(private = "file")
tile_floor :: proc(v, size: f32) -> int {
	return int(math.floor(v / size))
}
