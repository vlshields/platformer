package game

import rl "vendor:raylib"

Settings :: struct {
	master_volume: f32, 
	music_volume:  f32, 
	sfx_volume:    f32, 
	aim_deadzone:  f32, 
}

settings: Settings

AIM_DEADZONE_MIN :: 0.05
AIM_DEADZONE_MAX :: 0.40
AIM_DEADZONE_DEFAULT :: 0.20

settings_init :: proc() {
	settings.master_volume = 1.0
	settings.music_volume = 1.0
	settings.sfx_volume = 1.0
	settings.aim_deadzone = AIM_DEADZONE_DEFAULT
}

settings_apply_audio :: proc() {
	rl.SetMasterVolume(settings.master_volume)
	rl.SetMusicVolume(g.music, settings.music_volume)
	sound_set_volume(settings.sfx_volume)
}
