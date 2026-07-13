package game

import rl "vendor:raylib"

// One-shot sound effects, played at trigger points across the game. The clips live
// in assets/audio/sfx and are loaded in sound_init (after the audio device is up in
// game.init) and freed in sound_shutdown. Only the clips that currently exist are
// wired up here; missing effects are added later as the art lands. A file that
// fails to load yields a zeroed rl.Sound, which PlaySound treats as silence, so a
// dropped-in clip starts working as soon as it's named here.
Sounds :: struct {
	player_jump:     rl.Sound, // jump / air-jump kicks off
	player_fire:     rl.Sound, // primary rifle round fires
	player_dash:     rl.Sound, // dash burst starts
	player_melee:    rl.Sound, // point-blank knife swing starts
	player_deflect:  rl.Sound, // a Daring Dash reflects a projectile
	player_special:  rl.Sound, // base special (fireball) fires
	player_poison:   rl.Sound, // Poison Cocktail venom bottle thrown
	player_flash:    rl.Sound, // Flashbang grenade thrown
	player_footstep: rl.Sound, // a footfall while running on the ground
	player_land:     rl.Sound, // a hard landing after a fall
	enemy_dies:      rl.Sound, // any enemy dies
	enemy_boss:      rl.Sound, // the boss begins a telegraphed attack
	boss_spawn:      rl.Sound,
	weelbot_fire:    rl.Sound, // a weelbot looses a laser bolt
	flybot_aggro:    rl.Sound, // a flybot (insect) first spots the player
	game_over:       rl.Sound, // the player dies and the run ends
	vermus:          rl.Sound, // Vermus voice blip, fired per dialogue line
	vermus2:         rl.Sound, // his second take; the two alternate line to line
	ui_nav:          rl.Sound, // menu highlight moves to another item
	ui_confirm:      rl.Sound, // a menu item is selected / confirmed
	ui_back:         rl.Sound, // backing out of a menu / closing the pause overlay
}

sfx: Sounds

sound_init :: proc() {
	sfx.player_jump = rl.LoadSound("assets/audio/sfx/player_jump.wav")
	sfx.player_fire = rl.LoadSound("assets/audio/sfx/player_projectiles_main.wav")
	sfx.player_dash = rl.LoadSound("assets/audio/sfx/player_dash.wav")
	sfx.player_melee = rl.LoadSound("assets/audio/sfx/player_melee.wav")
	sfx.player_deflect = rl.LoadSound("assets/audio/sfx/player_dash_deflect.wav")
	sfx.player_special = rl.LoadSound("assets/audio/sfx/player_base_special.wav")
	sfx.player_poison = rl.LoadSound("assets/audio/sfx/player_poision_bomb.wav")
	sfx.player_flash = rl.LoadSound("assets/audio/sfx/player_flashbang.wav")
	sfx.player_footstep = rl.LoadSound("assets/audio/sfx/player_footstep.wav")
	sfx.player_land = rl.LoadSound("assets/audio/sfx/player_land.wav")
	sfx.enemy_dies = rl.LoadSound("assets/audio/sfx/enemy_dies.wav")
	sfx.enemy_boss = rl.LoadSound("assets/audio/sfx/enemy_boss.wav")
	sfx.boss_spawn = rl.LoadSound("assets/audio/sfx/boss_spawn.wav")
	sfx.weelbot_fire = rl.LoadSound("assets/audio/sfx/enemy_weelbot_attack.wav")
	sfx.flybot_aggro = rl.LoadSound("assets/audio/sfx/enemy_flybots_agroed.wav")
	sfx.game_over = rl.LoadSound("assets/audio/sfx/game_over.wav")
	sfx.vermus = rl.LoadSound("assets/audio/sfx/vermus.wav")
	sfx.vermus2 = rl.LoadSound("assets/audio/sfx/vermus2.wav")
	sfx.ui_nav = rl.LoadSound("assets/audio/sfx/ui_navigation.wav")
	sfx.ui_confirm = rl.LoadSound("assets/audio/sfx/ui_confirm.wav")
	sfx.ui_back = rl.LoadSound("assets/audio/sfx/ui_back.wav")
}

// Set the playback volume (0..1) on every one-shot clip. Driven by the SFX slider
// in the options menu; the master volume scales these further at the mixer.
sound_set_volume :: proc(v: f32) {
	rl.SetSoundVolume(sfx.player_jump, v)
	rl.SetSoundVolume(sfx.player_fire, v)
	rl.SetSoundVolume(sfx.player_dash, v)
	rl.SetSoundVolume(sfx.player_melee, v)
	rl.SetSoundVolume(sfx.player_deflect, v)
	rl.SetSoundVolume(sfx.player_special, v)
	rl.SetSoundVolume(sfx.player_poison, v)
	rl.SetSoundVolume(sfx.player_flash, v)
	rl.SetSoundVolume(sfx.player_footstep, v)
	rl.SetSoundVolume(sfx.player_land, v)
	rl.SetSoundVolume(sfx.enemy_dies, v)
	rl.SetSoundVolume(sfx.enemy_boss, v)
	rl.SetSoundVolume(sfx.boss_spawn, v)
	rl.SetSoundVolume(sfx.weelbot_fire, v)
	rl.SetSoundVolume(sfx.flybot_aggro, v)
	rl.SetSoundVolume(sfx.game_over, v)
	rl.SetSoundVolume(sfx.vermus, v)
	rl.SetSoundVolume(sfx.vermus2, v)
	rl.SetSoundVolume(sfx.ui_nav, v)
	rl.SetSoundVolume(sfx.ui_confirm, v)
	rl.SetSoundVolume(sfx.ui_back, v)
}

sound_shutdown :: proc() {
	rl.UnloadSound(sfx.player_jump)
	rl.UnloadSound(sfx.player_fire)
	rl.UnloadSound(sfx.player_dash)
	rl.UnloadSound(sfx.player_melee)
	rl.UnloadSound(sfx.player_deflect)
	rl.UnloadSound(sfx.player_special)
	rl.UnloadSound(sfx.player_poison)
	rl.UnloadSound(sfx.player_flash)
	rl.UnloadSound(sfx.player_footstep)
	rl.UnloadSound(sfx.player_land)
	rl.UnloadSound(sfx.enemy_dies)
	rl.UnloadSound(sfx.enemy_boss)
	rl.UnloadSound(sfx.boss_spawn)
	rl.UnloadSound(sfx.weelbot_fire)
	rl.UnloadSound(sfx.flybot_aggro)
	rl.UnloadSound(sfx.game_over)
	rl.UnloadSound(sfx.vermus)
	rl.UnloadSound(sfx.vermus2)
	rl.UnloadSound(sfx.ui_nav)
	rl.UnloadSound(sfx.ui_confirm)
	rl.UnloadSound(sfx.ui_back)
}
