package game

import rl "vendor:raylib"

// One-shot sound effects, played at trigger points across the game. The clips live
// in assets/audio/sfx and are loaded in sound_init (after the audio device is up in
// game.init) and freed in sound_shutdown. Only the clips that currently exist are
// wired up here; missing effects are added later as the art lands. A file that
// fails to load yields a zeroed rl.Sound, which PlaySound treats as silence, so a
// dropped-in clip starts working as soon as it's named here.
Sounds :: struct {
	player_jump:    rl.Sound, // jump / air-jump kicks off
	player_fire:    rl.Sound, // primary rifle round fires
	player_dash:    rl.Sound, // dash burst starts
	player_deflect: rl.Sound, // a Daring Dash reflects a projectile
	player_special: rl.Sound, // base special (fireball) fires
	player_poison:  rl.Sound, // Poison Cocktail venom bottle thrown
	player_flash:   rl.Sound, // Flashbang grenade thrown
	enemy_dies:     rl.Sound, // any enemy dies
	flybot_aggro:   rl.Sound, // a flybot (insect) first spots the player
}

sfx: Sounds

sound_init :: proc() {
	sfx.player_jump = rl.LoadSound("assets/audio/sfx/player_jump.wav")
	sfx.player_fire = rl.LoadSound("assets/audio/sfx/player_projectiles_main.wav")
	sfx.player_dash = rl.LoadSound("assets/audio/sfx/player_dash.wav")
	sfx.player_deflect = rl.LoadSound("assets/audio/sfx/player_dash_deflect.wav")
	sfx.player_special = rl.LoadSound("assets/audio/sfx/player_base_special.wav")
	sfx.player_poison = rl.LoadSound("assets/audio/sfx/player_poision_bomb.wav")
	sfx.player_flash = rl.LoadSound("assets/audio/sfx/player_flashbang.wav")
	sfx.enemy_dies = rl.LoadSound("assets/audio/sfx/enemy_dies.wav")
	sfx.flybot_aggro = rl.LoadSound("assets/audio/sfx/enemy_flybots_agroed.wav")
}

// Set the playback volume (0..1) on every one-shot clip. Driven by the SFX slider
// in the options menu; the master volume scales these further at the mixer.
sound_set_volume :: proc(v: f32) {
	rl.SetSoundVolume(sfx.player_jump, v)
	rl.SetSoundVolume(sfx.player_fire, v)
	rl.SetSoundVolume(sfx.player_dash, v)
	rl.SetSoundVolume(sfx.player_deflect, v)
	rl.SetSoundVolume(sfx.player_special, v)
	rl.SetSoundVolume(sfx.player_poison, v)
	rl.SetSoundVolume(sfx.player_flash, v)
	rl.SetSoundVolume(sfx.enemy_dies, v)
	rl.SetSoundVolume(sfx.flybot_aggro, v)
}

sound_shutdown :: proc() {
	rl.UnloadSound(sfx.player_jump)
	rl.UnloadSound(sfx.player_fire)
	rl.UnloadSound(sfx.player_dash)
	rl.UnloadSound(sfx.player_deflect)
	rl.UnloadSound(sfx.player_special)
	rl.UnloadSound(sfx.player_poison)
	rl.UnloadSound(sfx.player_flash)
	rl.UnloadSound(sfx.enemy_dies)
	rl.UnloadSound(sfx.flybot_aggro)
}
